import Foundation
import CoreGraphics
import ImageIO
import CryptoKit
import UniformTypeIdentifiers

// MARK: - Edit persistence
//
// The catalog stores only develop settings, rating and flag per photo. Destructive work done in
// the "꾸미기" module — brush strokes, healing, text, crop, filters and extra layers — lives only
// in memory and would be lost on quit. `Project` saves that full layer state to a sidecar package
// in Application Support, keyed by the source file's path, and restores it when the photo reopens.

enum Project {
    private static let version = 1

    static var editsDir: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = support.appendingPathComponent("PhotoFix/Edits", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Stable package location for a given source photo path.
    private static func packageURL(for source: URL) -> URL {
        let digest = SHA256.hash(data: Data(source.standardizedFileURL.path.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return editsDir.appendingPathComponent(hex + ".pfedit", isDirectory: true)
    }

    struct LayerRecord: Codable {
        var id: String
        var name: String
        var opacity: Double
        var blend: BlendMode
        var visible: Bool
        var file: String
    }

    struct Manifest: Codable {
        var version: Int
        var canvasW: Double
        var canvasH: Double
        var selected: String?
        var develop: DevelopSettings
        var layers: [LayerRecord]
    }

    struct Snapshot {
        var source: URL
        var layers: [Layer]
        var size: CGSize
        var selected: UUID?
        var develop: DevelopSettings
    }

    static func exists(for source: URL) -> Bool {
        FileManager.default.fileExists(atPath: packageURL(for: source).path)
    }

    /// Writes the document's full layer state. Safe to call off the main thread; the caller passes
    /// an immutable snapshot captured on the main thread.
    @discardableResult
    static func save(_ snap: Snapshot) -> Bool {
        var records: [LayerRecord] = []
        var files: [(String, Data)] = []
        for (i, layer) in snap.layers.enumerated() {
            guard let data = png(layer.image) else { return false }
            let file = "layer\(i).png"
            files.append((file, data))
            records.append(LayerRecord(id: layer.id.uuidString, name: layer.name,
                                       opacity: layer.opacity, blend: layer.blend, visible: layer.visible, file: file))
        }
        let manifest = Manifest(version: version, canvasW: snap.size.width, canvasH: snap.size.height,
                                selected: snap.selected?.uuidString, develop: snap.develop, layers: records)
        guard let manifestData = try? JSONEncoder().encode(manifest) else { return false }

        // Write to a temporary package, then swap it in atomically.
        let dest = packageURL(for: snap.source)
        let tmp = editsDir.appendingPathComponent(UUID().uuidString + ".tmp", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
            try manifestData.write(to: tmp.appendingPathComponent("manifest.json"))
            for (name, data) in files { try data.write(to: tmp.appendingPathComponent(name)) }
            if FileManager.default.fileExists(atPath: dest.path) {
                _ = try FileManager.default.replaceItemAt(dest, withItemAt: tmp)
            } else {
                try FileManager.default.moveItem(at: tmp, to: dest)
            }
            return true
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            return false
        }
    }

    /// Restores layer state for a photo, or nil if there is no sidecar / it cannot be read.
    static func load(for source: URL) -> Snapshot? {
        let dir = packageURL(for: source)
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("manifest.json")),
              let m = try? JSONDecoder().decode(Manifest.self, from: data), !m.layers.isEmpty else { return nil }
        var layers: [Layer] = []
        for rec in m.layers {
            guard let img = readPNG(dir.appendingPathComponent(rec.file)) else { return nil }
            var l = Layer(name: rec.name, image: img)
            if let uuid = UUID(uuidString: rec.id) { l.id = uuid }
            l.opacity = rec.opacity
            l.blend = rec.blend
            l.visible = rec.visible
            layers.append(l)
        }
        let selected = m.selected.flatMap { UUID(uuidString: $0) }
        return Snapshot(source: source, layers: layers, size: CGSize(width: m.canvasW, height: m.canvasH),
                        selected: selected, develop: m.develop)
    }

    static func delete(for source: URL) {
        try? FileManager.default.removeItem(at: packageURL(for: source))
    }

    // MARK: PNG helpers

    static func png(_ img: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    private static func readPNG(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        return Renderer.normalize(cg)
    }
}
