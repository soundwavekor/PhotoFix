import SwiftUI
import AppKit
import CoreImage
import ImageIO

/// One photo / canvas: a stack of raster layers plus non-destructive develop settings.
final class PhotoDocument: ObservableObject, Identifiable {
    let id = UUID()
    let url: URL?

    @Published var name: String
    @Published var rating = 0
    @Published var flag = 0   // -1 reject, 0 none, 1 pick
    @Published var develop = DevelopSettings() {
        didSet {
            if develop != oldValue { scheduleRender(); if tracksEdits { AppState.shared.scheduleSave() } }
        }
    }
    @Published var layers: [Layer] = [] {
        didSet {
            layersVersion &+= 1
            scheduleRender()
            if tracksEdits {
                hasDestructiveEdits = true
                needsSidecarSave = true
                AppState.shared.scheduleSave()
            }
        }
    }
    @Published var selectedLayerID: UUID?
    @Published var canvasSize: CGSize = .zero
    @Published var showBefore = false { didSet { scheduleRender() } }
    /// When true the render also produces `beforePreview` for the split compare view.
    @Published var wantsBefore = false { didSet { if wantsBefore != oldValue { scheduleRender() } } }

    @Published private(set) var preview: CGImage?
    @Published private(set) var beforePreview: CGImage?
    @Published private(set) var previewScale: CGFloat = 1
    @Published private(set) var histogram: Histogram?
    @Published var thumbnail: CGImage?
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published private(set) var isLoading = false
    @Published private(set) var loadFailed = false
    @Published private(set) var isBusy = false
    @Published var info: [(String, String)] = []

    var moveOffset: CGSize = .zero
    private(set) var isLoaded = false
    /// Destructive (pixel/layer) edits have been made, so the layer state must be saved as a sidecar.
    private(set) var hasDestructiveEdits = false
    /// The sidecar is out of date and should be rewritten by the next autosave.
    var needsSidecarSave = false
    /// False until the initial image is in place, so loading a photo is not mistaken for an edit.
    private var tracksEdits = false
    private var layersVersion = 0
    private var base: (version: Int, raw: RawKey?, image: CIImage)?
    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []
    private let generation = RenderGeneration()

    /// Set when the photo is a camera RAW file decoded through CIRAWFilter.
    private(set) var raw: RawSource?
    private var rawLayerID: UUID?
    private var rawPixels: CGImage?

    private struct Snapshot {
        let layers: [Layer]
        let size: CGSize
        let develop: DevelopSettings
        let selected: UUID?
    }

    init(url: URL) {
        self.url = url
        self.name = url.lastPathComponent
    }

    init(name: String, size: CGSize, background: CGColor?) {
        self.url = nil
        self.name = name
        self.canvasSize = size
        self.isLoaded = true
        let layer = Layer(name: "배경", image: Renderer.blank(size, fill: background))
        self.layers = [layer]
        self.selectedLayerID = layer.id
        self.info = [("크기", "\(Int(size.width)) × \(Int(size.height))")]
        self.tracksEdits = true
        scheduleRender()
    }

    var selectedIndex: Int? { layers.firstIndex { $0.id == selectedLayerID } }

    var isRawFile: Bool { raw != nil }

    /// The RAW file and the layer it feeds, as long as that layer's pixels are untouched.
    /// After painting, healing, cropping or rotating it, the layer is treated as a normal image.
    var rawStage: (source: RawSource, layerID: UUID)? {
        guard let raw, let id = rawLayerID, let pixels = rawPixels,
              let l = layers.first(where: { $0.id == id }), l.image === pixels else { return nil }
        return (raw, id)
    }
    var isEdited: Bool { !develop.isDefault || layers.count > 1 || !undoStack.isEmpty }

    // MARK: Loading

    func loadThumbnail() {
        guard let url, thumbnail == nil else { return }
        DispatchQueue.global(qos: .utility).async {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return }
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 400,
            ]
            let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
            let info = PhotoDocument.metadata(src, url: url)
            DispatchQueue.main.async {
                if self.thumbnail == nil { self.thumbnail = thumb }
                self.info = info
            }
        }
    }

    static func metadata(_ src: CGImageSource, url: URL) -> [(String, String)] {
        var out: [(String, String)] = []
        guard let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return out }
        if let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int {
            out.append(("크기", "\(w) × \(h)"))
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path), let bytes = attrs[.size] as? Int64 {
            out.append(("파일 크기", ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)))
        }
        if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            let make = tiff[kCGImagePropertyTIFFMake] as? String ?? ""
            let model = tiff[kCGImagePropertyTIFFModel] as? String ?? ""
            let cam = model.hasPrefix(make) ? model : "\(make) \(model)"
            if !cam.trimmingCharacters(in: .whitespaces).isEmpty { out.append(("카메라", cam.trimmingCharacters(in: .whitespaces))) }
        }
        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            if let lens = exif[kCGImagePropertyExifLensModel] as? String { out.append(("렌즈", lens)) }
            if let f = exif[kCGImagePropertyExifFNumber] as? Double { out.append(("조리개", String(format: "f/%.1f", f))) }
            if let t = exif[kCGImagePropertyExifExposureTime] as? Double {
                out.append(("셔터", t >= 1 ? String(format: "%.1f초", t) : "1/\(Int((1 / t).rounded()))초"))
            }
            if let iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first { out.append(("ISO", "\(iso)")) }
            if let fl = exif[kCGImagePropertyExifFocalLength] as? Double { out.append(("초점 거리", "\(Int(fl))mm")) }
            if let d = exif[kCGImagePropertyExifDateTimeOriginal] as? String { out.append(("촬영일", d)) }
        }
        return out
    }

    static func loadImage(_ url: URL, maxPixel: Int = 8000) -> CGImage? {
        if RawSource.isRaw(url), let raw = RawSource(url: url), let cg = raw.defaultRender(maxPixel: CGFloat(maxPixel)) {
            return Renderer.normalize(cg)
        }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return Renderer.normalize(cg)
    }

    func loadIfNeeded() {
        guard !isLoaded, !isLoading, let url else { return }
        isLoading = true
        DispatchQueue.global(qos: .userInitiated).async {
            // A saved sidecar (brush/heal/text/crop/layer edits) takes priority over the original.
            if let restored = Project.load(for: url) {
                DispatchQueue.main.async {
                    self.isLoading = false
                    self.isLoaded = true
                    self.canvasSize = restored.size
                    self.develop = restored.develop
                    self.selectedLayerID = restored.selected ?? restored.layers.last?.id
                    self.layers = restored.layers
                    self.hasDestructiveEdits = true
                    self.tracksEdits = true
                }
                return
            }
            // RAW files are decoded at full resolution (no pixel cap) through CIRAWFilter.
            var raw = RawSource.isRaw(url) ? RawSource(url: url) : nil
            var img = raw?.defaultRender().map(Renderer.normalize)
            if img == nil { raw = nil; img = PhotoDocument.loadImage(url) }
            DispatchQueue.main.async {
                self.isLoading = false
                guard let img else { self.loadFailed = true; return }
                self.isLoaded = true
                self.canvasSize = CGSize(width: img.width, height: img.height)
                let layer = Layer(name: "배경", image: img)
                if let raw {
                    self.raw = raw
                    self.rawLayerID = layer.id
                    self.rawPixels = img
                }
                self.selectedLayerID = layer.id
                self.layers = [layer]
                self.tracksEdits = true
            }
        }
    }

    /// An immutable copy of the current layer state for the autosave thread. Main-thread only.
    func editSnapshot() -> Project.Snapshot? {
        guard let url, isLoaded, hasDestructiveEdits else { return nil }
        return Project.Snapshot(source: url, layers: layers, size: canvasSize,
                                selected: selectedLayerID, develop: develop)
    }

    // MARK: Rendering

    func scheduleRender() {
        guard !layers.isEmpty, canvasSize.width > 0 else { return }
        let token = generation.next()
        let layers = self.layers
        let size = canvasSize
        var settings = showBefore ? DevelopSettings() : develop
        let offset = moveOffset
        let movingID = selectedLayerID
        let version = layersVersion
        // RAW: exposure and white balance are decoded from sensor data, the rest runs on pixels.
        let rawStage = self.rawStage
        let rawKey: RawKey? = rawStage == nil ? nil : settings.rawKey
        if rawStage != nil { settings = settings.withoutRawStage }
        let cached: CIImage? = (offset == .zero && base?.version == version && base?.raw == rawKey) ? base?.image : nil
        let makeThumb = !showBefore
        let makeBefore = wantsBefore && !showBefore

        Renderer.queue.async { [weak self] in
            guard let self, self.generation.isCurrent(token) else { return }
            let scale = min(1, Renderer.previewMaxEdge / max(size.width, size.height))
            var baseImage: CIImage
            var newBase: CIImage?
            if let cached {
                baseImage = cached
            } else {
                var override: (id: UUID, image: CIImage)?
                if let rawStage, let rawKey, let img = rawStage.source.image(rawKey, scale: scale) {
                    override = (rawStage.layerID, img)
                }
                let comp = Renderer.composite(layers, size: size, scale: scale, moving: offset == .zero ? nil : movingID,
                                              offset: offset, override: override)
                let rect = CGRect(x: 0, y: 0, width: max(1, floor(size.width * scale)), height: max(1, floor(size.height * scale)))
                if override != nil {
                    guard let f = Renderer.floatImage(comp, rect: rect) else { return }
                    baseImage = f
                } else {
                    guard let cg = Renderer.cgImage(comp, rect: rect) else { return }
                    baseImage = CIImage(cgImage: cg)
                }
                if offset == .zero { newBase = baseImage }
            }
            guard self.generation.isCurrent(token) else { return }
            let out = Develop.apply(baseImage, settings, scale: scale)
            guard let cg = Renderer.cgImage(out, rect: baseImage.extent) else { return }
            let hist = Renderer.histogram(of: cg)
            let thumb = makeThumb ? Renderer.thumbnail(of: cg, maxEdge: 400) : nil
            // "Before" = the composited image with no develop adjustments, for the split compare.
            let beforeCG = makeBefore ? Renderer.cgImage(baseImage, rect: baseImage.extent) : nil
            DispatchQueue.main.async {
                if let newBase, version == self.layersVersion { self.base = (version, rawKey, newBase) }
                guard self.generation.isCurrent(token) else { return }
                self.preview = cg
                self.previewScale = scale
                self.histogram = hist
                if let thumb { self.thumbnail = thumb }
                if makeBefore { self.beforePreview = beforeCG }
            }
        }
    }

    /// Full-quality render used by export. Safe to call off the main thread.
    static func renderFinal(layers: [Layer], size: CGSize, settings: DevelopSettings, maxEdge: CGFloat?,
                            raw: (source: RawSource, layerID: UUID)? = nil,
                            colorSpace: CGColorSpace? = nil) -> CGImage? {
        let scale = maxEdge.map { min(1, $0 / max(size.width, size.height)) } ?? 1
        let rect = CGRect(x: 0, y: 0, width: max(1, floor(size.width * scale)), height: max(1, floor(size.height * scale)))
        var settings = settings
        var override: (id: UUID, image: CIImage)?
        if let raw, let img = raw.source.image(settings.rawKey) {
            override = (raw.layerID, img)
            settings = settings.withoutRawStage
        }
        let comp = Renderer.composite(layers, size: size, scale: scale, override: override).cropped(to: rect)
        let out = Develop.apply(comp, settings, scale: scale)
        if let colorSpace { return Renderer.cgImage(out, rect: rect, colorSpace: colorSpace) }
        return Renderer.cgImage(out, rect: rect)
    }

    // MARK: Undo

    private func snapshot() -> Snapshot {
        Snapshot(layers: layers, size: canvasSize, develop: develop, selected: selectedLayerID)
    }

    func checkpoint() {
        undoStack.append(snapshot())
        if undoStack.count > 40 { undoStack.removeFirst() }
        redoStack.removeAll()
        refreshUndo()
    }

    func undo() {
        guard let s = undoStack.popLast() else { return }
        redoStack.append(snapshot())
        restore(s)
    }

    func redo() {
        guard let s = redoStack.popLast() else { return }
        undoStack.append(snapshot())
        restore(s)
    }

    private func restore(_ s: Snapshot) {
        canvasSize = s.size
        develop = s.develop
        layers = s.layers
        selectedLayerID = s.selected ?? layers.last?.id
        refreshUndo()
    }

    private func refreshUndo() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
    }

    // MARK: Layer management

    private func insertLayer(_ layer: Layer) {
        let idx = selectedIndex.map { $0 + 1 } ?? layers.count
        layers.insert(layer, at: idx)
        selectedLayerID = layer.id
    }

    func addLayer() {
        guard canvasSize.width > 0 else { return }
        checkpoint()
        insertLayer(Layer(name: "레이어 \(layers.count + 1)", image: Renderer.blank(canvasSize)))
    }

    func duplicateLayer() {
        guard let i = selectedIndex else { return }
        checkpoint()
        insertLayer(layers[i].copy(named: layers[i].name + " 복사"))
    }

    func deleteLayer() {
        guard let i = selectedIndex, layers.count > 1 else { return }
        checkpoint()
        layers.remove(at: i)
        selectedLayerID = layers[max(0, i - 1)].id
    }

    func moveLayer(up: Bool) {
        guard let i = selectedIndex else { return }
        let j = up ? i + 1 : i - 1
        guard layers.indices.contains(j) else { return }
        checkpoint()
        layers.swapAt(i, j)
    }

    func updateLayer(_ id: UUID, _ change: (inout Layer) -> Void) {
        guard let i = layers.firstIndex(where: { $0.id == id }) else { return }
        var l = layers[i]
        change(&l)
        layers[i] = l
    }

    func mergeDown() {
        guard let i = selectedIndex, i > 0 else { return }
        checkpoint()
        var lower = layers[i - 1]
        var lowerOpaque = lower
        lowerOpaque.opacity = 1
        lowerOpaque.blend = .normal
        lowerOpaque.visible = true
        let comp = Renderer.composite([lowerOpaque, layers[i]], size: canvasSize, scale: 1)
        guard let img = Renderer.cgImage(comp, rect: CGRect(origin: .zero, size: canvasSize)) else { return }
        lower.image = img
        layers.replaceSubrange((i - 1)...i, with: [lower])
        selectedLayerID = lower.id
    }

    func flatten() {
        guard layers.count > 1 else { return }
        checkpoint()
        let comp = Renderer.composite(layers, size: canvasSize, scale: 1)
        guard let img = Renderer.cgImage(comp, rect: CGRect(origin: .zero, size: canvasSize)) else { return }
        let l = Layer(name: "배경", image: img)
        layers = [l]
        selectedLayerID = l.id
    }

    func importLayer(from url: URL) {
        guard canvasSize.width > 0, let img = PhotoDocument.loadImage(url) else { return }
        checkpoint()
        let w = CGFloat(img.width), h = CGFloat(img.height)
        let s = min(1, canvasSize.width / w, canvasSize.height / h)
        let rect = CGRect(x: (canvasSize.width - w * s) / 2, y: (canvasSize.height - h * s) / 2, width: w * s, height: h * s)
        let ctx = Renderer.makeContext(canvasSize)!
        ctx.interpolationQuality = .high
        ctx.draw(img, in: rect)
        insertLayer(Layer(name: url.deletingPathExtension().lastPathComponent, image: ctx.makeImage()!))
    }

    // MARK: Pixel operations

    private func redraw(_ image: CGImage, size: CGSize? = nil, _ draw: (CGContext) -> Void) -> CGImage? {
        guard let ctx = Renderer.makeContext(size ?? canvasSize) else { return nil }
        ctx.interpolationQuality = .high
        draw(ctx)
        return ctx.makeImage()
    }

    func commitStroke(_ pts: [CGPoint], width: CGFloat, color: CGColor, erase: Bool) {
        guard let i = selectedIndex, !pts.isEmpty else { return }
        checkpoint()
        let size = canvasSize
        let src = layers[i].image
        let out = redraw(src) { ctx in
            ctx.draw(src, in: CGRect(origin: .zero, size: size))
            ctx.translateBy(x: 0, y: size.height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.setLineWidth(width)
            if erase { ctx.setBlendMode(.destinationOut) }
            ctx.setStrokeColor(color)
            ctx.setFillColor(color)
            if pts.count == 1 {
                let p = pts[0]
                ctx.fillEllipse(in: CGRect(x: p.x - width / 2, y: p.y - width / 2, width: width, height: width))
            } else {
                ctx.addLines(between: pts)
                ctx.strokePath()
            }
        }
        if let out { layers[i].image = out }
    }

    /// Spot-heals the painted area on the selected layer. Runs off the main thread.
    func heal(_ pts: [CGPoint], width: CGFloat) {
        guard let i = selectedIndex, !pts.isEmpty, !isBusy else { return }
        let layerID = layers[i].id
        let src = layers[i].image
        isBusy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let out = Healing.heal(src, points: pts, width: width)
            DispatchQueue.main.async {
                self.isBusy = false
                guard let out, let j = self.layers.firstIndex(where: { $0.id == layerID }),
                      self.layers[j].image === src else { return }
                self.checkpoint()
                self.layers[j].image = out
            }
        }
    }

    func commitMove() {
        let offset = moveOffset
        moveOffset = .zero
        guard let i = selectedIndex, offset != .zero else { scheduleRender(); return }
        checkpoint()
        let size = canvasSize
        let src = layers[i].image
        if let out = redraw(src, { $0.draw(src, in: CGRect(x: offset.width, y: -offset.height, width: size.width, height: size.height)) }) {
            layers[i].image = out
        }
    }

    func crop(to rect: CGRect) {
        let r = rect.integral.intersection(CGRect(origin: .zero, size: canvasSize))
        guard r.width >= 2, r.height >= 2 else { return }
        checkpoint()
        let newLayers = layers.map { l -> Layer in
            var c = l
            if let img = l.image.cropping(to: r) { c.image = Renderer.normalize(img) }
            return c
        }
        canvasSize = r.size
        layers = newLayers
    }

    func rotate(clockwise: Bool) {
        guard canvasSize.width > 0 else { return }
        checkpoint()
        let W = canvasSize.width, H = canvasSize.height
        let newSize = CGSize(width: H, height: W)
        let newLayers = layers.map { l -> Layer in
            var c = l
            let out = redraw(l.image, size: newSize) { ctx in
                if clockwise {
                    ctx.translateBy(x: 0, y: W)
                    ctx.rotate(by: -.pi / 2)
                } else {
                    ctx.translateBy(x: H, y: 0)
                    ctx.rotate(by: .pi / 2)
                }
                ctx.draw(l.image, in: CGRect(x: 0, y: 0, width: W, height: H))
            }
            if let out { c.image = out }
            return c
        }
        canvasSize = newSize
        layers = newLayers
    }

    func flip(horizontal: Bool) {
        guard canvasSize.width > 0 else { return }
        checkpoint()
        let size = canvasSize
        layers = layers.map { l -> Layer in
            var c = l
            let out = redraw(l.image) { ctx in
                if horizontal {
                    ctx.translateBy(x: size.width, y: 0)
                    ctx.scaleBy(x: -1, y: 1)
                } else {
                    ctx.translateBy(x: 0, y: size.height)
                    ctx.scaleBy(x: 1, y: -1)
                }
                ctx.draw(l.image, in: CGRect(origin: .zero, size: size))
            }
            if let out { c.image = out }
            return c
        }
    }

    func applyFilter(_ kind: FilterKind, amount: Double) {
        guard let i = selectedIndex else { return }
        checkpoint()
        let input = CIImage(cgImage: layers[i].image)
        let out = kind.apply(input, amount: amount)
        if let img = Renderer.cgImage(out, rect: CGRect(origin: .zero, size: canvasSize)) {
            layers[i].image = img
        }
    }

    func addText(_ text: String, at p: CGPoint, fontName: String, size: CGFloat, bold: Bool, color: NSColor) {
        guard canvasSize.width > 0, !text.isEmpty else { return }
        checkpoint()
        var font = NSFont(name: fontName, size: size) ?? NSFont.systemFont(ofSize: size)
        if bold { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
        let attr = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        let canvas = canvasSize
        let img = redraw(Renderer.blank(canvas)) { ctx in
            ctx.translateBy(x: 0, y: canvas.height)
            ctx.scaleBy(x: 1, y: -1)
            let ns = NSGraphicsContext(cgContext: ctx, flipped: true)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ns
            attr.draw(at: p)
            NSGraphicsContext.restoreGraphicsState()
        }
        guard let img else { return }
        let title = String(text.prefix(16)).replacingOccurrences(of: "\n", with: " ")
        insertLayer(Layer(name: "T  \(title)", image: img))
    }

    func sampleColor(at p: CGPoint) -> NSColor? {
        guard let img = preview else { return nil }
        let x = Int(p.x * previewScale), y = Int(p.y * previewScale)
        guard x >= 0, y >= 0, x < img.width, y < img.height else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        let ok: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: Renderer.colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(img, in: CGRect(x: -x, y: -(img.height - 1 - y), width: img.width, height: img.height))
            return true
        }
        guard ok else { return nil }
        return NSColor(srgbRed: CGFloat(px[0]) / 255, green: CGFloat(px[1]) / 255, blue: CGFloat(px[2]) / 255, alpha: 1)
    }

    // MARK: Develop helpers

    /// Small, unadjusted render of the layers – used to preview presets on this photo.
    func baseThumbnail(maxEdge: CGFloat = 200) -> CGImage? {
        guard !layers.isEmpty, canvasSize.width > 0 else { return nil }
        let scale = min(1, maxEdge / max(canvasSize.width, canvasSize.height))
        let comp = Renderer.composite(layers, size: canvasSize, scale: scale)
        return Renderer.cgImage(comp, rect: CGRect(x: 0, y: 0, width: max(1, floor(canvasSize.width * scale)), height: max(1, floor(canvasSize.height * scale))))
    }

    /// Nudges one setting by a step – used by the beginner "quick fix" buttons.
    func nudge(_ change: (inout DevelopSettings) -> Void) {
        checkpoint()
        var d = develop
        change(&d)
        develop = d
    }

    func autoTone() {
        guard let h = histogram else { return }
        checkpoint()
        var d = develop
        let evDelta = 2.2 * log2(0.46 / max(h.mean, 0.02)) * 0.7
        d.exposure = min(3, max(-3, d.exposure + evDelta))
        if h.high < 0.96 { d.whites = min(60, (0.96 - h.high) * 250) }
        if h.low > 0.03 { d.blacks = max(-60, -(h.low - 0.03) * 300) }
        if d.vibrance < 10 { d.vibrance = 10 }
        develop = d
    }
}
