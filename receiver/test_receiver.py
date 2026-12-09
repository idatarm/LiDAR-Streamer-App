import json
import os
import struct
import sys
import tempfile
import unittest
import zlib

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import lidar_receiver as receiver


MAGIC = 0x4C445331
IDENTITY = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]


def frame(header, payload):
    """The bytes the phone sends for one frame."""
    raw = json.dumps(header).encode()
    return struct.pack(">III", MAGIC, len(raw), len(payload)) + raw + payload


def split(data):
    magic, header_length, payload_length = struct.unpack(">III", data[:12])
    assert magic == MAGIC
    header = json.loads(data[12:12 + header_length].decode())
    payload = data[12 + header_length:12 + header_length + payload_length]
    return header, payload


def compressed_frame(grid, origin, scale=0.005, stride=2):
    """A frame laid out the way the app compresses points."""
    height, width = grid.shape[:2]
    compressed = zlib.compress(grid.astype("<i2").tobytes())
    header = {
        "version": 1,
        "sequence": 3,
        "width": width * stride,
        "height": height * stride,
        "intrinsics": [100.0, 100.0, 2.0, 1.5],
        "cameraTransform": IDENTITY,
        "cameraPosition": list(origin),
        "pointsOrigin": list(origin),
        "pointsScale": scale,
        "pointStride": stride,
        "blobs": {
            "points": {"offset": 0, "length": len(compressed), "encoding": "i16z",
                       "width": width, "height": height, "components": 3}
        },
    }
    return split(frame(header, compressed))


class CompressedPointsTest(unittest.TestCase):

    def test_quantized_grid(self):
        grid = np.full((2, 2, 3), 32767, dtype="<i2")
        grid[0, 0] = (0, 0, 0)
        grid[1, 1] = (10, -10, 20)

        header, payload = compressed_frame(grid, [1.0, 2.0, 3.0])
        points, rows, columns = receiver.frame_points(header, payload, 100.0)

        self.assertEqual(len(points), 2)
        np.testing.assert_allclose(points[0], [1.0, 2.0, 3.0])
        np.testing.assert_allclose(points[1], [1.05, 1.95, 3.1])
        self.assertEqual(rows.tolist(), [0, 2])
        self.assertEqual(columns.tolist(), [0, 2])

    def test_max_distance_drops_far_points(self):
        grid = np.zeros((1, 2, 3), dtype="<i2")
        grid[0, 0] = (0, 0, 0)
        grid[0, 1] = (200, 0, 0)

        header, payload = compressed_frame(grid, [0.0, 0.0, 0.0])
        points, _, _ = receiver.frame_points(header, payload, 0.5)

        self.assertEqual(len(points), 1)

    def test_float_points(self):
        grid = np.full((2, 2, 3), np.nan, dtype="<f4")
        grid[0, 1] = (0.5, 1.0, -2.0)
        payload = grid.tobytes()
        header = {
            "version": 1,
            "width": 2,
            "height": 2,
            "intrinsics": [100.0, 100.0, 1.0, 1.0],
            "cameraTransform": IDENTITY,
            "cameraPosition": [0.0, 0.0, 0.0],
            "blobs": {
                "points": {"offset": 0, "length": len(payload), "encoding": "f32",
                           "width": 2, "height": 2, "components": 3}
            },
        }

        points, rows, columns = receiver.frame_points(*split(frame(header, payload)), 100.0)

        self.assertEqual(len(points), 1)
        np.testing.assert_allclose(points[0], [0.5, 1.0, -2.0])
        self.assertEqual((rows[0], columns[0]), (0, 1))


class DepthTest(unittest.TestCase):

    def test_half_depth(self):
        depth = np.array([[2.0, 0.0], [1.0, 4.0]], dtype="<f2")
        payload = depth.tobytes()
        header = {
            "version": 1,
            "width": 2,
            "height": 2,
            "intrinsics": [1.0, 1.0, 0.0, 0.0],
            "cameraTransform": IDENTITY,
            "cameraPosition": [0.0, 0.0, 0.0],
            "blobs": {
                "depth": {"offset": 0, "length": len(payload), "encoding": "f16",
                          "width": 2, "height": 2}
            },
        }

        decoded = receiver.depth_map(*split(frame(header, payload)))
        np.testing.assert_allclose(decoded, np.array([[2.0, 0.0], [1.0, 4.0]]))

        points, _, _ = receiver.frame_points(*split(frame(header, payload)), 100.0)
        self.assertEqual(len(points), 3)


class OutputTest(unittest.TestCase):

    def test_ply(self):
        points = np.array([[0.0, 0.0, 0.0], [1.0, 2.0, 3.0]])

        with tempfile.TemporaryDirectory() as folder:
            path = os.path.join(folder, "cloud.ply")
            receiver.write_ply(path, points, None)

            with open(path, "rb") as handle:
                text = b""
                while True:
                    line = handle.readline()
                    text += line
                    if line.strip() == b"end_header":
                        break
                vertices = np.frombuffer(handle.read(),
                                         dtype=[("x", "<f4"), ("y", "<f4"), ("z", "<f4")])

            self.assertIn(b"element vertex 2", text)
            self.assertEqual(len(vertices), 2)
            np.testing.assert_allclose(vertices["z"].tolist(), [0.0, 3.0])

    def test_csv(self):
        points = np.array([[0.5, -1.5, 2.25]])
        header = {
            "sequence": 1,
            "cameraPosition": [0.0, 1.0, 2.0],
            "cameraOrientation": [0.0, 0.0, 0.0, 1.0],
            "cameraEuler": [0.0, 90.0, 0.0],
        }

        with tempfile.TemporaryDirectory() as folder:
            path = os.path.join(folder, "frame.csv")
            receiver.write_csv(path, points, header)
            with open(path, encoding="utf-8") as handle:
                lines = handle.read().splitlines()

        self.assertEqual(lines[0], "# sequence 1")
        self.assertEqual(lines[1], "# camera 0.0000 1.0000 2.0000")
        self.assertEqual(lines[3], "# euler pitch 0.00 yaw 90.00 roll 0.00 degrees")
        self.assertEqual(lines[4], "x,y,z")
        self.assertEqual(lines[5], "0.5000,-1.5000,2.2500")


if __name__ == "__main__":
    unittest.main()
