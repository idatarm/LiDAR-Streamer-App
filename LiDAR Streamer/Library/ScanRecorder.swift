//
//  ScanRecorder.swift
//  LiDAR Streamer
//
//  Writes captured depth frames to a scan folder on the phone.
//

import Combine
import Foundation
import UIKit

/// One depth frame with everything needed to unproject it later.
struct RecordedFrame {
    let width: Int
    let height: Int
    /// fx, fy, cx, cy at the depth map's resolution.
    let intrinsics: [Float]
    /// Camera pose, column-major 4 × 4.
    let cameraTransform: [Float]
    /// Row-major Float32 depths in metres.
    let depth: Data
}

enum ScanRecorderError: LocalizedError {
    case cannotCreateFile

    var errorDescription: String? {
        "The scan file could not be created."
    }
}

final class ScanRecorder: ObservableObject {

    let folderURL: URL
    let sessionURL: URL

    @Published private(set) var frameCount = 0
    @Published private(set) var isPaused = false
    @Published private(set) var thumbnail: UIImage?

    private(set) var metadata: ScanMetadata

    private let handle: FileHandle
    private let queue = DispatchQueue(label: "lidar.scan.recorder")
    private let startedAt: Date
    private var pausedAt: Date?
    private var pausedTotal: TimeInterval = 0
    private var written = 0
    private var closed = false

    init(name: String, folderURL: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: folderURL, withIntermediateDirectories: true)

        let sessionURL = folderURL.appendingPathComponent(ScanFile.sessionName)
        guard fileManager.createFile(atPath: sessionURL.path, contents: nil) else {
            throw ScanRecorderError.cannotCreateFile
        }

        self.folderURL = folderURL
        self.sessionURL = sessionURL
        self.handle = try FileHandle(forWritingTo: sessionURL)
        self.startedAt = Date()
        self.metadata = ScanMetadata(id: UUID(),
                                      name: name,
                                      createdAt: startedAt,
                                      duration: 0,
                                      frameCount: 0,
                                      width: 0,
                                      height: 0)
        save(metadata)
    }

    // MARK: - Reading state

    /// Seconds recorded so far, paused time excluded.
    var elapsed: TimeInterval {
        let end = pausedAt ?? Date()
        return max(0, end.timeIntervalSince(startedAt) - pausedTotal)
    }

    var timeText: String {
        let total = Int(elapsed.rounded())
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    var statusLine: String {
        "\(timeText) · \(frameCount) frame\(frameCount == 1 ? "" : "s")"
    }

    // MARK: - Recording

    func append(_ frame: RecordedFrame) {
        queue.async {
            guard !self.isPaused, !self.closed else { return }

            if let record = ScanRecordCodec.record(frame) {
                try? self.handle.write(contentsOf: record)
            }

            self.written += 1
            let count = self.written

            DispatchQueue.main.async {
                self.frameCount = count
            }

            if count == 1 {
                var metadata = self.metadata
                metadata.width = frame.width
                metadata.height = frame.height
                self.metadata = metadata
                self.makeThumbnail(from: frame)
            }
        }
    }

    func pause() {
        guard !isPaused else { return }
        isPaused = true
        pausedAt = Date()
    }

    func resume() {
        guard isPaused else { return }
        if let pausedAt {
            pausedTotal += Date().timeIntervalSince(pausedAt)
        }
        pausedAt = nil
        isPaused = false
    }

    /// Closes the file and writes the final metadata.
    func finish() {
        queue.sync {
            guard !self.closed else { return }
            self.closed = true
            try? self.handle.close()

            var metadata = self.metadata
            metadata.duration = self.elapsed
            metadata.frameCount = self.written
            self.save(metadata)
        }
    }

    /// Closes the file and removes the folder, for a scan with no frames.
    func discard() {
        queue.sync {
            guard !self.closed else { return }
            self.closed = true
            try? self.handle.close()
            try? FileManager.default.removeItem(at: self.folderURL)
        }
    }

    // MARK: - Private

    private func makeThumbnail(from frame: RecordedFrame) {
        guard let image = DepthColorizer.image(from: DepthImage(width: frame.width,
                                                                 height: frame.height,
                                                                 data: frame.depth)),
              let png = image.pngData() else { return }
        try? png.write(to: folderURL.appendingPathComponent(ScanFile.thumbnailName))
        DispatchQueue.main.async {
            self.thumbnail = image
        }
    }

    private func save(_ metadata: ScanMetadata) {
        guard let data = try? JSONEncoder().encode(metadata) else { return }
        try? data.write(to: folderURL.appendingPathComponent(ScanFile.metadataName))
    }
}

enum ScanRecordCodec {

    static func record(_ frame: RecordedFrame) -> Data? {
        guard frame.width > 0, frame.height > 0,
              frame.intrinsics.count == 4, frame.cameraTransform.count == 16,
              frame.depth.count == frame.width * frame.height * 4 else {
            return nil
        }

        var data = Data(capacity: ScanFile.headerSize + frame.depth.count)
        data.appendUInt32LE(ScanFile.magic)
        data.appendUInt16LE(UInt16(clamping: frame.width))
        data.appendUInt16LE(UInt16(clamping: frame.height))
        for value in frame.intrinsics {
            data.appendFloatLE(value)
        }
        for value in frame.cameraTransform {
            data.appendFloatLE(value)
        }
        data.append(frame.depth)
        return data
    }
}

// MARK: - Little endian writing

extension Data {

    mutating func appendUInt16LE(_ value: UInt16) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    mutating func appendUInt32LE(_ value: UInt32) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    mutating func appendFloatLE(_ value: Float) {
        appendUInt32LE(value.bitPattern)
    }
}
