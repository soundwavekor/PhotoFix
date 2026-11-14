import SwiftUI
import AppKit
import CoreImage

// MARK: - Export

/// Makes a list of export file names unique by appending -2, -3 … to duplicates.
enum ExportNaming {
    static func dedupe(_ names: [String]) -> [String] {
        var used = Set<String>()
        var out: [String] = []
        for name in names {
            var base = name
            if used.contains(base) {
                var n = 2
                while used.contains("\(base)-\(n)") { n += 1 }
                base = "\(base)-\(n)"
            }
            used.insert(base)
            out.append(base)
        }
        return out
    }
}

struct ExportSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var scope = 0
    @State private var format: ExportFormat = .jpeg
    @State private var quality = 0.9
    @State private var maxEdge = 0
    @State private var colorProfile = 0   // 0 sRGB, 1 Display P3
    @State private var includeMetadata = true
    @State private var progress: Double?
    @State private var message: String?

    private let sizes = [0, 6000, 4096, 2048, 1080]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("저장하기").font(.title2.weight(.semibold))
            Form {
                Picker("대상", selection: $scope) {
                    Text("현재 사진").tag(0)
                    Text("표시된 모든 사진 (\(state.visiblePhotos.count)장)").tag(1)
                }
                Picker("형식", selection: $format) {
                    ForEach(ExportFormat.allCases) { Text($0.label).tag($0) }
                }
                if format.lossy {
                    HStack {
                        Slider(value: $quality, in: 0.3...1) { Text("품질") }
                        Text("\(Int(quality * 100))").monospacedDigit().frame(width: 30)
                    }
                }
                Picker("긴 변 크기", selection: $maxEdge) {
                    ForEach(sizes, id: \.self) { Text($0 == 0 ? "원본" : "\($0) px").tag($0) }
                }
                Picker("색 프로파일", selection: $colorProfile) {
                    Text("sRGB (표준·웹)").tag(0)
                    Text("Display P3 (광색역)").tag(1)
                }
                Toggle("촬영 정보(날짜·카메라·GPS) 포함", isOn: $includeMetadata)
            }
            if let progress {
                ProgressView(value: progress)
            }
            if let message {
                Text(message).font(.system(size: 11)).foregroundStyle(Theme.text2)
            }
            HStack {
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("내보내기…") { run() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(progress != nil || (scope == 0 && state.current == nil))
            }
        }
        .padding(22)
        .frame(width: 440)
    }

    private func run() {
        let docs: [PhotoDocument] = scope == 0 ? [state.current].compactMap { $0 } : state.visiblePhotos
        guard !docs.isEmpty else { return }
        var targets: [(PhotoDocument, URL)] = []
        if docs.count == 1 {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [format.utType]
            let base = (docs[0].name as NSString).deletingPathExtension
            panel.nameFieldStringValue = base + "-편집." + format.ext
            guard panel.runModal() == .OK, let url = panel.url else { return }
            targets = [(docs[0], url)]
        } else {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.prompt = "이 폴더로 내보내기"
            guard panel.runModal() == .OK, let dir = panel.url else { return }
            let bases = ExportNaming.dedupe(docs.map { ($0.name as NSString).deletingPathExtension })
            for (d, base) in zip(docs, bases) {
                targets.append((d, dir.appendingPathComponent(base + "." + format.ext)))
            }
        }

        // Capture document state on the main thread, render off it.
        let jobs = targets.map { (doc, url) in
            (url: url, source: doc.url, layers: doc.isLoaded ? doc.layers : nil, size: doc.canvasSize, settings: doc.develop,
             raw: doc.isLoaded ? doc.rawStage : nil)
        }
        let edge: CGFloat? = maxEdge == 0 ? nil : CGFloat(maxEdge)
        let fmt = format, q = quality
        let outSpace: CGColorSpace? = colorProfile == 1 ? CGColorSpace(name: CGColorSpace.displayP3) : nil
        let wantMeta = includeMetadata
        progress = 0
        DispatchQueue.global(qos: .userInitiated).async {
            var ok = 0
            for (i, job) in jobs.enumerated() {
                autoreleasepool {
                    var layers = job.layers
                    var size = job.size
                    var raw = job.raw
                    if layers == nil, let src = job.source, RawSource.isRaw(src), let source = RawSource(url: src) {
                        // Unopened RAW: decode straight from the file; the placeholder layer's pixels are never used.
                        let layer = Layer(name: "배경", image: Renderer.blank(CGSize(width: 1, height: 1)))
                        layers = [layer]
                        size = source.fullSize
                        raw = (source, layer.id)
                    }
                    if layers == nil, let src = job.source, let img = PhotoDocument.loadImage(src, maxPixel: 20000) {
                        layers = [Layer(name: "배경", image: img)]
                        size = CGSize(width: img.width, height: img.height)
                    }
                    let meta = (wantMeta ? job.source.flatMap { Renderer.sourceMetadata(from: $0) } : nil)
                    if let layers, let out = PhotoDocument.renderFinal(layers: layers, size: size, settings: job.settings, maxEdge: edge, raw: raw, colorSpace: outSpace),
                       Renderer.write(out, to: job.url, format: fmt, quality: q, metadata: meta) {
                        ok += 1
                    }
                }
                DispatchQueue.main.async { progress = Double(i + 1) / Double(jobs.count) }
            }
            DispatchQueue.main.async {
                progress = nil
                message = "\(ok) / \(jobs.count)개 파일을 내보냈습니다."
                if let first = jobs.first?.url { NSWorkspace.shared.activateFileViewerSelecting([first]) }
                if ok == jobs.count { dismiss() }
            }
        }
    }
}

// MARK: - New canvas

struct NewCanvasSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var width = 1920
    @State private var height = 1080
    @State private var background = 0

    private let presets: [(String, Int, Int)] = [
        ("FHD", 1920, 1080), ("4K", 3840, 2160), ("정사각형", 1080, 1080),
        ("인스타 세로", 1080, 1350), ("A4 300dpi", 2480, 3508),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("빈 캔버스").font(.title2.weight(.semibold))
            HStack {
                ForEach(presets, id: \.0) { p in
                    Button(p.0) { width = p.1; height = p.2 }.controlSize(.small)
                }
            }
            Form {
                TextField("폭 (px)", value: $width, format: .number.grouping(.never))
                TextField("높이 (px)", value: $height, format: .number.grouping(.never))
                Picker("배경", selection: $background) {
                    Text("흰색").tag(0)
                    Text("검정").tag(1)
                    Text("투명").tag(2)
                }
                .pickerStyle(.segmented)
            }
            HStack {
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("만들기") {
                    let w = min(16000, max(1, width)), h = min(16000, max(1, height))
                    let bg: CGColor? = background == 0 ? CGColor(gray: 1, alpha: 1) : background == 1 ? CGColor(gray: 0, alpha: 1) : nil
                    state.newCanvas(width: w, height: h, background: bg)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 460)
    }
}

// MARK: - Filter

struct FilterSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    let kind: FilterKind
    @State private var amount: Double = 0
    @State private var previewImage: CGImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(kind.label).font(.title2.weight(.semibold))
            ZStack {
                CheckerView()
                if let previewImage { Image(decorative: previewImage, scale: 1).resizable().scaledToFit() }
            }
            .frame(height: 220)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            if let p = kind.parameter {
                HStack {
                    Text(p.2)
                    Slider(value: $amount, in: p.0)
                    Text(String(format: p.0.upperBound <= 10 ? "%.2f" : "%.0f", amount)).monospacedDigit().frame(width: 44)
                }
            }
            Text("선택한 레이어에 적용됩니다. ⌘Z로 되돌릴 수 있습니다.").font(.system(size: 11)).foregroundStyle(Theme.text2)
            HStack {
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("적용") {
                    state.current?.applyFilter(kind, amount: amount)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 440)
        .onAppear {
            amount = kind.parameter?.1 ?? 0
            updatePreview()
        }
        .onChange(of: amount) { _, _ in updatePreview() }
    }

    /// Runs the filter on a downscaled copy of the selected layer for a quick preview.
    private func updatePreview() {
        guard let doc = state.current, let i = doc.selectedIndex else { return }
        let src = doc.layers[i].image
        let k = kind, a = amount
        Renderer.queue.async {
            let scale = min(1, 600 / CGFloat(max(src.width, src.height)))
            guard let small = Renderer.thumbnail(of: src, maxEdge: 600) else { return }
            // Spatial parameters are scaled so the preview matches the full-size result.
            let spatial: Set<FilterKind> = [.gaussianBlur, .motionBlur, .pixellate, .crystallize, .pointillize]
            let adj = spatial.contains(k) ? max(k == .pixellate ? 1 : 0, a * Double(scale)) : a
            let out = k.apply(CIImage(cgImage: small), amount: adj)
            let cg = Renderer.cgImage(out, rect: CGRect(x: 0, y: 0, width: small.width, height: small.height))
            DispatchQueue.main.async { previewImage = cg }
        }
    }
}

// MARK: - Text

struct TextSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    let request: TextRequest
    @State private var text = "텍스트"
    @State private var fontName = "Apple SD Gothic Neo"
    @State private var size: Double = 72
    @State private var bold = true

    private let fonts = ["Apple SD Gothic Neo", "Helvetica Neue", "Avenir Next", "Futura", "Georgia", "Didot", "Menlo", "Noteworthy", "Chalkboard SE"]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("텍스트 추가").font(.title2.weight(.semibold))
            TextEditor(text: $text)
                .font(.system(size: 14))
                .frame(height: 90)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.border))
            Form {
                Picker("글꼴", selection: $fontName) {
                    ForEach(fonts, id: \.self) { Text($0).font(.custom($0, size: 13)).tag($0) }
                }
                HStack {
                    Slider(value: $size, in: 8...600) { Text("크기") }
                    Text("\(Int(size)) px").monospacedDigit().frame(width: 56)
                }
                Toggle("굵게", isOn: $bold)
                ColorPicker("색상", selection: $state.brushColor, supportsOpacity: true)
            }
            HStack {
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("추가") {
                    let color = NSColor(state.brushColor).usingColorSpace(.sRGB) ?? .white
                    state.current?.addText(text, at: request.point, fontName: fontName, size: size, bold: bold, color: color)
                    state.tool = .move
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 440)
    }
}
