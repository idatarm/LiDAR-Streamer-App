//
//  ScanLibrary.swift
//  LiDAR Streamer
//
//  The scans saved on this iPhone: folders in Documents/Scans.
//

import Combine
import Foundation
import UIKit

final class ScanLibrary: ObservableObject {

    @Published private(set) var scans: [Scan] = []
    @Published private(set) var totalBytes = 0

    let rootURL: URL

    init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        rootURL = documents.appendingPathComponent("Scans", isDirectory: true)
        try? FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    }

    var summary: String {
        guard !scans.isEmpty else { return "Saved on this iPhone" }
        let size = ByteCountFormatter.string(fromByteCount: Int64(totalBytes), countStyle: .file)
        let count = "\(scans.count) \(scans.count == 1 ? "scan" : "scans")"
        return "Saved on this iPhone · \(count) · \(size)"
    }

    func refresh() {
        let fileManager = FileManager.default
        let folders = (try? fileManager.contentsOfDirectory(at: rootURL,
                                                            includingPropertiesForKeys: [.isDirectoryKey],
                                                            options: [.skipsHiddenFiles])) ?? []

        var loaded: [Scan] = []
        for folder in folders {
            let metadataURL = folder.appendingPathComponent(ScanFile.metadataName)
            guard let data = try? Data(contentsOf: metadataURL),
                  let metadata = try? JSONDecoder().decode(ScanMetadata.self, from: data) else {
                continue
            }
            let thumbnailURL = folder.appendingPathComponent(ScanFile.thumbnailName)
            let thumbnail = UIImage(contentsOfFile: thumbnailURL.path)
            loaded.append(Scan(metadata: metadata,
                               folderURL: folder,
                               byteCount: folderSize(folder),
                               thumbnail: thumbnail))
        }

        scans = loaded.sorted { $0.createdAt > $1.createdAt }
        totalBytes = loaded.reduce(0) { $0 + $1.byteCount }
    }

    func makeRecorder(name: String) throws -> ScanRecorder {
        let folder = rootURL.appendingPathComponent(UUID().uuidString, isDirectory: true)
        return try ScanRecorder(name: name, folderURL: folder)
    }

    func delete(_ scan: Scan) {
        try? FileManager.default.removeItem(at: scan.folderURL)
        refresh()
    }

    // MARK: - Private

    private func folderSize(_ folder: URL) -> Int {
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(at: folder,
                                                              includingPropertiesForKeys: keys) else {
            return 0
        }

        var total = 0
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isRegularFile == true {
                total += values?.fileSize ?? 0
            }
        }
        return total
    }
}
