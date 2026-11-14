// Generates AppIcon.iconset PNGs. Usage: MakeIcon <output.iconset>
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let cs = CGColorSpace(name: CGColorSpace.sRGB)!

func render(_ px: Int) -> CGImage {
    let s = CGFloat(px)
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let inset = s * 0.09
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let path = CGPath(roundedRect: rect, cornerWidth: rect.width * 0.225, cornerHeight: rect.width * 0.225, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03, color: CGColor(gray: 0, alpha: 0.4))
    ctx.addPath(path); ctx.setFillColor(CGColor(gray: 0.1, alpha: 1)); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(path); ctx.clip()
    // Shutter housing: dark anodised metal with a soft top-left sheen
    let bg = CGGradient(colorsSpace: cs, colors: [
        CGColor(red: 0.24, green: 0.25, blue: 0.27, alpha: 1),
        CGColor(red: 0.10, green: 0.10, blue: 0.11, alpha: 1),
        CGColor(red: 0.04, green: 0.04, blue: 0.05, alpha: 1),
    ] as CFArray, locations: [0, 0.55, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: rect.minX, y: rect.maxY), end: CGPoint(x: rect.maxX, y: rect.minY), options: [])

    let c = CGPoint(x: s / 2, y: s / 2)
    let r = rect.width * 0.30

    // Silver lens-mount ring
    let ringR = r * 1.16
    ctx.saveGState()
    ctx.addEllipse(in: CGRect(x: c.x - ringR, y: c.y - ringR, width: ringR * 2, height: ringR * 2))
    ctx.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
    ctx.clip(using: .evenOdd)
    let ring = CGGradient(colorsSpace: cs, colors: [
        CGColor(red: 0.93, green: 0.94, blue: 0.96, alpha: 1),
        CGColor(red: 0.55, green: 0.57, blue: 0.60, alpha: 1),
        CGColor(red: 0.85, green: 0.86, blue: 0.88, alpha: 1),
        CGColor(red: 0.40, green: 0.41, blue: 0.44, alpha: 1),
    ] as CFArray, locations: [0, 0.4, 0.65, 1])!
    ctx.drawLinearGradient(ring, start: CGPoint(x: c.x - ringR, y: c.y + ringR), end: CGPoint(x: c.x + ringR, y: c.y - ringR), options: [])
    ctx.restoreGState()

    // Shutter blades: brushed steel, each with its own shading
    let blades = 6
    let hole = r * 0.32
    for i in 0..<blades {
        let a0 = CGFloat(i) / CGFloat(blades) * 2 * .pi
        let a1 = a0 + 2 * .pi / CGFloat(blades)
        // Wedge extended past the rim, then clipped to the circle so blades fill it edge to edge
        let p = CGMutablePath()
        p.move(to: c)
        p.addLine(to: CGPoint(x: c.x + cos(a0) * r * 1.6, y: c.y + sin(a0) * r * 1.6))
        p.addLine(to: CGPoint(x: c.x + cos(a1) * r * 1.6, y: c.y + sin(a1) * r * 1.6))
        p.closeSubpath()
        ctx.saveGState()
        ctx.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        ctx.clip()
        ctx.addPath(p); ctx.clip()
        let lit = 0.30 + 0.07 * CGFloat(i % 3)
        let blade = CGGradient(colorsSpace: cs, colors: [
            CGColor(red: lit + 0.10, green: lit + 0.11, blue: lit + 0.13, alpha: 1),
            CGColor(red: lit - 0.16, green: lit - 0.15, blue: lit - 0.14, alpha: 1),
        ] as CFArray, locations: [0, 1])!
        let mid = (a0 + a1) / 2
        ctx.drawLinearGradient(blade,
                               start: CGPoint(x: c.x + cos(a0) * r, y: c.y + sin(a0) * r),
                               end: CGPoint(x: c.x + cos(mid) * r * 0.3, y: c.y + sin(mid) * r * 0.3), options: [])
        ctx.restoreGState()
        // Blade edge: dark seam with a thin highlight, like overlapping metal leaves
        ctx.setLineCap(.round)
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.75))
        ctx.setLineWidth(s * 0.012)
        ctx.move(to: c); ctx.addLine(to: CGPoint(x: c.x + cos(a0) * r, y: c.y + sin(a0) * r)); ctx.strokePath()
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.25))
        ctx.setLineWidth(s * 0.004)
        let off = s * 0.007
        ctx.move(to: CGPoint(x: c.x - sin(a0) * off, y: c.y + cos(a0) * off))
        ctx.addLine(to: CGPoint(x: c.x + cos(a0) * r - sin(a0) * off, y: c.y + sin(a0) * r + cos(a0) * off))
        ctx.strokePath()
    }

    // Inner bezel line where blades meet the ring
    ctx.setStrokeColor(CGColor(gray: 0.05, alpha: 1))
    ctx.setLineWidth(s * 0.02)
    ctx.strokeEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))

    // Aperture opening: deep lens glass with coated reflections
    ctx.saveGState()
    ctx.addEllipse(in: CGRect(x: c.x - hole, y: c.y - hole, width: hole * 2, height: hole * 2))
    ctx.clip()
    let glass = CGGradient(colorsSpace: cs, colors: [
        CGColor(red: 0.18, green: 0.22, blue: 0.45, alpha: 1),
        CGColor(red: 0.02, green: 0.02, blue: 0.06, alpha: 1),
    ] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glass, startCenter: CGPoint(x: c.x - hole * 0.3, y: c.y + hole * 0.3), startRadius: 0,
                           endCenter: c, endRadius: hole, options: [.drawsAfterEndLocation])
    ctx.setFillColor(CGColor(gray: 1, alpha: 0.8))
    let g1 = hole * 0.30
    ctx.fillEllipse(in: CGRect(x: c.x - hole * 0.55, y: c.y + hole * 0.15, width: g1, height: g1))
    ctx.setFillColor(CGColor(red: 0.6, green: 0.4, blue: 1.0, alpha: 0.5))
    let g2 = hole * 0.16
    ctx.fillEllipse(in: CGRect(x: c.x + hole * 0.25, y: c.y - hole * 0.45, width: g2, height: g2))
    ctx.restoreGState()

    // Brush stroke accent in shutter-release red
    ctx.setStrokeColor(CGColor(red: 0.90, green: 0.16, blue: 0.14, alpha: 1))
    ctx.setLineWidth(s * 0.045)
    ctx.setLineCap(.round)
    ctx.move(to: CGPoint(x: rect.minX + rect.width * 0.18, y: rect.minY + rect.height * 0.16))
    ctx.addCurve(to: CGPoint(x: rect.maxX - rect.width * 0.16, y: rect.minY + rect.height * 0.2),
                 control1: CGPoint(x: rect.midX - rect.width * 0.1, y: rect.minY + rect.height * 0.05),
                 control2: CGPoint(x: rect.midX + rect.width * 0.1, y: rect.minY + rect.height * 0.3))
    ctx.strokePath()
    ctx.restoreGState()
    return ctx.makeImage()!
}

for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = base * scale
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        let dest = CGImageDestinationCreateWithURL(out.appendingPathComponent(name) as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, render(px), nil)
        CGImageDestinationFinalize(dest)
    }
}
