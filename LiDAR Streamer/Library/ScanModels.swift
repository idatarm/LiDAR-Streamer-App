//
//  ScanModels.swift
//  LiDAR Streamer
//
//  Saved scans: metadata on disk and the value the library lists.
//

import Foundation
import UIKit

struct ScanMetadata: Codable {
    var id: UUID
    var name: String
    var createdAt: Date
    var duration: Double
    var frameCount: Int
    var width: Int
    var height: Int
}

struct Scan: Identifiable {

    let metadata: ScanMetadata
    let folderURL: URL
    let byteCount: Int
    let thumbnail: UIImage?

    var id: UUID { metadata.id }
    var name: String { metadata.name }
    var createdAt: Date { metadata.createdAt }
    var sessionURL: URL { folderURL.appendingPathComponent(ScanFile.sessionName) }

    /// "18 Feb · 12.4 s · 341 frames"
    var subtitle: String {
        let date = createdAt.formatted(.dateTime.day().month(.abbreviated))
        let duration = String(format: "%.1f s", metadata.duration)
        return "\(date) · \(duration) · \(metadata.frameCount) frames"
    }

    var sizeText: String {
        ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)
    }

    var resolutionText: String {
        guard metadata.width > 0 else { return "—" }
        return "\(metadata.width) × \(metadata.height)"
    }
}

/// Layout of a saved scan folder and of one record inside `session.bin`,
/// all values little endian:
///
///     magic UInt32, width UInt16, height UInt16,
///     intrinsics 4 × Float32, cameraTransform 16 × Float32, depth Float32
enum ScanFile {
    static let magic: UInt32 = 0x4C53_4331
    static let headerSize = 88
    static let sessionName = "session.bin"
    static let metadataName = "scan.json"
    static let thumbnailName = "thumb.png"
}
