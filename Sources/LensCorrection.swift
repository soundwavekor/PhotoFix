import Foundation
import CoreImage

/// Lens corrections: lateral chromatic aberration, edge fringing and radial distortion.
enum LensCorrection {
    static func apply(_ input: CIImage, _ s: DevelopSettings, scale: CGFloat) -> CIImage {
        var img = input
        if s.caRed != 0 || s.caBlue != 0 { img = lateralCA(img, red: s.caRed, blue: s.caBlue) }
        if s.defringe > 0 { img = defringe(img, amount: s.defringe / 100, scale: scale) }
        if s.distortion != 0 { img = distort(img, amount: s.distortion) }
        return img
    }

    // MARK: Lateral chromatic aberration
    //
    // Lateral CA shows up as red/cyan or blue/yellow edges that grow toward the frame corners,
    // because the lens magnifies each wavelength slightly differently. We undo it by scaling the
    // red and blue channels about the image centre so they line up with green again.

    static func lateralCA(_ img: CIImage, red: Double, blue: Double) -> CIImage {
        let extent = img.extent
        let clamped = img.clampedToExtent()
        func channel(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, zoom: Double) -> CIImage {
            var ch = clamped.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: r, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: b, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            ])
            if zoom != 0 {
                let f = 1 + CGFloat(zoom)
                let t = CGAffineTransform(translationX: extent.midX, y: extent.midY)
                    .scaledBy(x: f, y: f)
                    .translatedBy(x: -extent.midX, y: -extent.midY)
                ch = ch.transformed(by: t)
            }
            return ch.cropped(to: extent)
        }
        // ±100 on the slider = ±0.4% channel magnification, the typical range of real lenses.
        let rCh = channel(1, 0, 0, zoom: -red / 100 * 0.004)
        let gCh = channel(0, 1, 0, zoom: 0)
        let bCh = channel(0, 0, 1, zoom: -blue / 100 * 0.004)
        // Each part keeps full alpha with only one colour channel set, so a per-component
        // maximum recombines them exactly.
        return rCh
            .applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: gCh])
            .applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: bCh])
            .cropped(to: extent)
    }

    // MARK: Fringe removal
    //
    // Axial CA leaves purple (and sometimes green) halos on high-contrast edges. We desaturate
    // just those hues, and only where an edge mask says there is a strong luminance transition,
    // so purple flowers or green leaves elsewhere in the frame stay untouched.

    static func defringe(_ img: CIImage, amount: Double, scale: CGFloat) -> CIImage {
        let extent = img.extent
        let cleaned = img.applyingFilter("CIColorCubeWithColorSpace", parameters: [
            "inputCubeDimension": FringeCube.size,
            "inputCubeData": FringeCube.data(strength: amount),
            "inputColorSpace": Renderer.colorSpace,
        ])
        let mask = img.clampedToExtent()
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
            .applyingFilter("CIEdges", parameters: [kCIInputIntensityKey: 6.0])
            .applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: max(1, 3 * scale)])
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(1, 2 * scale)])
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 3, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 3, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 3, w: 0),
            ])
            .applyingFilter("CIColorClamp")
            .cropped(to: extent)
        return cleaned.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: img,
            kCIInputMaskImageKey: mask,
        ]).cropped(to: extent)
    }

    // MARK: Distortion
    //
    // Simple radial model: each output pixel samples the source at r · (1 + k·r²), with r
    // normalised to the half-diagonal. When the correction would pull in content from outside
    // the frame, the result is scaled up just enough that no empty corners appear.

    private static let warpKernel: CIWarpKernel? = CIWarpKernel(source: """
        kernel vec2 photofixLensWarp(vec2 center, float halfDiag, float k, float fit) {
            vec2 d = destCoord() - center;
            vec2 n = d / halfDiag;
            return center + d * (1.0 + k * dot(n, n)) * fit;
        }
        """)

    static func distort(_ img: CIImage, amount: Double) -> CIImage {
        guard let kernel = warpKernel else { return img }
        let extent = img.extent
        let k = -amount / 100 * 0.25
        // Largest source radius reached is at the corners (r = 1): 1 + k. Keep it inside the frame.
        let fit = k > 0 ? 1 / (1 + k) : 1
        let halfDiag = hypot(extent.width, extent.height) / 2
        let src = img.clampedToExtent()
        let out = kernel.apply(extent: extent, roiCallback: { _, _ in extent }, image: src, arguments: [
            CIVector(x: extent.midX, y: extent.midY), halfDiag, k, fit,
        ])
        return out?.cropped(to: extent) ?? img
    }
}

/// 3D LUT that desaturates purple/magenta and green fringe hues.
enum FringeCube {
    static let size = 24
    private static var cache: (strength: Double, data: Data)?
    private static let lock = NSLock()

    static func data(strength: Double) -> Data {
        lock.lock()
        if let c = cache, c.strength == strength { lock.unlock(); return c.data }
        lock.unlock()
        let n = size
        var buf = [Float](repeating: 0, count: n * n * n * 4)
        for bi in 0..<n {
            for gi in 0..<n {
                for ri in 0..<n {
                    let r = Double(ri) / Double(n - 1), g = Double(gi) / Double(n - 1), b = Double(bi) / Double(n - 1)
                    let (h0, s0, l) = HSLCube.rgbToHsl(r, g, b)
                    var sat = s0
                    let deg = h0 * 360
                    func band(_ center: Double, _ width: Double) -> Double {
                        var d = abs(deg - center)
                        if d > 180 { d = 360 - d }
                        let t = max(0, 1 - d / width)
                        return t * t * (3 - 2 * t)
                    }
                    let w = max(band(290, 50), band(125, 35) * 0.7)
                    sat *= 1 - min(1, strength) * w
                    let (ro, go, bo) = HSLCube.hslToRgb(h0, sat, l)
                    let idx = ((bi * n + gi) * n + ri) * 4
                    buf[idx] = Float(ro); buf[idx + 1] = Float(go); buf[idx + 2] = Float(bo); buf[idx + 3] = 1
                }
            }
        }
        let data = buf.withUnsafeBufferPointer { Data(buffer: $0) }
        lock.lock(); cache = (strength, data); lock.unlock()
        return data
    }
}
