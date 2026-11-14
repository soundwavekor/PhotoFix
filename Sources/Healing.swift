import Foundation
import CoreGraphics

/// Spot-healing: removes blemishes painted over with a brush.
///
/// For each piece of the stroke we
///  1. search nearby for a source patch whose surroundings match the area around the blemish,
///  2. copy that patch's texture over the blemish, and
///  3. correct its colour/brightness with a smooth membrane solved from the boundary
///     difference (a Poisson-style blend), so there is no visible seam.
enum Healing {
    static func heal(_ image: CGImage, points: [CGPoint], width: CGFloat) -> CGImage? {
        guard !points.isEmpty, width >= 1 else { return image }
        let W = image.width, H = image.height
        guard let ctx = Renderer.makeContext(CGSize(width: W, height: H)), let base = ctx.data else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: W, height: H))
        let px = base.assumingMemoryBound(to: UInt8.self)
        let bpr = ctx.bytesPerRow

        for chunk in split(points, maxLength: max(width * 2.5, 30)) {
            healChunk(px, bpr: bpr, W: W, H: H, points: chunk, width: width)
        }
        return ctx.makeImage()
    }

    /// Breaks a long stroke into pieces so each piece can find its own nearby source.
    private static func split(_ pts: [CGPoint], maxLength: CGFloat) -> [[CGPoint]] {
        var out: [[CGPoint]] = []
        var cur: [CGPoint] = [pts[0]]
        var len: CGFloat = 0
        for p in pts.dropFirst() {
            len += hypot(p.x - cur.last!.x, p.y - cur.last!.y)
            cur.append(p)
            if len >= maxLength {
                out.append(cur)
                cur = [p]
                len = 0
            }
        }
        if cur.count > 1 || out.isEmpty { out.append(cur) }
        return out
    }

    private static func healChunk(_ px: UnsafeMutablePointer<UInt8>, bpr: Int, W: Int, H: Int, points: [CGPoint], width: CGFloat) {
        let radius = width / 2
        let margin = max(4, Int((width * 0.35).rounded()))
        var minX = CGFloat.infinity, minY = CGFloat.infinity, maxX = -CGFloat.infinity, maxY = -CGFloat.infinity
        for p in points { minX = min(minX, p.x); minY = min(minY, p.y); maxX = max(maxX, p.x); maxY = max(maxY, p.y) }
        // Stroke bounds (what gets replaced) and box = stroke + a ring of context around it.
        let sx0 = Int(floor(minX - radius)), sy0 = Int(floor(minY - radius))
        let sx1 = Int(ceil(maxX + radius)), sy1 = Int(ceil(maxY + radius))
        let bx0 = max(0, sx0 - margin), by0 = max(0, sy0 - margin)
        let bx1 = min(W, sx1 + margin), by1 = min(H, sy1 + margin)
        let bw = bx1 - bx0, bh = by1 - by0
        guard bw > 2, bh > 2 else { return }

        // Rasterise the stroke into an anti-aliased mask covering the box.
        guard let mctx = CGContext(data: nil, width: bw, height: bh, bitsPerComponent: 8, bytesPerRow: bw,
                                   space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let mdata = mctx.data else { return }
        mctx.translateBy(x: 0, y: CGFloat(bh))
        mctx.scaleBy(x: 1, y: -1)
        mctx.translateBy(x: CGFloat(-bx0), y: CGFloat(-by0))
        mctx.setStrokeColor(gray: 1, alpha: 1)
        mctx.setFillColor(gray: 1, alpha: 1)
        mctx.setLineWidth(width)
        mctx.setLineCap(.round)
        mctx.setLineJoin(.round)
        if points.count == 1 {
            mctx.fillEllipse(in: CGRect(x: points[0].x - radius, y: points[0].y - radius, width: width, height: width))
        } else {
            mctx.addLines(between: points)
            mctx.strokePath()
        }
        let mask = mdata.assumingMemoryBound(to: UInt8.self)   // row 0 = top, matches image coords

        // Domain (pixels to replace) and ring (known pixels around them, used for matching).
        var domain: [Int] = []
        var ring: [Int] = []
        for y in 0..<bh {
            for x in 0..<bw {
                let i = y * bw + x
                if mask[i] > 0 {
                    if x == 0 || y == 0 || x == bw - 1 || y == bh - 1 { mask[i] = 0; ring.append(i) } else { domain.append(i) }
                } else {
                    ring.append(i)
                }
            }
        }
        guard !domain.isEmpty, !ring.isEmpty else { return }

        @inline(__always) func off(_ x: Int, _ y: Int) -> Int { y * bpr + x * 4 }

        // --- 1. Find the best source offset -------------------------------------------------
        let strokeRect = CGRect(x: sx0 - margin, y: sy0 - margin, width: sx1 - sx0 + 2 * margin, height: sy1 - sy0 + 2 * margin)
        let size = CGFloat(max(sx1 - sx0, sy1 - sy0))
        let step = max(1, ring.count / 3000)
        var best: (dx: Int, dy: Int, score: Double)?
        for (di, factor) in [1.15, 1.6, 2.2, 3.0, 4.0].enumerated() {
            let dist = Double(size) * factor + Double(margin)
            for a in 0..<24 {
                let ang = Double(a) / 24 * 2 * .pi
                let dx = Int((cos(ang) * dist).rounded()), dy = Int((sin(ang) * dist).rounded())
                // Source box must lie inside the image and must not overlap the area being replaced.
                guard bx0 + dx >= 0, by0 + dy >= 0, bx1 + dx <= W, by1 + dy <= H else { continue }
                if strokeRect.offsetBy(dx: CGFloat(dx), dy: CGFloat(dy)).intersects(strokeRect) { continue }
                var score = 0.0
                var k = 0
                while k < ring.count {
                    let i = ring[k]
                    let x = bx0 + i % bw, y = by0 + i / bw
                    let t = px + off(x, y), s = px + off(x + dx, y + dy)
                    let r = Double(t[0]) - Double(s[0]), g = Double(t[1]) - Double(s[1]), b = Double(t[2]) - Double(s[2])
                    score += r * r + g * g + b * b
                    k += step
                }
                score *= 1 + 0.08 * Double(di)   // mild preference for closer sources
                if best == nil || score < best!.score { best = (dx, dy, score) }
            }
        }

        // --- 2. Membrane: D = target - source on the boundary, smoothly interpolated inside ---
        let n = bw * bh
        var D = [Float](repeating: 0, count: n * 3)
        var S = [Float](repeating: 0, count: n * 3)
        let (sdx, sdy) = best.map { ($0.dx, $0.dy) } ?? (0, 0)
        let haveSource = best != nil
        for y in 0..<bh {
            for x in 0..<bw {
                let i = y * bw + x
                let t = px + off(bx0 + x, by0 + y)
                for c in 0..<3 {
                    // Without a usable source we fall back to a pure smooth fill from the edges.
                    let sv: Float = haveSource ? Float((px + off(bx0 + x + sdx, by0 + y + sdy))[c]) : 0
                    S[i * 3 + c] = sv
                    D[i * 3 + c] = Float(t[c]) - sv
                }
            }
        }
        // Start the interior at the ring average so the solver converges quickly.
        var mean: (Float, Float, Float) = (0, 0, 0)
        for i in ring { mean.0 += D[i * 3]; mean.1 += D[i * 3 + 1]; mean.2 += D[i * 3 + 2] }
        let rc = Float(ring.count)
        for i in domain { D[i * 3] = mean.0 / rc; D[i * 3 + 1] = mean.1 / rc; D[i * 3 + 2] = mean.2 / rc }

        // Successive over-relaxation of Laplace's equation over the domain.
        let iterations = min(1500, max(80, Int(Double(size) * 2.5)))
        let omega: Float = 1.9
        D.withUnsafeMutableBufferPointer { d in
            for _ in 0..<iterations {
                for i in domain {
                    for c in 0..<3 {
                        let j = i * 3 + c
                        let avg = (d[j - 3] + d[j + 3] + d[j - bw * 3] + d[j + bw * 3]) * 0.25
                        d[j] += omega * (avg - d[j])
                    }
                }
            }
        }

        // --- 3. Write back: source texture + correction, feathered by the mask ---------------
        for i in domain {
            let x = bx0 + i % bw, y = by0 + i / bw
            let t = px + off(x, y)
            let a = Float(mask[i]) / 255
            for c in 0..<3 {
                let healed = min(255, max(0, S[i * 3 + c] + D[i * 3 + c]))
                let v = Float(t[c]) * (1 - a) + healed * a
                t[c] = UInt8(min(Float(t[3]), max(0, v.rounded())))
            }
        }
    }
}
