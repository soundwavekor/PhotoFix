import Foundation
import CoreImage

// MARK: - Skin-tone retouch
//
// A soft mask selects skin-coloured pixels (warm hue, moderate saturation and brightness). Within
// that mask we can smooth texture, even out blotchiness, and shift the skin's warmth and brightness
// — leaving the rest of the photo untouched. The mask is colour-based, so it is approximate: strong
// adjustments may also touch other warm, skin-like areas, which is why the defaults are gentle.

enum SkinTone {
    static func apply(_ img: CIImage, _ s: DevelopSettings, scale: CGFloat) -> CIImage {
        if s.skinNeutral { return img }
        let extent = img.extent

        // Grayscale skin-likelihood mask (bright = skin).
        let mask = img.applyingFilter("CIColorCubeWithColorSpace", parameters: [
            "inputCubeDimension": SkinCube.size,
            "inputCubeData": SkinCube.data,
            "inputColorSpace": Renderer.colorSpace,
        ]).cropped(to: extent)

        var out = img

        // --- Tone: warmth, brightness and evenness, blended in on the skin mask ----------------
        if s.skinTone != 0 || s.skinBright != 0 || s.skinEven != 0 {
            var toned = img
            if s.skinTone != 0 {
                let w = s.skinTone / 100 * 0.10
                toned = toned.applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: 0, y: 1, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: 1, w: 0),
                    "inputBiasVector": CIVector(x: w, y: w * 0.15, z: -w, w: 0),
                ])
            }
            if s.skinBright != 0 {
                let b = s.skinBright / 100 * 0.14
                toned = toned.applyingFilter("CIColorMatrix", parameters: [
                    "inputBiasVector": CIVector(x: b, y: b, z: b, w: 0),
                ])
            }
            if s.skinEven != 0 {
                // Lower local saturation to calm redness/blotchiness.
                toned = toned.applyingFilter("CIColorControls", parameters: [
                    kCIInputSaturationKey: 1 - s.skinEven / 100 * 0.45,
                ])
            }
            out = toned.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: out,
                kCIInputMaskImageKey: mask,
            ]).cropped(to: extent)
        }

        // --- Smoothing: soft-focus blur blended in on the skin mask at partial strength ---------
        if s.skinSmooth > 0 {
            let radius = max(1, scale * (2 + s.skinSmooth / 100 * 9))
            let soft = out.clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
                .cropped(to: extent)
            let a = s.skinSmooth / 100 * 0.85
            let smask = mask.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: a, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: a, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: a, w: 0),
            ])
            out = soft.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: out,
                kCIInputMaskImageKey: smask,
            ]).cropped(to: extent)
        }

        return out.cropped(to: extent)
    }
}

/// 3D LUT that maps each colour to a grayscale "how skin-like is this" weight.
enum SkinCube {
    static let size = 24
    private static let lock = NSLock()
    private static var cached: Data?

    static var data: Data {
        lock.lock(); defer { lock.unlock() }
        if let cached { return cached }
        let n = size
        var buf = [Float](repeating: 0, count: n * n * n * 4)
        for bi in 0..<n {
            for gi in 0..<n {
                for ri in 0..<n {
                    let r = Double(ri) / Double(n - 1), g = Double(gi) / Double(n - 1), b = Double(bi) / Double(n - 1)
                    let (h, sat, l) = HSLCube.rgbToHsl(r, g, b)
                    let w = Float(weight(hueDeg: h * 360, sat: sat, lum: l))
                    let idx = ((bi * n + gi) * n + ri) * 4
                    buf[idx] = w; buf[idx + 1] = w; buf[idx + 2] = w; buf[idx + 3] = 1
                }
            }
        }
        let data = buf.withUnsafeBufferPointer { Data(buffer: $0) }
        cached = data
        return data
    }

    /// Skin lives in a warm hue band with moderate saturation and brightness.
    private static func weight(hueDeg: Double, sat: Double, lum: Double) -> Double {
        // Hue ~ 5°…50° (reddish-orange), strongest near 25°.
        var dh = abs(hueDeg - 25)
        if dh > 180 { dh = 360 - dh }
        let hueW = smooth(1 - dh / 32)
        // Saturation: skin is neither grey nor neon.
        let satW = band(sat, lo: 0.12, loFull: 0.22, hiFull: 0.55, hi: 0.78)
        // Luminance: not crushed shadows, not blown highlights.
        let lumW = band(lum, lo: 0.2, loFull: 0.32, hiFull: 0.82, hi: 0.95)
        return hueW * satW * lumW
    }

    /// Trapezoidal window: 0 below `lo`, 1 across [loFull, hiFull], 0 above `hi`, smooth edges.
    private static func band(_ x: Double, lo: Double, loFull: Double, hiFull: Double, hi: Double) -> Double {
        if x <= lo || x >= hi { return 0 }
        if x < loFull { return smooth((x - lo) / (loFull - lo)) }
        if x > hiFull { return smooth((hi - x) / (hi - hiFull)) }
        return 1
    }

    private static func smooth(_ x: Double) -> Double { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }
}
