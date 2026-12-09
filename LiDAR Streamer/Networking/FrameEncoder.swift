//
//  FrameEncoder.swift
//  LiDAR Streamer
//
//  Binary framing shared by the app and receiver/lidar_receiver.py.
//

import Foundation

/// Every frame on the wire is:
///
///     magic       UInt32 big endian   0x4C445331 ("LDS1")
///     headerLen   UInt32 big endian   byte length of the JSON header
///     payloadLen  UInt32 big endian   byte length of the binary payload
///     header      JSON (UTF-8)
///     payload     raw blobs; offsets in the header refer to this buffer
///
/// The header carries the frame geometry, the camera pose and a `blobs`
/// dictionary with `offset`, `length`, `encoding`, `width` and `height` for each
/// blob (`depth`, `confidence`, `color`).
enum LidarStreamProtocol {
    static let magic: UInt32 = 0x4C44_5331
    static let version = 1
}

enum FrameEncoder {

    static func packet(header: [String: Any], payload: Data) -> Data? {
        guard JSONSerialization.isValidJSONObject(header),
              let headerData = try? JSONSerialization.data(withJSONObject: header) else {
            return nil
        }

        var packet = Data()
        packet.reserveCapacity(12 + headerData.count + payload.count)
        packet.appendBigEndian(LidarStreamProtocol.magic)
        packet.appendBigEndian(UInt32(headerData.count))
        packet.appendBigEndian(UInt32(payload.count))
        packet.append(headerData)
        packet.append(payload)
        return packet
    }
}

private extension Data {

    mutating func appendBigEndian(_ value: UInt32) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }
}
