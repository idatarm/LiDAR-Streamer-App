//
//  PointCompressor.swift
//  LiDAR Streamer
//
//  Lossy compression for the world-space points: sample every Nth pixel,
//  quantize to a fixed grid and deflate the result.
//

import Foundation

enum PointCompression {

    /// Marks a grid cell without a point; Int16.max is 164 m away at 5 mm steps.
    static let sentinel: Int16 = .max

    struct CompressedPoints {
        let data: Data
        let width: Int
        let height: Int
    }

    /// Samples `worldPoints` (dense Float32 x, y, z in a width × height grid)
    /// every `stride` pixels, stores the offset from `origin` in `scale` metres
    /// as Int16 triples, and deflates the grid.
    static func compress(worldPoints: Data,
                          width: Int,
                          height: Int,
                          stride: Int,
                          origin: [Double],
                          scale: Float) -> CompressedPoints? {
        guard width > 0, height > 0, scale > 0, origin.count == 3 else { return nil }

        let step = max(stride, 1)
        let gridWidth = (width + step - 1) / step
        let gridHeight = (height + step - 1) / step
        let originX = Float(origin[0])
        let originY = Float(origin[1])
        let originZ = Float(origin[2])

        var quantized = [Int16](repeating: sentinel, count: gridWidth * gridHeight * 3)

        worldPoints.withUnsafeBytes { raw in
            guard let values = raw.baseAddress?.assumingMemoryBound(to: Float.self) else { return }

            for row in 0..<gridHeight {
                let sourceRow = row * step
                for column in 0..<gridWidth {
                    let sourceIndex = (sourceRow * width + column * step) * 3
                    let x = values[sourceIndex]
                    let y = values[sourceIndex + 1]
                    let z = values[sourceIndex + 2]
                    guard x.isFinite, y.isFinite, z.isFinite else { continue }

                    let target = (row * gridWidth + column) * 3
                    quantized[target] = quantize(x - originX, scale: scale)
                    quantized[target + 1] = quantize(y - originY, scale: scale)
                    quantized[target + 2] = quantize(z - originZ, scale: scale)
                }
            }
        }

        let rawData = quantized.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let compressed = (rawData as NSData).compressed(using: .zlib) else { return nil }

        return CompressedPoints(data: compressed as Data,
                                width: gridWidth,
                                height: gridHeight)
    }

    private static func quantize(_ value: Float, scale: Float) -> Int16 {
        Int16(clamping: Int((value / scale).rounded()))
    }
}
