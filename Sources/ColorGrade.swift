import Foundation
import CoreImage

// MARK: - Colour grading (3-way)
//
// Independently tints the shadows, midtones and highlights — the cinematic "colour wheels" look.
// Each zone has a hue, a strength and a brightness offset. The effect is baked into a 3D LUT (the
// zone a pixel belongs to is decided by its luminance), so it runs as a single fast cube lookup.

enum ColorGrade {
    static func apply(_ img: CIImage, _ s: DevelopSettings, scale: CGFloat) -> CIImage {
        if s.gradeNeutral { return img }
        return img.applyingFilter("CIColorCubeWithColorSpace", parameters: [
            "inputCubeDimension": GradeCube.size,
            "inputCubeData": GradeCube.data(for: s),
            "inputColorSpace": Renderer.colorSpace,
        ]).cropped(to: img.extent)
    }
}

enum GradeCube {
    static let size = 20
    private static let lock = NSLock()
    private static var cache: (key: [Double], data: Data)?

    static func data(for s: DevelopSettings) -> Data {
        let key = [s.gradeShadowH, s.gradeShadowS, s.gradeShadowL,
                   s.gradeMidH, s.gradeMidS, s.gradeMidL,
                   s.gradeHighH, s.gradeHighS, s.gradeHighL, s.gradeBlend]
        lock.lock()
        if let c = cache, c.key == key { lock.unlock(); return c.data }
        lock.unlock()

        // Each zone's chroma push: a pure-hue colour minus its own grey, so it shifts colour
        // without changing overall brightness. Scaled by the zone's strength.
        func chroma(_ h: Double, _ sat: Double) -> (Double, Double, Double) {
            let (r, g, b) = HSLCube.hslToRgb(h / 360, 1, 0.5)
            let m = (r + g + b) / 3
            let k = sat / 100 * 0.5
            return ((r - m) * k, (g - m) * k, (b - m) * k)
        }
        let cs = chroma(s.gradeShadowH, s.gradeShadowS)
        let cm = chroma(s.gradeMidH, s.gradeMidS)
        let ch = chroma(s.gradeHighH, s.gradeHighS)
        let ls = s.gradeShadowL / 100 * 0.25, lm = s.gradeMidL / 100 * 0.25, lh = s.gradeHighL / 100 * 0.25
        let spread = 0.5 + s.gradeBlend / 100 * 0.5   // how far the mid zone reaches

        let n = size
        var buf = [Float](repeating: 0, count: n * n * n * 4)
        for bi in 0..<n {
            for gi in 0..<n {
                for ri in 0..<n {
                    let r = Double(ri) / Double(n - 1), g = Double(gi) / Double(n - 1), b = Double(bi) / Double(n - 1)
                    let l = 0.2126 * r + 0.7152 * g + 0.0722 * b
                    // Zone weights from luminance.
                    var shW = smooth(clamp01((0.5 - l) / (0.5 * spread)))
                    var hiW = smooth(clamp01((l - 0.5) / (0.5 * spread)))
                    var midW = max(0, 1 - shW - hiW)
                    let tot = shW + hiW + midW
                    if tot > 0 { shW /= tot; hiW /= tot; midW /= tot }

                    let lumOff = ls * shW + lm * midW + lh * hiW
                    let dr = cs.0 * shW + cm.0 * midW + ch.0 * hiW + lumOff
                    let dg = cs.1 * shW + cm.1 * midW + ch.1 * hiW + lumOff
                    let db = cs.2 * shW + cm.2 * midW + ch.2 * hiW + lumOff

                    let idx = ((bi * n + gi) * n + ri) * 4
                    buf[idx] = Float(clamp01(r + dr))
                    buf[idx + 1] = Float(clamp01(g + dg))
                    buf[idx + 2] = Float(clamp01(b + db))
                    buf[idx + 3] = 1
                }
            }
        }
        let data = buf.withUnsafeBufferPointer { Data(buffer: $0) }
        lock.lock(); cache = (key, data); lock.unlock()
        return data
    }

    private static func clamp01(_ x: Double) -> Double { min(1, max(0, x)) }
    private static func smooth(_ x: Double) -> Double { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }
}
