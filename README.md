# LiDAR Streamer

Streams the iPhone's LiDAR data to a computer over TCP/IP on the same Wi-Fi
network. For every frame the phone turns the smoothed depth map into world-space
x, y, z coordinates and sends them with the camera position and orientation (a
quaternion and pitch, yaw, roll); a short Python script on the computer writes the
coordinates as point clouds you can open in MeshLab, CloudCompare or Blender.

## iPhone app

1. Run the app on an iPhone or iPad **Pro with a LiDAR scanner** (iPhone 12 Pro and
   later, iPad Pro 2020 and later). The simulator cannot capture depth.
2. Tap the settings button, enter the computer's address and port, tap **Done**.
3. Tap **Start Streaming**. The status pill turns green and shows the frame count
   and the bytes sent; the small DEPTH thumbnail is the live depth map.

Settings cover the frame rate (1–30 fps), whether the phone sends x, y, z
coordinates or the raw depth map, whether color frames are sent, the color frame
size and whether confidence values are sent. Frames are dropped rather than queued
when Wi-Fi cannot keep up, so the phone never stalls the camera.

With **Send 3D coordinates (x, y, z)** on, the phone compresses each frame's
points: it samples the depth grid every *N* pixels (Half detail by default, every
second one), stores each coordinate as a 5 mm step from the camera position and
deflates the grid, which comes to roughly 30–60 KB per frame instead of 590 KB.
The accuracy is a few millimetres — plenty for viewing and rebuilding a scene.
**Point detail** picks Full, Half or Quarter; **Compress points** off sends raw
Float32 points at full resolution. Turning 3D coordinates off sends a half-precision
depth map (about 100 KB) and the script unprojects it with the same pose.

## Computer

You need Python 3 and numpy. The receiver binds to a TCP port, so allow it through
the firewall when the system asks.

```sh
python3 -m pip install numpy          # required
python3 -m pip install pillow open3d   # optional: colored clouds, live view
python3 receiver/lidar_receiver.py
```

It prints its address, for example:

```
Listening on 192.168.1.42:8888
```

That is the address to enter in the app. Point clouds are written to
`captures/` as `frame_00010.ply` and `latest.ply` (always the newest cloud).
Open them with MeshLab or CloudCompare; world units are metres, Y is up because
the AR session uses gravity alignment. Each saved frame also prints its camera
position and yaw.

Useful options:

| Option | Meaning |
| --- | --- |
| `--port 8888` | port to listen on |
| `--save-every 10` | save every Nth frame, `0` disables saving |
| `--max-distance 6.0` | ignore points beyond this many metres |
| `--csv` | also write each saved frame's x, y, z rows as CSV |
| `--color` | color the cloud from the camera image (needs pillow) |
| `--live` | live 3D view (needs open3d) |
| `--save-color` | also write the camera JPEG of each saved frame |

With `--csv` every saved frame also gets `frame_00010.csv` (and `latest.csv`)
holding one `x,y,z` row per point, with the camera pose in comment lines at the
top, ready for Excel, pandas or a robot or game engine.

## Troubleshooting

- **Camera preview is black** — camera access is off for the app; allow it in
  Settings. The app shows a banner saying so.
- **"LiDAR scanner not available"** — this device has no LiDAR scanner, so the app
  can only show its interface.
- **Connection refused** — the receiver is not running or not on that port.
- **unreachable / timed out** — both devices must be on the same Wi-Fi network,
  and the computer's firewall must allow inbound connections on the port.
- No frames arrive — check that the app shows "Streaming" and that the frame count
  grows; lower the frame rate or turn color frames off if Wi-Fi is the bottleneck.

## Wire protocol

Every frame is a binary packet (big-endian lengths):

```
magic       UInt32   0x4C445331 ("LDS1")
headerLen   UInt32   byte length of the JSON header
payloadLen  UInt32   byte length of the binary payload
header      JSON     frame geometry, camera pose, blob table
payload     bytes    the blobs the header describes
```

The header looks like this:

```json
{
  "version": 1,
  "sequence": 42,
  "timestamp": 1234.567,
  "width": 256, "height": 192,
  "intrinsics": [fx, fy, cx, cy],
  "imageIntrinsics": [fx, fy, cx, cy],
  "imageWidth": 1920, "imageHeight": 1440,
  "cameraTransform": [16 doubles, column-major],
  "cameraPosition": [x, y, z],
  "cameraOrientation": [qx, qy, qz, qw],
  "cameraEuler": [pitch, yaw, roll],
  "pointsOrigin": [x, y, z],
  "pointsScale": 0.005,
  "pointStride": 2,
  "blobs": {
    "points":     {"offset": 0, "length": 41234, "encoding": "i16z", "width": 128, "height": 96, "components": 3},
    "confidence": {"offset": 41234, "length": 49152, "encoding": "u8", "width": 256, "height": 192},
    "color":      {"offset": 90386, "length": 54321, "encoding": "jpeg", "width": 960, "height": 720}
  }
}
```

With compression on, `points` is a deflated grid of Int16 triples: each coordinate
is `(value - pointsOrigin) / pointsScale` metres, `32767` marks an empty cell, and
the grid is sampled every `pointStride` pixels, so a grid cell at (row, column) is
the depth pixel at (row × stride, column × stride) — which is also how colors are
sampled. With compression off the same blob is plain Float32 at full resolution
(`"encoding": "f32"`), with `nan` for empty cells. When 3D coordinates are turned
off, a `depth` blob (Float16, metres, the depth map's own resolution) replaces
`points` and the script unprojects it with `intrinsics` and `cameraTransform`.

Either way `intrinsics` are scaled to the depth resolution, `cameraOrientation` is
the camera's rotation in world space as a quaternion, and `cameraEuler` gives the
same rotation as pitch (up positive), yaw (from -Z toward +X) and roll in degrees.
Color frames are JPEG in the camera's native sensor orientation, so depth pixels and
color pixels line up.


## Scans on the iPhone

The red button beside **Start Streaming** records the same depth frames to a scan
on the phone, whether or not the computer is streaming. Tap it again to stop, and
use the pause button to hold a scan without closing it; paused time is not counted.

The scans button at the top right opens **Scans**, which lists every saved scan
newest first with its depth thumbnail, date, duration and frame count. Tap a scan to
see its details, or swipe a row to delete it. **Share .ply** rebuilds the scan into
one merged point cloud downsampled to a 2 cm grid and opens the share sheet, so the
file can be AirDropped to the computer or opened in Files.

Scans live in the app's Documents folder (`Scans/<id>/`), with `session.bin` holding
the depth frames, `scan.json` its metadata and `thumb.png` the depth thumbnail.
They stay on the phone until the app is deleted.
