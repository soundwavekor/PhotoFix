import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Global app state: the photo catalog, current module/tool and tool options.
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var photos: [PhotoDocument] = []
    @Published var currentID: UUID? {
        didSet {
            guard currentID != oldValue else { return }
            current?.loadIfNeeded()
            zoom = 1
            pan = .zero
            cropRect = nil
            cropAspect = 0
            activeMaskID = nil
        }
    }
    @Published var module: Module = .library
    @Published var developSimple = UserDefaults.standard.object(forKey: "developSimple") as? Bool ?? true {
        didSet { UserDefaults.standard.set(developSimple, forKey: "developSimple") }
    }
    @Published var showWelcome = !UserDefaults.standard.bool(forKey: "didShowWelcome")
    @Published var tool: Tool = .heal { didSet { if tool != .crop { cropRect = nil } } }

    @Published var brushSize: Double = 30
    @Published var brushOpacity: Double = 1
    @Published var brushColor: Color = .white

    @Published var zoom: CGFloat = 1
    @Published var pan: CGSize = .zero
    @Published var fitScale: CGFloat = 1
    @Published var cropRect: CGRect?
    @Published var cropAspect: Double = 0   // width ÷ height; 0 = free
    @Published var activeMaskID: UUID?      // local-adjustment mask being edited on the canvas
    @Published var compareSplit = false     // before/after split view
    @Published var splitPos: CGFloat = 0.5
    @Published var maskBrushSize: Double = 0.06   // brush-mask radius as a fraction of the diagonal
    @Published var maskPaintErase = false

    @Published var minRating = 0
    @Published var flagFilter = 0  // 0 all, 1 picks only, -1 hide rejects
    @Published var thumbSize: CGFloat = 180

    @Published var userPresets: [Preset] = []
    @Published var clipboard: DevelopSettings?

    @Published var showExport = false
    @Published var showNewCanvas = false
    @Published var pendingFilter: FilterKind?
    @Published var pendingText: TextRequest?

    var current: PhotoDocument? { photos.first { $0.id == currentID } }

    var visiblePhotos: [PhotoDocument] {
        photos.filter { p in
            p.rating >= minRating && (flagFilter == 0 || (flagFilter == 1 ? p.flag == 1 : p.flag != -1))
        }
    }

    init() {
        loadCatalog()
    }

    // MARK: Navigation

    func select(_ doc: PhotoDocument) { currentID = doc.id }

    func open(_ doc: PhotoDocument, in module: Module) {
        currentID = doc.id
        self.module = module
    }

    func step(_ delta: Int) {
        let list = visiblePhotos
        guard !list.isEmpty else { return }
        let next: Int
        if let idx = list.firstIndex(where: { $0.id == currentID }) {
            next = min(list.count - 1, max(0, idx + delta))
        } else {
            // Current photo is filtered out of view: move to the near end in the step direction.
            next = delta >= 0 ? 0 : list.count - 1
        }
        currentID = list[next].id
    }

    func setRating(_ doc: PhotoDocument, _ r: Int) {
        doc.rating = r
        objectWillChange.send()
        scheduleSave()
    }

    func setFlag(_ doc: PhotoDocument, _ f: Int) {
        doc.flag = f
        objectWillChange.send()
        scheduleSave()
    }

    // MARK: Autosave
    //
    // Develop edits, ratings and flags are written to the catalog, and destructive layer edits to
    // per-photo sidecars, a short moment after the last change — so a crash or force-quit loses at
    // most the last couple of seconds instead of the whole session.

    private var saveWork: DispatchWorkItem?

    func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.performSave() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    private func performSave() {
        saveCatalog()
        // Encode and write sidecars off the main thread; capture snapshots here on main.
        let snaps = photos.compactMap { doc -> Project.Snapshot? in
            guard doc.needsSidecarSave, let s = doc.editSnapshot() else { return nil }
            doc.needsSidecarSave = false
            return s
        }
        guard !snaps.isEmpty else { return }
        Renderer.queue.async { snaps.forEach { Project.save($0) } }
    }

    /// Flushes everything synchronously (called on quit, when a background task may not finish).
    func flushSaves() {
        saveWork?.cancel()
        saveCatalog()
        for doc in photos where doc.needsSidecarSave {
            if let s = doc.editSnapshot() { Project.save(s) }
            doc.needsSidecarSave = false
        }
    }

    /// Sets the crop aspect ratio and, when fixed, snaps the crop box to a centred rect of that ratio.
    func applyCropAspect(_ ratio: Double) {
        cropAspect = ratio
        guard let doc = current, doc.canvasSize.width > 0, ratio > 0 else { return }
        cropRect = CropMath.centered(ratio: ratio, canvas: doc.canvasSize)
    }

    func zoomBy(_ factor: CGFloat) { zoom = min(32, max(0.1, zoom * factor)) }
    func zoomFit() { zoom = 1; pan = .zero }
    func zoomActual() { zoom = 1 / max(fitScale, 0.0001); pan = .zero }

    // MARK: Import

    func importPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.image, .folder]
        panel.prompt = "가져오기"
        panel.message = "사진 또는 폴더를 선택하세요"
        if panel.runModal() == .OK { importURLs(panel.urls) }
    }

    func importURLs(_ urls: [URL]) {
        var files: [URL] = []
        let fm = FileManager.default
        for u in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: u.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                if let en = fm.enumerator(at: u, includingPropertiesForKeys: [.contentTypeKey], options: [.skipsHiddenFiles]) {
                    for case let f as URL in en where Self.isImage(f) { files.append(f) }
                }
            } else if Self.isImage(u) {
                files.append(u)
            }
        }
        let existing = Set(photos.compactMap { $0.url?.standardizedFileURL.path })
        let fresh = files
            .filter { !existing.contains($0.standardizedFileURL.path) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .map { PhotoDocument(url: $0) }
        guard !fresh.isEmpty else { return }
        fresh.forEach { $0.loadThumbnail() }
        photos.append(contentsOf: fresh)
        if currentID == nil || current == nil { currentID = fresh.first?.id }
        saveCatalog()
    }

    static func isImage(_ url: URL) -> Bool {
        guard let t = UTType(filenameExtension: url.pathExtension) else { return false }
        return t.conforms(to: .image)
    }

    func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var handled = false
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            handled = true
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                DispatchQueue.main.async { self.importURLs([url]) }
            }
        }
        return handled
    }

    func remove(_ doc: PhotoDocument) {
        guard let idx = photos.firstIndex(where: { $0.id == doc.id }) else { return }
        photos.remove(at: idx)
        if let url = doc.url { Project.delete(for: url) }
        if currentID == doc.id { currentID = photos.isEmpty ? nil : photos[min(idx, photos.count - 1)].id }
        saveCatalog()
    }

    func newCanvas(width: Int, height: Int, background: CGColor?) {
        let doc = PhotoDocument(name: "새 캔버스 \(width)×\(height)", size: CGSize(width: width, height: height), background: background)
        doc.thumbnail = Renderer.blank(CGSize(width: 64, height: 64 * CGFloat(height) / CGFloat(max(width, 1))), fill: background)
        photos.append(doc)
        currentID = doc.id
        module = .edit
        tool = .brush
    }

    func importAsLayer() {
        guard let doc = current else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.prompt = "레이어로 가져오기"
        if panel.runModal() == .OK, let url = panel.url { doc.importLayer(from: url) }
    }

    // MARK: Develop settings clipboard & presets

    func copySettings() { clipboard = current?.develop }

    func pasteSettings(to docs: [PhotoDocument]? = nil) {
        guard let clip = clipboard else { return }
        for d in docs ?? [current].compactMap({ $0 }) {
            d.checkpoint()
            d.develop = clip
        }
        if docs != nil { saveCatalog() }
    }

    /// Copies develop settings onto a list of photos (each keeps its own undo). Pure/testable.
    @discardableResult
    static func applyDevelop(_ settings: DevelopSettings, to docs: [PhotoDocument]) -> Int {
        for d in docs { d.checkpoint(); d.develop = settings }
        return docs.count
    }

    /// Copies one photo's develop settings onto every other currently-visible photo (batch edit).
    @discardableResult
    func applyDevelopToVisible(from source: PhotoDocument) -> Int {
        let n = AppState.applyDevelop(source.develop, to: visiblePhotos.filter { $0.id != source.id })
        scheduleSave()
        return n
    }

    func saveUserPreset(named name: String) {
        guard let doc = current else { return }
        userPresets.append(Preset(name: name.isEmpty ? "내 스타일 \(userPresets.count + 1)" : name, settings: doc.develop))
        saveCatalog()
    }

    func deleteUserPreset(_ p: Preset) {
        userPresets.removeAll { $0.id == p.id }
        saveCatalog()
    }

    // MARK: Catalog persistence

    private struct CatalogEntry: Codable {
        var path: String
        var rating: Int
        var flag: Int
        var develop: DevelopSettings
    }

    private struct CatalogFile: Codable {
        var photos: [CatalogEntry]
        var presets: [Preset]
    }

    private static var catalogURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = support.appendingPathComponent("PhotoFix", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("catalog.json")
        // Carry over the catalog saved under the app's previous name.
        let legacy = support.appendingPathComponent("Pixelia/catalog.json")
        if !FileManager.default.fileExists(atPath: file.path), FileManager.default.fileExists(atPath: legacy.path) {
            try? FileManager.default.copyItem(at: legacy, to: file)
        }
        return file
    }

    func saveCatalog() {
        let entries = photos.compactMap { p -> CatalogEntry? in
            guard let url = p.url else { return nil }
            return CatalogEntry(path: url.path, rating: p.rating, flag: p.flag, develop: p.develop)
        }
        let file = CatalogFile(photos: entries, presets: userPresets)
        if let data = try? JSONEncoder().encode(file) {
            try? data.write(to: Self.catalogURL, options: .atomic)
        }
    }

    /// Catalogs saved by older versions lack newer DevelopSettings fields; fill them with
    /// defaults so decoding never fails and the user's edits are kept.
    private static func fillMissingDevelopKeys(_ data: Data) -> Data {
        guard var root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let defData = try? JSONEncoder().encode(DevelopSettings()),
              let defaults = (try? JSONSerialization.jsonObject(with: defData)) as? [String: Any] else { return data }
        func patch(_ list: Any?, key: String) -> [[String: Any]]? {
            guard let items = list as? [[String: Any]] else { return nil }
            return items.map { item in
                var item = item
                var dev = item[key] as? [String: Any] ?? [:]
                for (k, v) in defaults where dev[k] == nil { dev[k] = v }
                item[key] = dev
                return item
            }
        }
        if let p = patch(root["photos"], key: "develop") { root["photos"] = p }
        if let p = patch(root["presets"], key: "settings") { root["presets"] = p }
        return (try? JSONSerialization.data(withJSONObject: root)) ?? data
    }

    private func loadCatalog() {
        guard let raw = try? Data(contentsOf: Self.catalogURL) else { return }
        let data = Self.fillMissingDevelopKeys(raw)
        guard let file = try? JSONDecoder().decode(CatalogFile.self, from: data) else { return }
        userPresets = file.presets
        for e in file.photos where FileManager.default.fileExists(atPath: e.path) {
            let doc = PhotoDocument(url: URL(fileURLWithPath: e.path))
            doc.rating = e.rating
            doc.flag = e.flag
            doc.develop = e.develop
            doc.loadThumbnail()
            photos.append(doc)
        }
        currentID = photos.first?.id
    }
}

extension CGSize {
    static func + (a: CGSize, b: CGSize) -> CGSize { CGSize(width: a.width + b.width, height: a.height + b.height) }
}

extension Color {
    var cgColorSRGB: CGColor {
        (NSColor(self).usingColorSpace(.sRGB) ?? .white).cgColor
    }
}
