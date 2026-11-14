import Foundation
import CoreImage

// MARK: - Local adjustments (masks)
//
// A mask selects part of the photo — a radial oval or a linear gradient — and applies its own
// tonal/colour adjustments only there. Several masks can stack. Geometry is stored in normalised
// 0…1 canvas coordinates (cx,cy from the top-left) so a mask lands in the same place at every zoom
// and export size.

enum MaskKind: String, Codable, CaseIterable, Identifiable {
    case radial, linear, brush
    var id: String { rawValue }
    var label: String {
        switch self { case .radial: return "원형"; case .linear: return "직선"; case .brush: return "브러시" }
    }
    var symbol: String {
        switch self { case .radial: return "circle.dashed"; case .linear: return "line.diagonal"; case .brush: return "paintbrush.pointed" }
    }
}

/// One freehand brush stroke for a brush mask. Points are normalised (0…1, top-origin); radius is
/// a fraction of the image diagonal, so a mask scales with the photo.
struct BrushStroke: Codable, Equatable {
    var points: [CGPoint]
    var radius: Double
    var erase: Bool
}

/// The subset of develop adjustments a mask can apply.
struct MaskAdjust: Codable, Equatable {
    var exposure = 0.0      // EV, −4…4
    var contrast = 0.0
    var highlights = 0.0
    var shadows = 0.0
    var whites = 0.0
    var blacks = 0.0
    var temperature = 0.0
    var tint = 0.0
    var saturation = 0.0
    var clarity = 0.0
    var isNeutral: Bool { self == MaskAdjust() }
}

struct LocalMask: Codable, Equatable, Identifiable {
    var id = UUID()
    var kind: MaskKind
    var enabled = true
    var inverted = false

    // Geometry (normalised; y measured from the top).
    var cx = 0.5
    var cy = 0.5
    var radius = 0.3        // radial: size as a fraction of the half-diagonal
    var feather = 0.5       // 0 hard … 1 very soft
    var angle = 0.0         // linear: direction in degrees
    var length = 0.3        // linear: falloff distance as a fraction of the diagonal
    var strokes: [BrushStroke] = []   // brush: painted strokes

    var adjust = MaskAdjust()

    var isActive: Bool {
        enabled && !adjust.isNeutral && (kind != .brush || !strokes.isEmpty)
    }
}

enum Masking {
    /// Grayscale selection image (white = fully adjusted) for a mask over the given extent.
    static func maskImage(_ m: LocalMask, extent: CGRect) -> CIImage {
        let W = extent.width, H = extent.height
        let diag = hypot(W, H)
        func pt(_ x: Double, _ y: Double) -> CIVector {
            CIVector(x: extent.minX + CGFloat(x) * W, y: extent.minY + CGFloat(1 - y) * H)
        }
        let white = CIColor(red: 1, green: 1, blue: 1)
        let black = CIColor(red: 0, green: 0, blue: 0)
        let c0 = m.inverted ? black : white
        let c1 = m.inverted ? white : black

        let img: CIImage
        switch m.kind {
        case .radial:
            let outer = max(1, CGFloat(m.radius) * diag / 2)
            let inner = outer * CGFloat(1 - min(0.99, max(0, m.feather)))
            img = CIFilter(name: "CIRadialGradient", parameters: [
                kCIInputCenterKey: pt(m.cx, m.cy),
                "inputRadius0": inner, "inputRadius1": outer,
                "inputColor0": c0, "inputColor1": c1,
            ])!.outputImage!
        case .linear:
            let p0 = pt(m.cx, m.cy)
            let a = m.angle * .pi / 180
            let len = max(1, CGFloat(m.length) * diag)
            let p1 = CIVector(x: p0.x + CGFloat(cos(a)) * len, y: p0.y - CGFloat(sin(a)) * len)
            img = CIFilter(name: "CILinearGradient", parameters: [
                "inputPoint0": p0, "inputPoint1": p1,
                "inputColor0": c0, "inputColor1": c1,
            ])!.outputImage!
        case .brush:
            return brushMask(m, extent: extent)
        }
        return img.cropped(to: extent)
    }

    /// Rasterises a brush mask's strokes into a soft grayscale selection.
    private static func brushMask(_ m: LocalMask, extent: CGRect) -> CIImage {
        let W = max(1, Int(extent.width)), H = max(1, Int(extent.height))
        let diag = hypot(extent.width, extent.height)
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
            return CIImage(color: .black).cropped(to: extent)
        }
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        ctx.setLineCap(.round); ctx.setLineJoin(.round)
        for s in m.strokes {
            let g: CGFloat = s.erase ? 0 : 1
            ctx.setStrokeColor(gray: g, alpha: 1); ctx.setFillColor(gray: g, alpha: 1)
            let w = max(1, s.radius * diag * 2)
            ctx.setLineWidth(w)
            // Normalised (top-origin) → CG points (bottom-origin), matching the other masks' orientation.
            let pts = s.points.map { CGPoint(x: $0.x * extent.width, y: (1 - $0.y) * extent.height) }
            if pts.count == 1 {
                ctx.fillEllipse(in: CGRect(x: pts[0].x - w / 2, y: pts[0].y - w / 2, width: w, height: w))
            } else if pts.count > 1 {
                ctx.beginPath(); ctx.addLines(between: pts); ctx.strokePath()
            }
        }
        guard let cg = ctx.makeImage() else { return CIImage(color: .black).cropped(to: extent) }
        var img = CIImage(cgImage: cg)
        let feather = max(0.5, m.feather * diag * 0.03)
        img = img.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: feather]).cropped(to: extent)
        if m.inverted { img = img.applyingFilter("CIColorInvert") }
        return img.cropped(to: extent)
    }

    /// Applies one mask's adjustments to the whole image; the caller blends it in through the mask.
    static func applyLocal(_ input: CIImage, _ a: MaskAdjust, scale: CGFloat) -> CIImage {
        var img = input
        let extent = input.extent

        if a.temperature != 0 || a.tint != 0 {
            img = img.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500 + a.temperature * 35, y: a.tint * 1.2),
                "inputTargetNeutral": CIVector(x: 6500, y: 0),
            ])
        }
        if a.exposure != 0 {
            img = img.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: a.exposure])
        }

        let hAmount = 1 + min(0, a.highlights) / 100
        let sAmount = max(0, a.shadows) / 100
        if hAmount < 1 || sAmount > 0 {
            img = img.applyingFilter("CIHighlightShadowAdjust", parameters: [
                "inputHighlightAmount": hAmount, "inputShadowAmount": sAmount,
            ])
        }

        let hi = max(0, a.highlights) / 100
        let sh = min(0, a.shadows) / 100
        let y0 = a.blacks / 100 * 0.12
        let y1 = 0.25 + sh * 0.12 + a.blacks / 100 * 0.04
        let y3 = 0.75 + hi * 0.1 + a.whites / 100 * 0.04
        let y4 = 1 + a.whites / 100 * 0.12
        if y0 != 0 || y1 != 0.25 || y3 != 0.75 || y4 != 1 {
            img = img.applyingFilter("CIToneCurve", parameters: [
                "inputPoint0": CIVector(x: 0, y: y0),
                "inputPoint1": CIVector(x: 0.25, y: y1),
                "inputPoint2": CIVector(x: 0.5, y: 0.5),
                "inputPoint3": CIVector(x: 0.75, y: y3),
                "inputPoint4": CIVector(x: 1, y: min(1, y4)),
            ])
        }

        if a.contrast != 0 || a.saturation != 0 {
            img = img.applyingFilter("CIColorControls", parameters: [
                kCIInputContrastKey: 1 + a.contrast / 100 * 0.6,
                kCIInputSaturationKey: 1 + a.saturation / 100,
            ])
        }

        if a.clarity > 0 {
            img = img.clampedToExtent().applyingFilter("CIUnsharpMask", parameters: [
                kCIInputRadiusKey: max(2, 40 * scale), kCIInputIntensityKey: a.clarity / 100 * 0.7,
            ]).cropped(to: extent)
        } else if a.clarity < 0 {
            let soft = img.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(1, 12 * scale)]).cropped(to: extent)
            img = img.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: soft, kCIInputTimeKey: -a.clarity / 100 * 0.6])
        }

        return img.cropped(to: extent)
    }
}
