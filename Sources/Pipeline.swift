import Foundation
import CoreImage
import CoreGraphics
import AppKit
import UniformTypeIdentifiers

/// Shared rendering helpers. All pixel buffers are 8-bit sRGB premultiplied RGBA.
enum Renderer {
    static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    static let context = CIContext(options: [.cacheIntermediates: false, .highQualityDownsample: true])
    static let queue = DispatchQueue(label: "photofix.render", qos: .userInitiated)
    static let previewMaxEdge: CGFloat = 2400

    static func makeContext(_ size: CGSize) -> CGContext? {
        CGContext(data: nil, width: max(1, Int(size.width)), height: max(1, Int(size.height)),
                  bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    static func blank(_ size: CGSize, fill: CGColor? = nil) -> CGImage {
        let ctx = makeContext(size)!
        if let fill {
            ctx.setFillColor(fill)
            ctx.fill(CGRect(origin: .zero, size: size))
        }
        return ctx.makeImage()!
    }

    /// Redraws any CGImage into the app's canonical pixel format.
    static func normalize(_ image: CGImage) -> CGImage {
        let size = CGSize(width: image.width, height: image.height)
        guard let ctx = makeContext(size) else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(origin: .zero, size: size))
        return ctx.makeImage() ?? image
    }

    static func thumbnail(of image: CGImage, maxEdge: CGFloat) -> CGImage? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let s = min(1, maxEdge / max(w, h))
        let size = CGSize(width: max(1, (w * s).rounded()), height: max(1, (h * s).rounded()))
        guard let ctx = makeContext(size) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(origin: .zero, size: size))
        return ctx.makeImage()
    }

    static func cgImage(_ image: CIImage, rect: CGRect) -> CGImage? {
        context.createCGImage(image, from: rect, format: .RGBA8, colorSpace: colorSpace)
    }

    /// Like `cgImage`, but encodes into a chosen output colour space (used by export).
    static func cgImage(_ image: CIImage, rect: CGRect, colorSpace cs: CGColorSpace) -> CGImage? {
        context.createCGImage(image, from: rect, format: .RGBA8, colorSpace: cs)
    }

    static let extendedColorSpace = CGColorSpace(name: CGColorSpace.extendedSRGB)!

    /// Renders to a 16-bit float bitmap that keeps values outside 0…1 (RAW highlight headroom).
    static func floatImage(_ image: CIImage, rect: CGRect) -> CIImage? {
        guard let cg = context.createCGImage(image, from: rect, format: .RGBAh, colorSpace: extendedColorSpace) else { return nil }
        return CIImage(cgImage: cg)
    }

    /// Stacks the visible layers bottom-to-top with their blend modes and opacity.
    static func composite(_ layers: [Layer], size: CGSize, scale: CGFloat,
                          moving: UUID? = nil, offset: CGSize = .zero,
                          override: (id: UUID, image: CIImage)? = nil) -> CIImage {
        let rect = CGRect(origin: .zero, size: size)
        var out = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: rect)
        for layer in layers where layer.visible {
            var img = override.flatMap { $0.id == layer.id ? $0.image : nil } ?? CIImage(cgImage: layer.image)
            if let moving, layer.id == moving, offset != .zero {
                img = img.transformed(by: CGAffineTransform(translationX: offset.width, y: -offset.height)).cropped(to: rect)
            }
            if layer.opacity < 0.999 {
                img = img.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(layer.opacity))])
            }
            if let name = layer.blend.filterName {
                out = img.applyingFilter(name, parameters: [kCIInputBackgroundImageKey: out])
            } else {
                out = img.composited(over: out)
            }
        }
        out = out.cropped(to: rect)
        if scale < 0.999 {
            out = out.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1.0])
        }
        return out
    }

    static func histogram(of image: CGImage) -> Histogram? {
        guard let small = thumbnail(of: image, maxEdge: 320), let data = small.dataProvider?.data,
              let ptr = CFDataGetBytePtr(data) else { return nil }
        let bpr = small.bytesPerRow
        var r = [Float](repeating: 0, count: 256), g = r, b = r, l = r
        var count: Float = 0
        for y in 0..<small.height {
            let row = ptr + y * bpr
            for x in 0..<small.width {
                let p = row + x * 4
                if p[3] == 0 { continue }
                r[Int(p[0])] += 1; g[Int(p[1])] += 1; b[Int(p[2])] += 1
                let lum = (Int(p[0]) * 54 + Int(p[1]) * 183 + Int(p[2]) * 19) >> 8
                l[min(255, lum)] += 1
                count += 1
            }
        }
        guard count > 0 else { return nil }
        var mean = 0.0, acc: Float = 0, low = 0.0, high = 1.0
        var foundLow = false
        for i in 0..<256 {
            mean += Double(l[i]) * Double(i) / 255
            acc += l[i]
            if !foundLow && acc >= count * 0.005 { low = Double(i) / 255; foundLow = true }
            if acc <= count * 0.995 { high = Double(i) / 255 }
        }
        mean /= Double(count)
        var peak: Float = 1
        for i in 1..<255 { peak = max(peak, r[i], g[i], b[i], l[i]) }
        func norm(_ a: [Float]) -> [Float] { a.map { min(1, $0 / peak) } }
        return Histogram(r: norm(r), g: norm(g), b: norm(b), l: norm(l), mean: mean, low: low, high: high)
    }

    static func write(_ image: CGImage, to url: URL, format: ExportFormat, quality: Double,
                      metadata: [CFString: Any]? = nil) -> Bool {
        var img = image
        // JPEG has no alpha: flatten onto white, keeping the image's own colour space so an
        // exported Display P3 file is not silently converted back to sRGB.
        if format == .jpeg, image.alphaInfo != .none,
           let space = image.colorSpace,
           let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                               bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            img = ctx.makeImage() ?? image
        }
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, format.utType.identifier as CFString, 1, nil) else { return false }
        var props: [CFString: Any] = metadata ?? [:]
        if format.lossy { props[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(dest, img, props as CFDictionary)
        return CGImageDestinationFinalize(dest)
    }

    /// EXIF/TIFF/GPS/IPTC metadata copied from an original file, ready to embed in an export.
    /// Orientation is reset because the exported pixels are already upright.
    static func sourceMetadata(from url: URL) -> [CFString: Any]? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let all = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return nil }
        var out: [CFString: Any] = [:]
        for key in [kCGImagePropertyExifDictionary, kCGImagePropertyTIFFDictionary,
                    kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary] {
            if let sub = all[key] { out[key] = sub }
        }
        out[kCGImagePropertyOrientation] = 1
        return out.isEmpty ? nil : out
    }
}

/// Thread-safe "latest request wins" counter.
final class RenderGeneration {
    private var value = 0
    private let lock = NSLock()
    func next() -> Int { lock.lock(); defer { lock.unlock() }; value += 1; return value }
    func isCurrent(_ v: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return v == value }
}

// MARK: - Develop pipeline

enum Develop {
    /// Applies all non-destructive adjustments. `scale` is preview px / full-res px so
    /// spatial effects (clarity, grain) look the same at every zoom level.
    static func apply(_ input: CIImage, _ s: DevelopSettings, scale: CGFloat) -> CIImage {
        if s.isDefault { return input }
        let extent = input.extent
        var img = input

        // Lens corrections run first, on the image as the lens produced it.
        img = LensCorrection.apply(img, s, scale: scale)

        if s.straighten != 0 {
            img = img.applyingFilter("CIStraightenFilter", parameters: [kCIInputAngleKey: -s.straighten * .pi / 180]).cropped(to: extent)
        }

        if s.temperature != 0 || s.tint != 0 {
            img = img.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500 + s.temperature * 35, y: s.tint * 1.2),
                "inputTargetNeutral": CIVector(x: 6500, y: 0),
            ])
        }

        if s.exposure != 0 {
            img = img.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: s.exposure])
        }

        if s.dehaze != 0 {
            let k = s.dehaze / 100 * 0.35
            let air = 0.85
            let (m, bias): (Double, Double) = k > 0 ? (1 / (1 - k), -k * air / (1 - k)) : (1 + k, -k * air)
            img = img.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: m, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: m, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: m, w: 0),
                "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0),
            ])
        }

        // Local-ish recovery: pulling highlights down / lifting shadows up.
        let hAmount = 1 + min(0, s.highlights) / 100
        let sAmount = max(0, s.shadows) / 100
        if hAmount < 1 || sAmount > 0 {
            img = img.applyingFilter("CIHighlightShadowAdjust", parameters: [
                "inputHighlightAmount": hAmount,
                "inputShadowAmount": sAmount,
            ])
        }

        // Global tone curve: blacks/whites, positive highlights, negative shadows, parametric zones.
        let hi = max(0, s.highlights) / 100
        let sh = min(0, s.shadows) / 100
        let y0 = s.blacks / 100 * 0.12
        let y1 = 0.25 + s.curveDarks / 100 * 0.15 + sh * 0.12 + s.blacks / 100 * 0.04
        let y2 = 0.5 + s.curveMids / 100 * 0.15
        let y3 = 0.75 + s.curveLights / 100 * 0.15 + hi * 0.1 + s.whites / 100 * 0.04
        let y4 = 1 + s.whites / 100 * 0.12
        if y0 != 0 || y1 != 0.25 || y2 != 0.5 || y3 != 0.75 || y4 != 1 {
            img = img.applyingFilter("CIToneCurve", parameters: [
                "inputPoint0": CIVector(x: 0, y: y0),
                "inputPoint1": CIVector(x: 0.25, y: y1),
                "inputPoint2": CIVector(x: 0.5, y: y2),
                "inputPoint3": CIVector(x: 0.75, y: y3),
                "inputPoint4": CIVector(x: 1, y: min(1, y4)),
            ])
        }

        if !s.curvesNeutral {
            img = Curves.apply(img, s)
        }

        if s.contrast != 0 || (s.saturation != 0 && !s.mono) {
            img = img.applyingFilter("CIColorControls", parameters: [
                kCIInputContrastKey: 1 + s.contrast / 100 * 0.6,
                kCIInputSaturationKey: s.mono ? 1 : 1 + s.saturation / 100,
                kCIInputBrightnessKey: 0,
            ])
        }

        if s.vibrance != 0 && !s.mono {
            img = img.applyingFilter("CIVibrance", parameters: ["inputAmount": s.vibrance / 100])
        }

        if !s.hslNeutral {
            img = img.applyingFilter("CIColorCubeWithColorSpace", parameters: [
                "inputCubeDimension": HSLCube.size,
                "inputCubeData": HSLCube.data(for: s),
                "inputColorSpace": Renderer.colorSpace,
            ])
        }

        if !s.gradeNeutral {
            img = ColorGrade.apply(img, s, scale: scale)
        }

        if !s.skinNeutral {
            img = SkinTone.apply(img, s, scale: scale)
        }

        if !s.lut.isEmpty {
            img = LUTLibrary.apply(img, id: s.lut, amount: s.lutAmount / 100)
        }

        if s.mono {
            let w = CIVector(x: 0.30, y: 0.59, z: 0.11, w: 0)
            img = img.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": w, "inputGVector": w, "inputBVector": w,
            ])
        }

        if s.clarity > 0 {
            img = img.clampedToExtent().applyingFilter("CIUnsharpMask", parameters: [
                kCIInputRadiusKey: max(2, 40 * scale),
                kCIInputIntensityKey: s.clarity / 100 * 0.7,
            ]).cropped(to: extent)
        } else if s.clarity < 0 {
            let soft = img.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(1, 12 * scale)]).cropped(to: extent)
            img = img.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: soft, kCIInputTimeKey: -s.clarity / 100 * 0.6])
        }

        if s.noise > 0 {
            img = img.applyingFilter("CINoiseReduction", parameters: [
                "inputNoiseLevel": s.noise / 100 * 0.06,
                "inputSharpness": 0.4,
            ])
        }

        if s.sharpen > 0 {
            img = img.applyingFilter("CISharpenLuminance", parameters: [kCIInputSharpnessKey: s.sharpen / 100 * 1.5])
        }

        if s.fade > 0 {
            let f = s.fade / 100 * 0.2
            let m = 1 - f
            img = img.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: m, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: m, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: m, w: 0),
                "inputBiasVector": CIVector(x: f, y: f, z: f, w: 0),
            ])
        }

        if s.vignette != 0 {
            img = vignette(img, amount: s.vignette / 100, extent: extent)
        }

        if s.grain > 0 {
            img = grain(img, amount: s.grain / 100 * 0.5, scale: scale)
        }

        // Local adjustments: each mask tweaks only its selected region, stacked bottom-to-top.
        if !s.masksNeutral {
            for m in s.masks where m.isActive {
                let adjusted = Masking.applyLocal(img, m.adjust, scale: scale)
                let mask = Masking.maskImage(m, extent: extent)
                img = adjusted.applyingFilter("CIBlendWithMask", parameters: [
                    kCIInputBackgroundImageKey: img,
                    kCIInputMaskImageKey: mask,
                ]).cropped(to: extent)
            }
        }

        return img.cropped(to: extent)
    }

    static func vignette(_ img: CIImage, amount v: Double, extent: CGRect) -> CIImage {
        let halfDiag = hypot(extent.width, extent.height) / 2
        let center = CIVector(x: extent.midX, y: extent.midY)
        if v < 0 {
            let edge = 1 + v * 0.9
            let grad = CIFilter(name: "CIRadialGradient", parameters: [
                kCIInputCenterKey: center, "inputRadius0": halfDiag * 0.45, "inputRadius1": halfDiag,
                "inputColor0": CIColor(red: 1, green: 1, blue: 1), "inputColor1": CIColor(red: edge, green: edge, blue: edge),
            ])!.outputImage!.cropped(to: extent)
            return grad.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: img])
        } else {
            let edge = v * 0.8
            let grad = CIFilter(name: "CIRadialGradient", parameters: [
                kCIInputCenterKey: center, "inputRadius0": halfDiag * 0.45, "inputRadius1": halfDiag,
                "inputColor0": CIColor(red: 0, green: 0, blue: 0), "inputColor1": CIColor(red: edge, green: edge, blue: edge),
            ])!.outputImage!.cropped(to: extent)
            return grad.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: img])
        }
    }

    static func grain(_ img: CIImage, amount: Double, scale: CGFloat) -> CIImage {
        let extent = img.extent
        let size = max(1, 1.6 * scale)
        let noise = CIFilter(name: "CIRandomGenerator")!.outputImage!
            .transformed(by: CGAffineTransform(scaleX: size, y: size))
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0, y: 1, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 1, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 1, z: 0, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            ])
            .cropped(to: extent)
        let textured = noise.applyingFilter("CISoftLightBlendMode", parameters: [kCIInputBackgroundImageKey: img])
        return img.applyingFilter("CIDissolveTransition", parameters: [
            kCIInputTargetImageKey: textured, kCIInputTimeKey: min(1, amount),
        ])
    }
}

// MARK: - HSL colour cube

/// Builds a 3D LUT that shifts hue / saturation / luminance per colour band.
/// Each pixel's hue is weighted across the 8 bands with smooth falloff so
/// adjustments blend without hard edges.
enum HSLCube {
    static let size = 32
    private static var cache: (key: [Double], data: Data)?
    private static let lock = NSLock()
    private static let centers: [Double] = [0, 30, 60, 120, 180, 240, 270, 300]

    static func data(for s: DevelopSettings) -> Data {
        let key = s.hslHue + s.hslSat + s.hslLum
        lock.lock()
        if let c = cache, c.key == key { lock.unlock(); return c.data }
        lock.unlock()

        let n = size
        var buf = [Float](repeating: 0, count: n * n * n * 4)
        var w = [Double](repeating: 0, count: 8)
        for bi in 0..<n {
            for gi in 0..<n {
                for ri in 0..<n {
                    let r = Double(ri) / Double(n - 1), g = Double(gi) / Double(n - 1), b = Double(bi) / Double(n - 1)
                    var (h, sat, l) = rgbToHsl(r, g, b)
                    if sat > 0.0001 {
                        let deg = h * 360
                        var total = 0.0
                        for i in 0..<8 {
                            var d = abs(deg - centers[i])
                            if d > 180 { d = 360 - d }
                            let t = max(0, 1 - d / 45)
                            w[i] = t * t * (3 - 2 * t)
                            total += w[i]
                        }
                        if total > 0 {
                            var dh = 0.0, ds = 0.0, dl = 0.0
                            for i in 0..<8 {
                                let k = w[i] / total
                                dh += k * s.hslHue[i]; ds += k * s.hslSat[i]; dl += k * s.hslLum[i]
                            }
                            let origSat = sat
                            var nh = deg + dh / 100 * 30
                            nh = nh.truncatingRemainder(dividingBy: 360)
                            if nh < 0 { nh += 360 }
                            h = nh / 360
                            sat = min(1, max(0, sat * (1 + ds / 100)))
                            l = min(1, max(0, l + dl / 100 * 0.3 * origSat))
                        }
                    }
                    let (ro, go, bo) = hslToRgb(h, sat, l)
                    let idx = ((bi * n + gi) * n + ri) * 4
                    buf[idx] = Float(ro); buf[idx + 1] = Float(go); buf[idx + 2] = Float(bo); buf[idx + 3] = 1
                }
            }
        }
        let data = buf.withUnsafeBufferPointer { Data(buffer: $0) }
        lock.lock(); cache = (key, data); lock.unlock()
        return data
    }

    static func rgbToHsl(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let mx = max(r, g, b), mn = min(r, g, b)
        let l = (mx + mn) / 2
        let d = mx - mn
        if d < 1e-9 { return (0, 0, l) }
        let s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn)
        var h: Double
        if mx == r { h = (g - b) / d + (g < b ? 6 : 0) }
        else if mx == g { h = (b - r) / d + 2 }
        else { h = (r - g) / d + 4 }
        h /= 6
        return (h, s, l)
    }

    static func hslToRgb(_ h: Double, _ s: Double, _ l: Double) -> (Double, Double, Double) {
        if s < 1e-9 { return (l, l, l) }
        let q = l < 0.5 ? l * (1 + s) : l + s - l * s
        let p = 2 * l - q
        func hue(_ tIn: Double) -> Double {
            var t = tIn
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1.0 / 6 { return p + (q - p) * 6 * t }
            if t < 0.5 { return q }
            if t < 2.0 / 3 { return p + (q - p) * (2.0 / 3 - t) * 6 }
            return p
        }
        return (hue(h + 1.0 / 3), hue(h), hue(h - 1.0 / 3))
    }
}
