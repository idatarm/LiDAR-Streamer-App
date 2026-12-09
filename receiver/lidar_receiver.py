#!/usr/bin/env python3
"""
lidar_receiver.py — receive LiDAR depth frames from the "LiDAR Streamer" iPhone app.

Run it on the computer, on the same Wi-Fi network as the iPhone:

    python3 -m pip install numpy
    python3 lidar_receiver.py

It prints its own address, for example "Listening on 192.168.1.42:8888".
Enter that address in the app's Settings, then tap Start Streaming.

Every frame arrives as world-space x, y, z points (or a depth map the app leaves
for this script to unproject), together with the camera position and orientation.
Points are saved as .ply files in ./captures and opened with MeshLab, CloudCompare
or Blender; --csv also writes plain x, y, z rows.

Optional extras:
    pip install pillow      # colour the point cloud with the iPhone camera image
    pip install open3d      # live 3D view with --live
"""

from __future__ import annotations

import argparse
import io
import json
import os
import socket
import struct
import time
import zlib

import numpy as np

MAGIC = 0x4C445331                          # "LDS1"
HEADER = struct.Struct(">III")               # magic, header length, payload length
MAX_DEPTH = 8.0                              # metres


# --------------------------------------------------------------------------- #
# Networking
# --------------------------------------------------------------------------- #

def local_address() -> str:
    """Best-effort IPv4 address of this machine on the current network."""
    probe = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        probe.connect(("8.8.8.8", 80))
        return probe.getsockname()[0]
    except OSError:
        return "127.0.0.1"
    finally:
        probe.close()


def receive_exactly(connection: socket.socket, size: int):
    """Reads exactly `size` bytes, or None when the peer closes."""
    chunks = []
    remaining = size
    while remaining > 0:
        chunk = connection.recv(min(remaining, 1 << 20))
        if not chunk:
            return None
        chunks.append(chunk)
        remaining -= len(chunk)
    return b"".join(chunks)


def read_frame(connection: socket.socket):
    """Returns (header, payload) for one frame, or None at end of stream."""
    raw_header_lengths = receive_exactly(connection, HEADER.size)
    if raw_header_lengths is None:
        return None

    magic, header_length, payload_length = HEADER.unpack(raw_header_lengths)
    if magic != MAGIC:
        raise ValueError(
            f"unexpected magic 0x{magic:08X}. Is the app pointing at another server?"
        )

    raw_header = receive_exactly(connection, header_length)
    payload = receive_exactly(connection, payload_length)
    if raw_header is None or payload is None:
        return None

    return json.loads(raw_header.decode("utf-8")), payload


# --------------------------------------------------------------------------- #
# Frame decoding
# --------------------------------------------------------------------------- #

def blob(header, payload, name):
    """Raw bytes of one blob, or None when the frame does not carry it."""
    description = header["blobs"].get(name)
    if description is None:
        return None
    start = description["offset"]
    return payload[start:start + description["length"]]


def depth_map(header, payload) -> np.ndarray:
    """Depth as a (height, width) float32 array of metres."""
    description = header["blobs"]["depth"]
    raw = blob(header, payload, "depth")
    encoding = description.get("encoding", "f32")
    dtype = {"f32": "<f4", "f16": "<f2"}.get(encoding)
    if dtype is None:
        raise ValueError(f"unsupported depth encoding {encoding!r}")
    values = np.frombuffer(raw, dtype=dtype).astype(np.float32)
    return values.reshape(description["height"], description["width"])


def dense_grid(header, payload, name):
    """A (height, width, components) float32 grid for a blob, or None."""
    description = header["blobs"].get(name)
    if description is None:
        return None
    raw = blob(header, payload, name)
    if raw is None:
        return None
    components = int(description.get("components", 1))
    values = np.frombuffer(raw, dtype="<f4")
    return values.reshape(description["height"], description["width"], components)


def transform_matrix(values) -> np.ndarray:
    """The camera pose as a 4x4 matrix (the app sends it column-major)."""
    return np.asarray(values, dtype=np.float64).reshape(4, 4).T


def point_cloud(depth: np.ndarray, intrinsics, camera_transform, max_distance: float):
    """Unprojects depth into world-space points using the camera pose."""
    height, width = depth.shape
    fx, fy, cx, cy = intrinsics

    valid = np.isfinite(depth) & (depth > 0.05) & (depth < max_distance)
    rows, columns = np.nonzero(valid)
    distances = depth[rows, columns]

    # ARKit camera space: x right, y up, z backwards (the camera looks down -Z).
    x = (columns - cx) * distances / fx
    y = -(rows - cy) * distances / fy
    z = -distances
    points_camera = np.stack((x, y, z), axis=1)

    rotation = camera_transform[:3, :3]
    translation = camera_transform[:3, 3]
    points_world = points_camera @ rotation.T + translation
    return points_world, rows, columns


def sample_colors(header, payload, rows, columns, depth_shape):
    """Reads the colour of each point from the JPEG frame, or None."""
    try:
        from PIL import Image
    except ImportError:
        return None

    raw = blob(header, payload, "color")
    if raw is None:
        return None

    image = Image.open(io.BytesIO(raw)).convert("RGB")
    pixels = np.asarray(image)
    height, width = depth_shape
    u = np.clip((columns * (image.width / width)).astype(np.int32), 0, image.width - 1)
    v = np.clip((rows * (image.height / height)).astype(np.int32), 0, image.height - 1)
    return pixels[v, u]


def inflate(data):
    """Inflates a deflate stream, with or without a zlib or gzip wrapper."""
    for wbits in (15, -15, 31, 47):
        try:
            return zlib.decompress(data, wbits)
        except zlib.error:
            continue
    raise ValueError("the compressed points blob could not be inflated")


def quantized_points(header, payload, max_distance):
    """Points the app quantized to 5 mm steps and deflated."""
    description = header["blobs"]["points"]
    raw = blob(header, payload, "points")
    grid = np.frombuffer(inflate(raw), dtype="<i2")
    grid = grid.reshape(description["height"], description["width"], 3)

    sentinel = np.int16(32767)
    valid = ~(grid == sentinel).all(axis=2)
    rows, columns = np.nonzero(valid)

    offsets = grid[rows, columns].astype(np.float64)
    origin = np.asarray(header.get("pointsOrigin", [0.0, 0.0, 0.0]), dtype=np.float64)
    scale = float(header.get("pointsScale", 0.005))
    points = origin + offsets * scale

    stride = max(int(header.get("pointStride", 1)), 1)
    rows = rows * stride
    columns = columns * stride

    camera = np.asarray(header.get("cameraPosition", origin), dtype=np.float64)
    keep = np.linalg.norm(points - camera, axis=1) <= max_distance
    return points[keep], rows[keep], columns[keep]


def frame_points(header, payload, max_distance):
    """World-space points and the depth pixel each came from.

    The app sends x, y, z directly, either deflated as 5 mm steps (`i16z`) or
    raw (`f32`); older frames carry the depth map and the camera pose, which is
    unprojected here instead.
    """
    description = header["blobs"].get("points")
    if description is not None:
        if description.get("encoding") == "i16z":
            return quantized_points(header, payload, max_distance)

        grid = dense_grid(header, payload, "points")
        if grid is None:
            raise ValueError("the points blob could not be read")
        valid = np.isfinite(grid).all(axis=2)
        rows, columns = np.nonzero(valid)
        points = grid[rows, columns].astype(np.float64)
        camera = np.asarray(header.get("cameraPosition", [0.0, 0.0, 0.0]), dtype=np.float64)
        keep = np.linalg.norm(points - camera, axis=1) <= max_distance
        return points[keep], rows[keep], columns[keep]

    depth = depth_map(header, payload)
    return point_cloud(depth, header["intrinsics"],
                       transform_matrix(header["cameraTransform"]), max_distance)



# --------------------------------------------------------------------------- #
# Output
# --------------------------------------------------------------------------- #

def write_ply(path: str, points: np.ndarray, colors) -> None:
    """Writes a binary little-endian PLY file with optional per-point colour."""
    count = points.shape[0]
    has_colors = colors is not None and len(colors) == count

    lines = [
        "ply",
        "format binary_little_endian 1.0",
        "comment generated by lidar_receiver.py",
        f"element vertex {count}",
        "property float x",
        "property float y",
        "property float z",
    ]
    if has_colors:
        lines += ["property uchar red", "property uchar green", "property uchar blue"]
    lines.append("end_header")

    with open(path, "wb") as handle:
        handle.write(("\n".join(lines) + "\n").encode("ascii"))

        if has_colors:
            data = np.empty(count, dtype=[
                ("x", "<f4"), ("y", "<f4"), ("z", "<f4"),
                ("red", "u1"), ("green", "u1"), ("blue", "u1"),
            ])
            data["red"] = colors[:, 0]
            data["green"] = colors[:, 1]
            data["blue"] = colors[:, 2]
        else:
            data = np.empty(count, dtype=[("x", "<f4"), ("y", "<f4"), ("z", "<f4")])

        data["x"] = points[:, 0]
        data["y"] = points[:, 1]
        data["z"] = points[:, 2]
        handle.write(data.tobytes())


def write_csv(path: str, points: np.ndarray, header) -> None:
    """Writes x, y, z rows, with the camera pose in a comment."""
    camera = header.get("cameraPosition", [0.0, 0.0, 0.0])
    quaternion = header.get("cameraOrientation", [0.0, 0.0, 0.0, 1.0])
    euler = header.get("cameraEuler", [0.0, 0.0, 0.0])

    with open(path, "w", encoding="utf-8") as handle:
        handle.write(f"# sequence {header.get('sequence')}\n")
        handle.write("# camera %.4f %.4f %.4f\n" % tuple(camera))
        handle.write("# orientation %.5f %.5f %.5f %.5f\n" % tuple(quaternion))
        handle.write("# euler pitch %.2f yaw %.2f roll %.2f degrees\n" % tuple(euler))
        handle.write("x,y,z\n")
        np.savetxt(handle, points, fmt="%.4f", delimiter=",")


def create_viewer():
    """Optional live point cloud view with Open3D."""
    try:
        import open3d as o3d
    except ImportError:
        print("Open3D is not installed (pip install open3d); drawing no live view.")
        return None

    visualizer = o3d.visualization.Visualizer()
    visualizer.create_window(window_name="LiDAR Streamer", width=1024, height=768)
    cloud = o3d.geometry.PointCloud()
    added = False

    def update(points: np.ndarray, colors) -> None:
        nonlocal added
        cloud.points = o3d.utility.Vector3dVector(points)
        if colors is not None and len(colors) == len(points):
            cloud.colors = o3d.utility.Vector3dVector(colors.astype(np.float64) / 255.0)
        if not added:
            visualizer.add_geometry(cloud)
            added = True
        visualizer.update_geometry(cloud)
        if not visualizer.poll_events():
            raise KeyboardInterrupt
        visualizer.update_renderer()

    return update


# --------------------------------------------------------------------------- #
# Serving
# --------------------------------------------------------------------------- #

def handle(connection: socket.socket, options) -> None:
    frames = 0
    saved = 0
    started = time.time()
    viewer = create_viewer() if options.live else None

    while True:
        frame = read_frame(connection)
        if frame is None:
            print(f"Stream ended after {frames} frames.")
            return

        header, payload = frame
        frames += 1

        depth_shape = (int(header.get("height", 0)), int(header.get("width", 0)))
        points, rows, columns = frame_points(header, payload, options.max_distance)

        wants_colors = options.color or viewer is not None
        colors = sample_colors(header, payload, rows, columns, depth_shape) if wants_colors else None

        should_save = options.save_every > 0 and frames % options.save_every == 0
        if should_save:
            path = os.path.join(options.out, f"frame_{frames:05d}.ply")
            write_ply(path, points, colors)
            write_ply(os.path.join(options.out, "latest.ply"), points, colors)
            saved += 1

            if options.csv:
                write_csv(os.path.join(options.out, f"frame_{frames:05d}.csv"), points, header)
                write_csv(os.path.join(options.out, "latest.csv"), points, header)

            raw_color = blob(header, payload, "color")
            if options.save_color and raw_color is not None:
                with open(os.path.join(options.out, f"frame_{frames:05d}.jpg"), "wb") as image_file:
                    image_file.write(raw_color)

            camera = header.get("cameraPosition", [0.0, 0.0, 0.0])
            euler = header.get("cameraEuler", [0.0, 0.0, 0.0])
            elapsed = max(time.time() - started, 0.001)
            print(
                f"frame {frames:5d} · {len(points):6d} points · "
                f"camera {camera[0]:.2f},{camera[1]:.2f},{camera[2]:.2f} · "
                f"yaw {euler[1]:.0f}° · {frames / elapsed:4.1f} fps · saved {path}"
            )

        if viewer is not None:
            viewer(points, colors)


def serve(options) -> None:
    server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    server.bind((options.host, options.port))
    server.listen(1)
    os.makedirs(options.out, exist_ok=True)

    print(f"Listening on {local_address()}:{options.port}")
    print("Enter that address in the LiDAR Streamer app, then tap Start Streaming.")
    if options.save_every > 0:
        print(f"Saving a point cloud every {options.save_every} frames to {options.out}")
    else:
        print("Saving disabled — use --save-every N to write point clouds.")

    try:
        while True:
            print("Waiting for the iPhone…")
            connection, client = server.accept()
            connection.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            print(f"Connected to {client[0]}:{client[1]}")
            try:
                handle(connection, options)
            except (ConnectionResetError, BrokenPipeError):
                print("The iPhone closed the connection.")
            except ValueError as error:
                print(f"Protocol error: {error}")
            finally:
                connection.close()
    except KeyboardInterrupt:
        print("\nStopped.")
    finally:
        server.close()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--host", default="0.0.0.0", help="address to listen on (default: all interfaces)")
    parser.add_argument("--port", type=int, default=8888, help="port to listen on (default: 8888)")
    parser.add_argument("--out", default="captures", help="folder for the .ply files (default: captures)")
    parser.add_argument("--save-every", type=int, default=10, dest="save_every",
                        help="save a point cloud every N frames, 0 to disable (default: 10)")
    parser.add_argument("--max-distance", type=float, default=6.0, dest="max_distance",
                        help="ignore depth beyond this many metres (default: 6.0)")
    parser.add_argument("--save-color", action="store_true", dest="save_color",
                        help="also save the camera JPEG of each saved frame")
    parser.add_argument("--color", action="store_true",
                        help="colour the point cloud with the camera image (needs pillow)")
    parser.add_argument("--csv", action="store_true",
                        help="also write each saved frame's x, y, z rows as CSV")
    parser.add_argument("--live", action="store_true",
                        help="open a live 3D view (needs open3d)")
    serve(parser.parse_args())


if __name__ == "__main__":
    main()
