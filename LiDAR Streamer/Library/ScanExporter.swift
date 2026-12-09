//
//  ScanExporter.swift
//  LiDAR Streamer
//
//  Rebuilds a saved scan into one point cloud for the share sheet.
//

import Foundation

enum ScanExporter {

    enum ExportError: LocalizedError {
        case unreadable
        case empty

        var errorDescription: String? {
            switch self {
            case .unreadable:
                return "This scan's file could not be read."
            case .empty:
                return "This scan has no points to export."
            }
        }
    }

    private struct RecordHeader {
        let width: Int
        let height: Int
        let intrinsics: [Float]
        let transform: [Float]
    }

    /// Merges every frame into one voxel-downsampled cloud and writes a .ply.
    static func exportPLY(for scan: Scan,
                          voxel: Float = 0.02,
                          maxPoints: Int = 2_000_000) throws -> URL {
        let input: FileHandle
        do {
            input = try FileHandle(forReadingFrom: scan.sessionURL)
        } catch {
            throw ExportError.unreadable
        }
        defer { try? input.close() }

        var vertices = Data()
        var seen = Set<Int64>()

        while true {
            guard let rawHeader = try? input.read(upToCount: ScanFile.headerSize),
                  rawHeader.count == ScanFile.headerSize,
                  let header = parse(rawHeader) else {
                break
            }

            let byteCount = header.width * header.height * 4
            guard let depthData = try? input.read(upToCount: byteCount),
                  depthData.count == byteCount else {
                break
            }

            append(pointsFrom: depthData,
                   header: header,
                   voxel: voxel,
                   maxPoints: maxPoints,
                   vertices: &vertices,
                   seen: &seen)
        }

        guard vertices.count >= 12 else { throw ExportError.empty }
        return try write(vertices: vertices, name: scan.name)
    }

    // MARK: - Records

    private static func parse(_ data: Data) -> RecordHeader? {
        guard data.uint32LE(at: 0) == ScanFile.magic,
              let width = data.uint16LE(at: 4),
              let height = data.uint16LE(at: 6),
              width > 0, height > 0, width <= 4096, height <= 4096 else {
            return nil
        }

        var intrinsics = [Float](repeating: 0, count: 4)
        for index in 0..<4 {
            guard let bits = data.uint32LE(at: 8 + index * 4) else { return nil }
            intrinsics[index] = Float(bitPattern: bits)
        }

        var transform = [Float](repeating: 0, count: 16)
        for index in 0..<16 {
            guard let bits = data.uint32LE(at: 24 + index * 4) else { return nil }
            transform[index] = Float(bitPattern: bits)
        }

        return RecordHeader(width: Int(width), height: Int(height),
                            intrinsics: intrinsics, transform: transform)
    }

    // MARK: - Points

    private static func append(pointsFrom depthData: Data,
                               header: RecordHeader,
                               voxel: Float,
                               maxPoints: Int,
                               vertices: inout Data,
                               seen: inout Set<Int64>) {
        let fx = header.intrinsics[0]
        let fy = header.intrinsics[1]
        let cx = header.intrinsics[2]
        let cy = header.intrinsics[3]
        guard fx > 0, fy > 0 else { return }

        let cell = max(voxel, 0.001)
        let transform = header.transform
        let limit = maxPoints * 12
        let width = header.width
        let height = header.height

        depthData.withUnsafeBytes { raw in
            guard let values = raw.baseAddress?.assumingMemoryBound(to: Float.self) else { return }

            for row in 0..<height {
                for column in 0..<width {
                    let distance = values[row * width + column]
                    guard distance.isFinite, distance > 0.05, distance < 8 else { continue }

                    // ARKit camera space: x right, y up, z backwards.
                    let cameraX = (Float(column) - cx) * distance / fx
                    let cameraY = -(Float(row) - cy) * distance / fy
                    let cameraZ = -distance

                    let worldX = transform[0] * cameraX + transform[4] * cameraY
                        + transform[8] * cameraZ + transform[12]
                    let worldY = transform[1] * cameraX + transform[5] * cameraY
                        + transform[9] * cameraZ + transform[13]
                    let worldZ = transform[2] * cameraX + transform[6] * cameraY
                        + transform[10] * cameraZ + transform[14]

                    let key = voxelKey(worldX, worldY, worldZ, cell)
                    guard !seen.contains(key) else { continue }
                    seen.insert(key)

                    vertices.appendFloatLE(worldX)
                    vertices.appendFloatLE(worldY)
                    vertices.appendFloatLE(worldZ)

                    if vertices.count >= limit {
                        return
                    }
                }
            }
        }
    }

    private static func voxelKey(_ x: Float, _ y: Float, _ z: Float, _ cell: Float) -> Int64 {
        let ix = Int64(clamping: Int((x / cell).rounded(.down)))
        let iy = Int64(clamping: Int((y / cell).rounded(.down)))
        let iz = Int64(clamping: Int((z / cell).rounded(.down)))
        return ((ix & 0x1F_FFFF) << 42) | ((iy & 0x1F_FFFF) << 21) | (iz & 0x1F_FFFF)
    }

    // MARK: - Writing

    private static func write(vertices: Data, name: String) throws -> URL {
        let count = vertices.count / 12
        let lines = [
            "ply",
            "format binary_little_endian 1.0",
            "comment recorded with LiDAR Streamer",
            "element vertex \(count)",
            "property float x",
            "property float y",
            "property float z",
            "end_header"
        ]
        let header = (lines.joined(separator: "\n") + "\n").data(using: .utf8) ?? Data()

        let safeName = name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(safeName).ply")
        try? FileManager.default.removeItem(at: url)
        FileManager.default.createFile(atPath: url.path, contents: nil)

        let output = try FileHandle(forWritingTo: url)
        try output.write(contentsOf: header)
        try output.write(contentsOf: vertices)
        try output.close()
        return url
    }
}

// MARK: - Little endian reading

extension Data {

    func uint16LE(at offset: Int) -> UInt16? {
        guard offset >= 0, count >= offset + 2 else { return nil }
        return withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self).littleEndian
        }
    }

    func uint32LE(at offset: Int) -> UInt32? {
        guard offset >= 0, count >= offset + 4 else { return nil }
        return withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian
        }
    }
}
