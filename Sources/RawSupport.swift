import Foundation
import CoreImage
import UniformTypeIdentifiers

/// The develop values that are applied inside the RAW decoder instead of on rendered pixels.
struct RawKey: Equatable {
    var exposure: Double
    var temperature: Double
    var tint: Double
    static let neutral = RawKey(exposure: 0, temperature: 0, tint: 0)
}

extension DevelopSettings {
    var rawKey: RawKey { RawKey(exposure: exposure, temperature: temperature, tint: tint) }

    /// The same settings with the RAW-stage values removed, so they are not applied twice.
    var withoutRawStage: DevelopSettings {
        var s = self
        s.exposure = 0
        s.temperature = 0
        s.tint = 0
        return s
    }
}

/// Wraps CIRAWFilter for one camera RAW file (NEF, CR2/CR3, ARW, RAF, ORF, RW2, DNG …).
/// Exposure and white balance are applied to the sensor data, and the output is an
/// unclamped floating-point image, so highlights above white can still be recovered.
final class RawSource {
    let url: URL
    /// Full-resolution, oriented size of the decoded image.
    let fullSize: CGSize
    private let filter: CIRAWFilter
    private let asShotTemperature: Float
    private let asShotTint: Float
    private let lock = NSLock()

    init?(url: URL) {
        guard let f = CIRAWFilter(imageURL: url) else { return nil }
        f.scaleFactor = 1
        guard let probe = f.outputImage, probe.extent.width >= 1, probe.extent.height >= 1 else { return nil }
        if #available(macOS 26.0, *), f.isHighlightRecoverySupported {
            f.isHighlightRecoveryEnabled = true
        }
        self.url = url
        self.filter = f
        self.fullSize = probe.extent.size
        self.asShotTemperature = f.neutralTemperature
        self.asShotTint = f.neutralTint
    }

    static func isRaw(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .rawImage) ?? false
    }

    /// Decoded image in full-resolution coordinates (origin at zero). `scale` < 1 decodes
    /// fewer pixels for previews; the result is then stretched back to full-size coordinates.
    func image(_ key: RawKey, scale: CGFloat = 1) -> CIImage? {
        lock.lock()
        defer { lock.unlock() }
        filter.scaleFactor = Float(min(1, max(0.01, scale)))
        filter.exposure = Float(key.exposure)
        // Work in mireds so the slider feels the same for tungsten and daylight shots.
        // Right (+) = warmer, matching the non-RAW pipeline.
        let mired = 1e6 / Double(asShotTemperature) - key.temperature * 0.8
        filter.neutralTemperature = Float(1e6 / max(20, mired))
        filter.neutralTint = asShotTint + Float(key.tint * 1.2)
        guard let out = filter.outputImage else { return nil }
        let e = out.extent
        guard e.width >= 1, e.height >= 1 else { return nil }
        return out
            .transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
            .transformed(by: CGAffineTransform(scaleX: fullSize.width / e.width, y: fullSize.height / e.height))
            .cropped(to: CGRect(origin: .zero, size: fullSize))
    }

    /// 8-bit rendering with the camera's as-shot settings, used as the editable layer pixels.
    func defaultRender(maxPixel: CGFloat? = nil) -> CGImage? {
        let scale = maxPixel.map { min(1, $0 / max(fullSize.width, fullSize.height)) } ?? 1
        guard let img = image(.neutral, scale: scale) else { return nil }
        if scale >= 1 { return Renderer.cgImage(img, rect: img.extent) }
        let small = img.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1.0])
        let rect = CGRect(x: 0, y: 0, width: floor(fullSize.width * scale), height: floor(fullSize.height * scale))
        return Renderer.cgImage(small, rect: rect)
    }
}
