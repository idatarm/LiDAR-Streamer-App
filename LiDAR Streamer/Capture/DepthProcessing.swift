//
//  DepthProcessing.swift
//  LiDAR Streamer
//
//  Turns ARKit depth buffers into flat binary data and a colourised preview.
//

import CoreImage
import CoreVideo
import Foundation
import UIKit

struct DepthImage {
    let width: Int
    let height: Int
    /// Row-major Float32 depths in metres.
    let data: Data
}

struct ConfidenceImage {
    let width: Int
    let height: Int
    /// Row-major UInt8 confidence values.
    let data: Data
}

struct JPEGImage {
    let data: Data
    let width: Int
    let height: Int
}

enum DepthReader {

    // MARK: - Depth

    /// Copies a depth pixel buffer into tightly packed Float32 data.
    static func depthImage(from pixelBuffer: CVPixelBuffer) -> DepthImage? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0, let base = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return nil
        }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        var values = [Float](repeating: 0, count: width * height)

        switch CVPixelBufferGetPixelFormatType(pixelBuffer) {
        case kCVPixelFormatType_DepthFloat32:
            let stride = bytesPerRow / MemoryLayout<Float>.size
            let rowBytes = width * MemoryLayout<Float>.size
            let source = base.assumingMemoryBound(to: Float.self)
            values.withUnsafeMutableBytes { destination in
                guard let destination = destination.baseAddress else { return }
                for row in 0..<height {
                    memcpy(destination + row * rowBytes, source + row * stride, rowBytes)
                }
            }

        case kCVPixelFormatType_DepthFloat16:
            let stride = bytesPerRow / MemoryLayout<UInt16>.size
            let source = base.assumingMemoryBound(to: UInt16.self)
            for row in 0..<height {
                for column in 0..<width {
                    let bits = source[row * stride + column]
                    values[row * width + column] = Float(Float16(bitPattern: bits))
                }
            }

        default:
            return nil
        }

        let data = values.withUnsafeBufferPointer { Data(buffer: $0) }
        return DepthImage(width: width, height: height, data: data)
    }

    // MARK: - Confidence

    static func confidenceImage(from pixelBuffer: CVPixelBuffer) -> ConfidenceImage? {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_OneComponent8 else {
            return nil
        }

        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0, let base = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return nil
        }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let source = base.assumingMemoryBound(to: UInt8.self)

        var data = Data(count: width * height)
        data.withUnsafeMutableBytes { destination in
            guard let destination = destination.baseAddress else { return }
            for row in 0..<height {
                memcpy(destination + row * width, source + row * bytesPerRow, width)
            }
        }
        return ConfidenceImage(width: width, height: height, data: data)
    }

    /// Packs the depth map as half floats, half the size of Float32 depth.
    static func halfDepth(from depth: DepthImage) -> Data {
        let count = depth.width * depth.height
        var halves = [UInt16](repeating: 0, count: count)

        depth.data.withUnsafeBytes { raw in
            guard let values = raw.baseAddress?.assumingMemoryBound(to: Float.self) else { return }
            for index in 0..<count {
                halves[index] = Float16(values[index]).bitPattern
            }
        }

        return halves.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    // MARK: - Colour frames

    private static let context = CIContext(options: [.useSoftwareRenderer: false])

    /// Encodes the camera image as JPEG, leaving it in native sensor orientation
    /// so pixel positions line up with the depth map on the receiving side.
    static func jpeg(from pixelBuffer: CVPixelBuffer,
                     maxDimension: CGFloat,
                     quality: CGFloat) -> JPEGImage? {
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return nil }

        let scale = min(1, maxDimension / max(extent.width, extent.height))
        let scaled = scale < 1 ? image.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) : image

        guard let cgImage = context.createCGImage(scaled,
                                                  from: scaled.extent.integral,
                                                  format: .RGBA8,
                                                  colorSpace: CGColorSpace(name: CGColorSpace.sRGB)),
              let data = UIImage(cgImage: cgImage).jpegData(compressionQuality: quality) else {
            return nil
        }
        return JPEGImage(data: data, width: cgImage.width, height: cgImage.height)
    }
}

enum DepthColorizer {

    /// Renders a depth map as a turbo-coloured image for the live preview.
    static func image(from depth: DepthImage, range: ClosedRange<Float> = 0.2...4.0) -> UIImage? {
        let pixelCount = depth.width * depth.height
        var pixels = [UInt8](repeating: 0, count: pixelCount * 4)

        depth.data.withUnsafeBytes { raw in
            guard let values = raw.baseAddress?.assumingMemoryBound(to: Float.self) else { return }
            for index in 0..<pixelCount {
                let distance = values[index]
                var red: UInt8 = 0
                var green: UInt8 = 0
                var blue: UInt8 = 0
                if distance.isFinite, distance > 0 {
                    let span = range.upperBound - range.lowerBound
                    let position = min(max((distance - range.lowerBound) / span, 0), 1)
                    (red, green, blue) = turbo(position)
                }
                pixels[index * 4] = red
                pixels[index * 4 + 1] = green
                pixels[index * 4 + 2] = blue
                pixels[index * 4 + 3] = 255
            }
        }

        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let cgImage = CGImage(width: depth.width,
                                    height: depth.height,
                                    bitsPerComponent: 8,
                                    bitsPerPixel: 32,
                                    bytesPerRow: depth.width * 4,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                    provider: provider,
                                    decode: nil,
                                    shouldInterpolate: false,
                                    intent: .defaultIntent) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }

    /// Polynomial approximation of the turbo colour map.
    private static func turbo(_ t: Float) -> (UInt8, UInt8, UInt8) {
        let red = 0.13572138 + t * (4.61539260 + t * (-42.66032258 + t * (132.13108234 + t * (-152.94239396 + t * 59.28637943))))
        let green = 0.09140261 + t * (2.19418839 + t * (4.84296658 + t * (-14.18503333 + t * (4.27729857 + t * 2.82956604))))
        let blue = 0.10667330 + t * (12.64194608 + t * (-60.58204836 + t * (110.36276771 + t * (-89.90310912 + t * 27.34824973))))

        func clamped(_ value: Float) -> UInt8 {
            UInt8(min(max(value, 0), 1) * 255)
        }
        return (clamped(red), clamped(green), clamped(blue))
    }
}
