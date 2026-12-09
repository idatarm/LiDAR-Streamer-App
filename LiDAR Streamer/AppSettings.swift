//
//  AppSettings.swift
//  LiDAR Streamer
//
//  Connection and stream settings, persisted between launches.
//

import Combine
import CoreGraphics
import Foundation

final class AppSettings: ObservableObject {

    private enum Key {
        static let host = "stream.host"
        static let port = "stream.port"
        static let framesPerSecond = "stream.fps"
        static let sendCameraImage = "stream.sendCameraImage"
        static let sendConfidence = "stream.sendConfidence"
        static let sendWorldPoints = "stream.sendWorldPoints"
        static let compressPoints = "stream.compressPoints"
        static let pointStride = "stream.pointStride"
        static let imageMaxDimension = "stream.imageMaxDimension"
    }

    private let defaults: UserDefaults

    @Published var host: String {
        didSet { defaults.set(host, forKey: Key.host) }
    }

    @Published var port: Int {
        didSet { defaults.set(port, forKey: Key.port) }
    }

    @Published var framesPerSecond: Int {
        didSet { defaults.set(framesPerSecond, forKey: Key.framesPerSecond) }
    }

    @Published var sendCameraImage: Bool {
        didSet { defaults.set(sendCameraImage, forKey: Key.sendCameraImage) }
    }

    @Published var sendConfidence: Bool {
        didSet { defaults.set(sendConfidence, forKey: Key.sendConfidence) }
    }

    @Published var sendWorldPoints: Bool {
        didSet { defaults.set(sendWorldPoints, forKey: Key.sendWorldPoints) }
    }

    @Published var compressPoints: Bool {
        didSet { defaults.set(compressPoints, forKey: Key.compressPoints) }
    }

    @Published var pointStride: Int {
        didSet { defaults.set(pointStride, forKey: Key.pointStride) }
    }

    @Published var imageMaxDimension: Int {
        didSet { defaults.set(imageMaxDimension, forKey: Key.imageMaxDimension) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        self.host = defaults.string(forKey: Key.host) ?? ""

        let storedPort = defaults.integer(forKey: Key.port)
        self.port = storedPort == 0 ? 8888 : storedPort

        let storedRate = defaults.integer(forKey: Key.framesPerSecond)
        self.framesPerSecond = storedRate == 0 ? 10 : min(max(storedRate, 1), 30)

        self.sendCameraImage = defaults.object(forKey: Key.sendCameraImage) as? Bool ?? true
        self.sendConfidence = defaults.object(forKey: Key.sendConfidence) as? Bool ?? false
        self.sendWorldPoints = defaults.object(forKey: Key.sendWorldPoints) as? Bool ?? true
        self.compressPoints = defaults.object(forKey: Key.compressPoints) as? Bool ?? true

        let storedStride = defaults.integer(forKey: Key.pointStride)
        self.pointStride = [1, 2, 4].contains(storedStride) ? storedStride : 2

        let storedDimension = defaults.integer(forKey: Key.imageMaxDimension)
        self.imageMaxDimension = storedDimension == 0 ? 960 : storedDimension
    }

    /// Snapshot of the values the capture service uses while streaming.
    var streamConfiguration: StreamConfiguration {
        StreamConfiguration(framesPerSecond: framesPerSecond,
                            sendCameraImage: sendCameraImage,
                            sendConfidence: sendConfidence,
                            sendWorldPoints: sendWorldPoints,
                            compressPoints: compressPoints,
                            pointStride: pointStride,
                            imageQuality: 0.5,
                            imageMaxDimension: CGFloat(imageMaxDimension))
    }
}
