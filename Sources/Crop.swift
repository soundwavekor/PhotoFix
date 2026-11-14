import Foundation
import CoreGraphics

// MARK: - Crop geometry (pure, testable)

enum CropMath {
    /// Largest rect of the given width÷height ratio, centred inside a canvas.
    static func centered(ratio: Double, canvas: CGSize) -> CGRect {
        guard ratio > 0, canvas.width > 0, canvas.height > 0 else { return CGRect(origin: .zero, size: canvas) }
        var w = canvas.width, h = canvas.width / ratio
        if h > canvas.height { h = canvas.height; w = canvas.height * ratio }
        return CGRect(x: (canvas.width - w) / 2, y: (canvas.height - h) / 2, width: w, height: h)
    }

    /// Crop rect for a drag from `start` to `current`, forced to `ratio` (if > 0), kept inside canvas.
    static func dragRect(start a: CGPoint, current b: CGPoint, ratio: Double, canvas: CGSize) -> CGRect {
        let bounds = CGRect(origin: .zero, size: canvas)
        guard ratio > 0 else {
            let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
            return r.intersection(bounds)
        }
        let sx: CGFloat = b.x >= a.x ? 1 : -1, sy: CGFloat = b.y >= a.y ? 1 : -1
        var w = max(abs(b.x - a.x), abs(b.y - a.y) * ratio)
        let availX = sx > 0 ? canvas.width - a.x : a.x
        let availY = sy > 0 ? canvas.height - a.y : a.y
        w = min(w, min(availX, availY * ratio))
        let h = w / ratio
        let x = sx > 0 ? a.x : a.x - w
        let y = sy > 0 ? a.y : a.y - h
        return CGRect(x: x, y: y, width: w, height: h).intersection(bounds)
    }
}
