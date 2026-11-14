import Foundation
import CoreImage

// MARK: - Tone curves (master + per-channel RGB)
//
// A freeform curve remaps tones. The master curve is applied to all three channels equally
// (contrast / brightness shaping); the R, G and B curves then remap each channel on top, for
// colour shifts in specific tonal ranges. Curves are stored as control points and baked into a 3D
// LUT. An empty or straight (0,0)…(1,1) curve is the identity and costs nothing.

struct CurvePt: Codable, Equatable {
    var x: Double
    var y: Double
}

extension Array where Element == CurvePt {
    /// A curve with fewer than two points, or an exact diagonal, does nothing.
    var isIdentityCurve: Bool {
        guard count >= 2 else { return true }
        return allSatisfy { abs($0.x - $0.y) < 1e-6 } && first?.x == 0 && last?.x == 1
    }
}

enum Curves {
    /// Evaluates a curve at x using a cubic Hermite spline with finite-difference tangents.
    /// Collinear control points give an exact straight line (so a 2-point curve is truly linear).
    static func eval(_ pts: [CurvePt], _ x: Double) -> Double {
        guard pts.count >= 2 else { return x }
        let p = pts.sorted { $0.x < $1.x }
        if x <= p[0].x { return p[0].y }
        if x >= p[p.count - 1].x { return p[p.count - 1].y }
        var i = 0
        while i < p.count - 1 && !(x >= p[i].x && x <= p[i + 1].x) { i += 1 }

        // Tangent (dy/dx) at a control point: central difference inside, one-sided at the ends.
        func tangent(_ k: Int) -> Double {
            let lo = max(0, k - 1), hi = min(p.count - 1, k + 1)
            let dx = p[hi].x - p[lo].x
            return dx > 1e-9 ? (p[hi].y - p[lo].y) / dx : 0
        }
        let p1 = p[i], p2 = p[i + 1]
        let h = p2.x - p1.x
        guard h > 1e-9 else { return min(1, max(0, p1.y)) }
        let m1 = tangent(i), m2 = tangent(i + 1)
        let t = (x - p1.x) / h
        let t2 = t * t, t3 = t2 * t
        let y = (2 * t3 - 3 * t2 + 1) * p1.y
              + (t3 - 2 * t2 + t) * h * m1
              + (-2 * t3 + 3 * t2) * p2.y
              + (t3 - t2) * h * m2
        return min(1, max(0, y))
    }

    static func apply(_ img: CIImage, _ s: DevelopSettings) -> CIImage {
        if s.curvesNeutral { return img }
        return img.applyingFilter("CIColorCubeWithColorSpace", parameters: [
            "inputCubeDimension": CurveCube.size,
            "inputCubeData": CurveCube.data(for: s),
            "inputColorSpace": Renderer.colorSpace,
        ]).cropped(to: img.extent)
    }
}

enum CurveCube {
    static let size = 32
    private static let lock = NSLock()
    private static var cache: (key: [CurvePt], counts: [Int], data: Data)?

    static func data(for s: DevelopSettings) -> Data {
        // Cache key: all four curves flattened, plus their lengths to disambiguate boundaries.
        let key = s.curveMaster + s.curveR + s.curveG + s.curveB
        let counts = [s.curveMaster.count, s.curveR.count, s.curveG.count, s.curveB.count]
        lock.lock()
        if let c = cache, c.counts == counts, c.key == key { lock.unlock(); return c.data }
        lock.unlock()

        let n = size
        // Precompute per-channel 1-D lookup (master composed with each channel curve).
        var lutR = [Double](repeating: 0, count: n)
        var lutG = lutR, lutB = lutR
        for i in 0..<n {
            let v = Double(i) / Double(n - 1)
            let m = Curves.eval(s.curveMaster, v)
            lutR[i] = Curves.eval(s.curveR, m)
            lutG[i] = Curves.eval(s.curveG, m)
            lutB[i] = Curves.eval(s.curveB, m)
        }
        var buf = [Float](repeating: 0, count: n * n * n * 4)
        for bi in 0..<n {
            for gi in 0..<n {
                for ri in 0..<n {
                    let idx = ((bi * n + gi) * n + ri) * 4
                    buf[idx] = Float(lutR[ri])
                    buf[idx + 1] = Float(lutG[gi])
                    buf[idx + 2] = Float(lutB[bi])
                    buf[idx + 3] = 1
                }
            }
        }
        let data = buf.withUnsafeBufferPointer { Data(buffer: $0) }
        lock.lock(); cache = (key, counts, data); lock.unlock()
        return data
    }
}
