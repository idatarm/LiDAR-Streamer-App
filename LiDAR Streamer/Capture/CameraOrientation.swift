//
//  CameraOrientation.swift
//  LiDAR Streamer
//
//  Camera rotation in the forms the computer can read directly.
//

import Foundation
import simd

enum CameraOrientation {

    /// Rotation as a quaternion (x, y, z, w) in world space.
    static func quaternion(of transform: simd_float4x4) -> [Double] {
        let m00 = Double(transform.columns.0.x), m01 = Double(transform.columns.1.x), m02 = Double(transform.columns.2.x)
        let m10 = Double(transform.columns.0.y), m11 = Double(transform.columns.1.y), m12 = Double(transform.columns.2.y)
        let m20 = Double(transform.columns.0.z), m21 = Double(transform.columns.1.z), m22 = Double(transform.columns.2.z)

        let trace = m00 + m11 + m22
        if trace > 0 {
            let scale = (trace + 1).squareRoot() * 2
            return [(m21 - m12) / scale, (m02 - m20) / scale, (m10 - m01) / scale, 0.25 * scale]
        } else if m00 > m11, m00 > m22 {
            let scale = (1 + m00 - m11 - m22).squareRoot() * 2
            return [0.25 * scale, (m01 + m10) / scale, (m02 + m20) / scale, (m21 - m12) / scale]
        } else if m11 > m22 {
            let scale = (1 + m11 - m00 - m22).squareRoot() * 2
            return [(m01 + m10) / scale, 0.25 * scale, (m12 + m21) / scale, (m02 - m20) / scale]
        } else {
            let scale = (1 + m22 - m00 - m11).squareRoot() * 2
            return [(m02 + m20) / scale, (m12 + m21) / scale, 0.25 * scale, (m10 - m01) / scale]
        }
    }

    /// Rotation as [pitch, yaw, roll] in degrees.
    /// Pitch is positive looking up, yaw turns from -Z toward +X, roll tilts the horizon.
    static func euler(of transform: simd_float4x4) -> [Double] {
        let forward = -transform.columns.2
        let up = transform.columns.1
        let pitch = asin(min(max(Double(forward.y), -1), 1)) * 180 / .pi
        let yaw = atan2(Double(forward.x), -Double(forward.z)) * 180 / .pi
        let roll = atan2(Double(up.x), Double(up.y)) * 180 / .pi
        return [pitch, yaw, roll]
    }
}
