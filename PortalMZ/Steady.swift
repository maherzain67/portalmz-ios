import CoreGraphics
import simd

/// Takes hand shake out of the picture. ARKit knows how the phone is turned, so
/// each picture is turned to where a calm hand would have pointed it. Only the
/// turning is changed: where the phone is, and so the view into the wall, stays true.
/// Used from the tracker's work queue only.
struct Steady {
    /// Where the four corners of the camera picture go. Origin at the bottom left, in pixels.
    struct Corners { var topLeft, topRight, bottomRight, bottomLeft: CGPoint }

    static let zoom: Float = 1.12 // the edges this hides are the room for correcting
    private var calm: simd_quatf?
    private var last = 0.0

    mutating func reset() { calm = nil }

    /// camera: the phone's pose. lens: ARKit's intrinsics, for a picture of `size` pixels.
    mutating func corners(camera: simd_float4x4, lens: simd_float3x3, size: CGSize, time: Double) -> Corners {
        let real = simd_quatf(simd_float3x3(xyz(camera.columns.0), xyz(camera.columns.1), xyz(camera.columns.2))).normalized
        let dt = Float(min(0.1, max(0, time - last)))
        last = time
        var aim = calm ?? real
        let off = angle(aim, real)
        if off > 0.25 { aim = real } // a jump, not a shake
        // Small shakes are held back firmly; a real turn is followed quickly
        let slow = max(0, 1 - off / 0.06)
        aim = simd_slerp(aim, real, 1 - exp(-dt / (0.05 + 0.55 * slow * slow)))

        // Never show past the edge of the camera's picture
        if !fits(aim, real, lens, size) {
            var good: Float = 1, bad: Float = 0 // how far to go back towards the real direction
            for _ in 0..<8 {
                let half = (good + bad) / 2
                if fits(simd_slerp(aim, real, half), real, lens, size) { good = half } else { bad = half }
            }
            aim = simd_slerp(aim, real, good)
        }
        calm = aim.normalized

        let w = Float(size.width), h = Float(size.height), turn = simd_float3x3(aim.inverse * real)
        let to = { (x: Float, y: Float) -> CGPoint in
            let p = Self.move(x, y, turn, lens, h, from: 1, to: Self.zoom)
            return CGPoint(x: CGFloat(p.x), y: CGFloat(p.y))
        }
        return Corners(topLeft: to(0, h), topRight: to(w, h), bottomRight: to(w, 0), bottomLeft: to(0, 0))
    }

    /// Whether all four corners of the finished picture come from inside the camera's picture
    private func fits(_ aim: simd_quatf, _ real: simd_quatf, _ lens: simd_float3x3, _ size: CGSize) -> Bool {
        let w = Float(size.width), h = Float(size.height), back = simd_float3x3(real.inverse * aim)
        for (x, y) in [(Float(0), Float(0)), (w, 0), (w, h), (0, h)] {
            let p = Self.move(x, y, back, lens, h, from: Self.zoom, to: 1)
            if p.x < 0 || p.y < 0 || p.x > w || p.y > h { return false }
        }
        return true
    }

    /// A point of one picture as seen after turning the camera. The camera looks along -z, y is up.
    private static func move(_ x: Float, _ y: Float, _ turn: simd_float3x3, _ lens: simd_float3x3, _ h: Float, from: Float, to: Float) -> SIMD2<Float> {
        let fx = lens.columns.0.x, fy = lens.columns.1.y, cx = lens.columns.2.x, cy = h - lens.columns.2.y
        let d = turn * SIMD3<Float>((x - cx) / (fx * from), (y - cy) / (fy * from), -1)
        return SIMD2<Float>(cx - d.x / d.z * fx * to, cy - d.y / d.z * fy * to)
    }

    private func angle(_ a: simd_quatf, _ b: simd_quatf) -> Float {
        2 * acos(min(1, abs(simd_dot(a.vector, b.vector))))
    }

    private func xyz(_ v: SIMD4<Float>) -> SIMD3<Float> { SIMD3<Float>(v.x, v.y, v.z) }
}
