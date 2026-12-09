//
//  LidarCaptureService.swift
//  LiDAR Streamer
//
//  Runs the AR session, captures smoothed LiDAR depth and feeds the streamer
//  and the on-phone recorder.
//

import ARKit
import AVFoundation
import Combine
import CoreVideo
import Foundation
import UIKit

struct StreamConfiguration {
    var framesPerSecond = 10
    var sendCameraImage = true
    var sendConfidence = false
    var sendWorldPoints = true
    var compressPoints = true
    var pointStride = 2
    var imageQuality: CGFloat = 0.5
    var imageMaxDimension: CGFloat = 960
}

final class LidarCaptureService: NSObject, ObservableObject {

    @Published private(set) var isSupported = false
    @Published private(set) var depthPreview: UIImage?
    @Published private(set) var failureMessage: String?
    @Published private(set) var needsCameraPermission = false

    let session = ARSession()

    /// Values copied from the settings when streaming or recording starts.
    var configuration = StreamConfiguration()

    /// Set while streaming; receives one framed packet per captured frame.
    var frameHandler: ((Data) -> Void)?

    /// Set while recording a scan on the phone.
    var recorder: ScanRecorder?

    private var lastFrameTimestamp: TimeInterval = 0
    private var lastPreviewTimestamp: TimeInterval = 0
    private var sequence = 0

    /// One captured depth frame, shared by the streamer and the recorder.
    private struct CapturedFrame {
        let depth: DepthImage
        let depthIntrinsics: [Double]
        let imageIntrinsics: [Double]
        let cameraTransform: [Double]

        var recorded: RecordedFrame {
            RecordedFrame(width: depth.width,
                          height: depth.height,
                          intrinsics: depthIntrinsics.map(Float.init),
                          cameraTransform: cameraTransform.map(Float.init),
                          depth: depth.data)
        }
    }

    override init() {
        super.init()
        isSupported = ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth)
            && ARWorldTrackingConfiguration.isSupported
        session.delegateQueue = DispatchQueue(label: "lidar.arksession", qos: .userInitiated)
        session.delegate = self
    }

    // MARK: - Session

    func startSession() {
        guard isSupported else {
            failureMessage = "This device has no LiDAR scanner."
            return
        }

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            runSession()

        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    if granted {
                        self.runSession()
                    } else {
                        self.needsCameraPermission = true
                    }
                }
            }

        default:
            needsCameraPermission = true
        }
    }

    func pauseSession() {
        session.pause()
    }

    private func runSession() {
        let sessionConfiguration = ARWorldTrackingConfiguration()
        sessionConfiguration.worldAlignment = .gravity
        sessionConfiguration.planeDetection = []
        sessionConfiguration.frameSemantics.insert(.smoothedSceneDepth)
        session.run(sessionConfiguration, options: [.resetTracking, .removeExistingAnchors])
        failureMessage = nil
        needsCameraPermission = false
    }

    // MARK: - Frames

    private func depthBuffer(for frame: ARFrame) -> CVPixelBuffer? {
        frame.smoothedSceneDepth?.depthMap ?? frame.sceneDepth?.depthMap
    }

    private func confidenceBuffer(for frame: ARFrame) -> CVPixelBuffer? {
        frame.smoothedSceneDepth?.confidenceMap ?? frame.sceneDepth?.confidenceMap
    }

    private func makePreview(from frame: ARFrame) -> UIImage? {
        guard let depthBuffer = depthBuffer(for: frame),
              let depth = DepthReader.depthImage(from: depthBuffer) else {
            return nil
        }
        return DepthColorizer.image(from: depth)
    }

    private func capturedFrame(for frame: ARFrame) -> CapturedFrame? {
        guard let depthBuffer = depthBuffer(for: frame),
              let depth = DepthReader.depthImage(from: depthBuffer) else {
            return nil
        }

        let intrinsics = frame.camera.intrinsics
        let imageResolution = frame.camera.imageResolution
        let depthScaleX = Double(depth.width) / Double(imageResolution.width)
        let depthScaleY = Double(depth.height) / Double(imageResolution.height)

        let depthIntrinsics: [Double] = [
            Double(intrinsics[0][0]) * depthScaleX,
            Double(intrinsics[1][1]) * depthScaleY,
            Double(intrinsics[2][0]) * depthScaleX,
            Double(intrinsics[2][1]) * depthScaleY
        ]
        let imageIntrinsics: [Double] = [
            Double(intrinsics[0][0]),
            Double(intrinsics[1][1]),
            Double(intrinsics[2][0]),
            Double(intrinsics[2][1])
        ]

        let transform = frame.camera.transform
        let cameraTransform: [Double] = [
            Double(transform.columns.0.x), Double(transform.columns.0.y),
            Double(transform.columns.0.z), Double(transform.columns.0.w),
            Double(transform.columns.1.x), Double(transform.columns.1.y),
            Double(transform.columns.1.z), Double(transform.columns.1.w),
            Double(transform.columns.2.x), Double(transform.columns.2.y),
            Double(transform.columns.2.z), Double(transform.columns.2.w),
            Double(transform.columns.3.x), Double(transform.columns.3.y),
            Double(transform.columns.3.z), Double(transform.columns.3.w)
        ]

        return CapturedFrame(depth: depth,
                             depthIntrinsics: depthIntrinsics,
                             imageIntrinsics: imageIntrinsics,
                             cameraTransform: cameraTransform)
    }

    private func makePacket(from frame: ARFrame, captured: CapturedFrame) -> Data? {
        let depth = captured.depth
        let transform = frame.camera.transform

        var payload = Data()
        var blobs: [String: Any] = [:]
        var extraHeader: [String: Any] = [:]

        if configuration.sendWorldPoints {
            let points = worldPoints(from: depth, intrinsics: captured.depthIntrinsics, transform: transform)
            let origin = [Double(transform.columns.3.x),
                          Double(transform.columns.3.y),
                          Double(transform.columns.3.z)]
            let scale: Float = 0.005

            if configuration.compressPoints,
               let compressed = PointCompression.compress(worldPoints: points,
                                                          width: depth.width,
                                                          height: depth.height,
                                                          stride: configuration.pointStride,
                                                          origin: origin,
                                                          scale: scale) {
                blobs["points"] = blob(offset: payload.count,
                                        length: compressed.data.count,
                                        encoding: "i16z",
                                        width: compressed.width,
                                        height: compressed.height,
                                        components: 3)
                payload.append(compressed.data)
                extraHeader["pointsOrigin"] = origin
                extraHeader["pointsScale"] = Double(scale)
                extraHeader["pointStride"] = max(configuration.pointStride, 1)
            } else {
                blobs["points"] = blob(offset: payload.count,
                                        length: points.count,
                                        encoding: "f32",
                                        width: depth.width,
                                        height: depth.height,
                                        components: 3)
                payload.append(points)
            }
        } else {
            let halfDepth = DepthReader.halfDepth(from: depth)
            blobs["depth"] = blob(offset: payload.count,
                                   length: halfDepth.count,
                                   encoding: "f16",
                                   width: depth.width,
                                   height: depth.height)
            payload.append(halfDepth)
        }

        if configuration.sendConfidence,
           let confidenceBuffer = confidenceBuffer(for: frame),
           let confidence = DepthReader.confidenceImage(from: confidenceBuffer) {
            blobs["confidence"] = blob(offset: payload.count,
                                       length: confidence.data.count,
                                       encoding: "u8",
                                       width: confidence.width,
                                       height: confidence.height)
            payload.append(confidence.data)
        }

        let imageResolution = frame.camera.imageResolution

        if configuration.sendCameraImage,
           let image = DepthReader.jpeg(from: frame.capturedImage,
                                        maxDimension: configuration.imageMaxDimension,
                                        quality: configuration.imageQuality) {
            blobs["color"] = blob(offset: payload.count,
                                  length: image.data.count,
                                  encoding: "jpeg",
                                  width: image.width,
                                  height: image.height)
            payload.append(image.data)
        }

        sequence += 1

        var header: [String: Any] = [
            "version": LidarStreamProtocol.version,
            "sequence": sequence,
            "timestamp": frame.timestamp,
            "width": depth.width,
            "height": depth.height,
            "intrinsics": captured.depthIntrinsics,
            "imageIntrinsics": captured.imageIntrinsics,
            "imageWidth": Int(imageResolution.width),
            "imageHeight": Int(imageResolution.height),
            "cameraTransform": captured.cameraTransform,
            "cameraPosition": [Double(transform.columns.3.x),
                               Double(transform.columns.3.y),
                               Double(transform.columns.3.z)],
            "cameraOrientation": CameraOrientation.quaternion(of: transform),
            "cameraEuler": CameraOrientation.euler(of: transform),
            "blobs": blobs
        ]

        for (key, value) in extraHeader {
            header[key] = value
        }

        return FrameEncoder.packet(header: header, payload: payload)
    }

    /// World-space x, y, z for every depth pixel, in the depth map's grid,
    /// with NaN where there is no depth. The computer can plot these directly.
    private func worldPoints(from depth: DepthImage,
                              intrinsics: [Double],
                              transform: simd_float4x4) -> Data {
        let fx = Float(intrinsics[0])
        let fy = Float(intrinsics[1])
        let cx = Float(intrinsics[2])
        let cy = Float(intrinsics[3])
        let width = depth.width
        let height = depth.height
        var points = [Float](repeating: .nan, count: width * height * 3)

        guard fx > 0, fy > 0 else {
            return points.withUnsafeBufferPointer { Data(buffer: $0) }
        }

        depth.data.withUnsafeBytes { raw in
            guard let depths = raw.baseAddress?.assumingMemoryBound(to: Float.self) else { return }
            for row in 0..<height {
                for column in 0..<width {
                    let distance = depths[row * width + column]
                    guard distance.isFinite, distance > 0.05, distance < 8 else { continue }

                    // ARKit camera space: x right, y up, z backwards.
                    let cameraX = (Float(column) - cx) * distance / fx
                    let cameraY = -(Float(row) - cy) * distance / fy
                    let cameraZ = -distance

                    let worldX = transform.columns.0.x * cameraX
                        + transform.columns.1.x * cameraY
                        + transform.columns.2.x * cameraZ
                        + transform.columns.3.x
                    let worldY = transform.columns.0.y * cameraX
                        + transform.columns.1.y * cameraY
                        + transform.columns.2.y * cameraZ
                        + transform.columns.3.y
                    let worldZ = transform.columns.0.z * cameraX
                        + transform.columns.1.z * cameraY
                        + transform.columns.2.z * cameraZ
                        + transform.columns.3.z

                    let index = (row * width + column) * 3
                    points[index] = worldX
                    points[index + 1] = worldY
                    points[index + 2] = worldZ
                }
            }
        }

        return points.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    private func blob(offset: Int,
                       length: Int,
                       encoding: String,
                       width: Int,
                       height: Int,
                       components: Int = 1) -> [String: Any] {
        ["offset": offset,
         "length": length,
         "encoding": encoding,
         "width": width,
         "height": height,
         "components": components]
    }
}

// MARK: - ARSessionDelegate

extension LidarCaptureService: ARSessionDelegate {

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let timestamp = frame.timestamp

        if timestamp - lastPreviewTimestamp >= 0.2, let preview = makePreview(from: frame) {
            lastPreviewTimestamp = timestamp
            DispatchQueue.main.async { self.depthPreview = preview }
        }

        let interval = 1.0 / Double(max(configuration.framesPerSecond, 1))
        guard timestamp - lastFrameTimestamp >= interval else { return }
        lastFrameTimestamp = timestamp

        guard let captured = capturedFrame(for: frame) else { return }

        recorder?.append(captured.recorded)

        guard let handler = frameHandler else { return }
        guard let packet = makePacket(from: frame, captured: captured) else { return }
        handler(packet)
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        DispatchQueue.main.async {
            if let areError = error as? ARError, areError.code == .cameraUnauthorized {
                self.needsCameraPermission = true
                self.failureMessage = "Camera access is off. Allow it in Settings to stream."
            } else {
                self.failureMessage = error.localizedDescription
            }
        }
    }
}
