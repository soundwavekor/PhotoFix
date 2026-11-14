import SwiftUI
import CoreImage
import UniformTypeIdentifiers

struct DevelopModuleView: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        if let doc = state.current {
            DevelopWorkspace(doc: doc).id(doc.id)
        } else {
            EmptyStateView()
        }
    }
}

private struct DevelopWorkspace: View {
    @ObservedObject var doc: PhotoDocument

    var body: some View {
        HStack(spacing: 12) {
            PhotoStage(doc: doc, editing: false)
            DevelopPanel(doc: doc).frame(width: 330)
        }
        .padding(.horizontal, 16)
    }
}

/// The photo on its rounded backdrop with the floating view controls on top.
struct PhotoStage<Overlay: View>: View {
    @ObservedObject var doc: PhotoDocument
    let editing: Bool
    @ViewBuilder var overlay: () -> Overlay

    var body: some View {
        CanvasView(doc: doc, editing: editing)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.border))
            .overlay(alignment: .top) { CanvasToolbar(doc: doc).padding(10) }
            .overlay { overlay() }
    }
}

extension PhotoStage where Overlay == EmptyView {
    init(doc: PhotoDocument, editing: Bool) {
        self.init(doc: doc, editing: editing) { EmptyView() }
    }
}

// MARK: - Styles (looks applied with one click)

/// Grid of styles rendered on the user's own photo, so beginners can pick by look.
struct PresetGallery: View {
    @ObservedObject var doc: PhotoDocument
    let presets: [Preset]
    var columns = 3
    var onDelete: ((Preset) -> Void)? = nil
    @State private var thumbs: [UUID: CGImage] = [:]

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 10) {
            ForEach(presets) { p in
                Button {
                    doc.checkpoint()
                    var s = p.settings
                    s.straighten = doc.develop.straighten
                    s.distortion = doc.develop.distortion
                    s.caRed = doc.develop.caRed
                    s.caBlue = doc.develop.caBlue
                    s.defringe = doc.develop.defringe
                    if s.lut.isEmpty { s.lut = doc.develop.lut; s.lutAmount = doc.develop.lutAmount }
                    doc.develop = s
                } label: {
                    VStack(spacing: 4) {
                        ZStack {
                            Theme.sunken
                            if let t = thumbs[p.id] {
                                Image(decorative: t, scale: 1).resizable().scaledToFill()
                            } else {
                                ProgressView().controlSize(.mini)
                            }
                        }
                        .frame(height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        Text(p.name).font(.system(size: 10.5, weight: .medium)).lineLimit(1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("클릭하면 '\(p.name)' 느낌을 적용합니다")
                .contextMenu {
                    if let onDelete { Button("삭제", role: .destructive) { onDelete(p) } }
                }
            }
        }
        .task(id: "\(doc.canvasSize.width)x\(doc.canvasSize.height)-\(doc.layers.count)-\(presets.count)") { await render() }
    }

    private func render() async {
        guard let base = doc.baseThumbnail(maxEdge: 180) else { return }
        let list = presets
        let thumbScale = 180 / max(doc.canvasSize.width, doc.canvasSize.height)
        let result: [UUID: CGImage] = await withCheckedContinuation { cont in
            Renderer.queue.async {
                var out: [UUID: CGImage] = [:]
                let input = CIImage(cgImage: base)
                for p in list {
                    let img = Develop.apply(input, p.settings, scale: thumbScale)
                    if let cg = Renderer.cgImage(img, rect: input.extent) { out[p.id] = cg }
                }
                cont.resume(returning: out)
            }
        }
        thumbs = result
    }
}

// MARK: - LUT looks

/// Film / cinema / mood LUTs previewed on the user's photo, plus imported .cube files.
struct LUTGallery: View {
    @ObservedObject var doc: PhotoDocument
    @AppStorage("lutCategory") private var categoryRaw = LUTCategory.film.rawValue
    @State private var userLooks = LUTLibrary.userLooks()
    @State private var thumbs: [String: CGImage] = [:]
    @State private var original: CGImage?
    @State private var importMessage: String?

    private var category: LUTCategory { LUTCategory(rawValue: categoryRaw) ?? .film }
    private var looks: [LUTLook] {
        category == .user ? userLooks : LUTLibrary.builtIn.filter { $0.category == category }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal) {
                HStack(spacing: 5) {
                    ForEach(LUTCategory.allCases) { c in
                        Chip(title: c.label, selected: c == category) { categoryRaw = c.rawValue }
                    }
                }
            }
            .scrollIndicators(.never)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 10) {
                cell(id: "", name: "없음", note: "LUT를 적용하지 않습니다.", image: original)
                ForEach(looks) { l in
                    cell(id: l.id, name: l.name, note: l.note, image: thumbs[l.id])
                        .contextMenu {
                            if l.category == .user {
                                Button("삭제", role: .destructive) { remove(l) }
                            }
                        }
                }
            }

            if category == .user {
                if userLooks.isEmpty {
                    Text("다른 앱·사이트에서 받은 .cube LUT 파일을 가져와 쓸 수 있어요. (Log 촬영용 변환 LUT는 일반 사진에선 색이 이상하게 보일 수 있어요.)")
                        .font(.system(size: 11)).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
                }
                Button { importPanel() } label: {
                    Label("LUT 파일 가져오기 (.cube)", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity)
                }
                .controlSize(.small)
                if let importMessage {
                    Text(importMessage).font(.system(size: 10.5)).foregroundStyle(Theme.text2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .task(id: "\(doc.canvasSize.width)x\(doc.canvasSize.height)-\(doc.layers.count)-\(categoryRaw)-\(userLooks.count)") {
            await render()
        }
    }

    private func cell(id: String, name: String, note: String, image: CGImage?) -> some View {
        let on = doc.develop.lut == id
        return Button {
            guard !on else { return }
            doc.nudge { $0.lut = id; if !id.isEmpty { $0.lutAmount = 100 } }
        } label: {
            VStack(spacing: 4) {
                ZStack {
                    Theme.sunken
                    if let image {
                        Image(decorative: image, scale: 1).resizable().scaledToFill()
                    } else {
                        ProgressView().controlSize(.mini)
                    }
                }
                .frame(height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(on ? Theme.accent : .clear, lineWidth: 2.5))
                Text(name).font(.system(size: 10.5, weight: on ? .semibold : .medium)).lineLimit(1)
                    .foregroundStyle(on ? Theme.accent : Theme.ink)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(note)
    }

    private func render() async {
        guard let base = doc.baseThumbnail(maxEdge: 180) else { return }
        let list = looks
        let result: [String: CGImage] = await withCheckedContinuation { cont in
            Renderer.queue.async {
                var out: [String: CGImage] = [:]
                let input = CIImage(cgImage: base)
                for l in list {
                    let img = LUTLibrary.apply(input, id: l.id, amount: 1)
                    if let cg = Renderer.cgImage(img, rect: input.extent) { out[l.id] = cg }
                }
                cont.resume(returning: out)
            }
        }
        original = base
        thumbs.merge(result) { _, new in new }
    }

    private func importPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .data]
        panel.prompt = "가져오기"
        panel.message = ".cube 형식의 3D LUT 파일을 선택하세요"
        guard panel.runModal() == .OK else { return }
        let r = LUTLibrary.importFiles(panel.urls)
        userLooks = LUTLibrary.userLooks()
        var parts: [String] = []
        if !r.added.isEmpty { parts.append("\(r.added.count)개를 가져왔어요.") }
        if !r.failed.isEmpty { parts.append("읽을 수 없는 파일: \(r.failed.joined(separator: ", "))") }
        importMessage = parts.joined(separator: " ")
        if let first = r.added.first { doc.nudge { $0.lut = first; $0.lutAmount = 100 } }
    }

    private func remove(_ l: LUTLook) {
        if doc.develop.lut == l.id { doc.nudge { $0.lut = "" } }
        LUTLibrary.delete(l)
        thumbs.removeValue(forKey: l.id)
        userLooks = LUTLibrary.userLooks()
    }
}

// MARK: - Adjustment panel

private enum AdjustCategory: String, CaseIterable, Identifiable {
    case style, light, color, local, texture, mood, shape
    var id: String { rawValue }
    var label: String {
        switch self {
        case .style: return "스타일"
        case .light: return "빛"
        case .color: return "색"
        case .local: return "부분"
        case .texture: return "질감"
        case .mood: return "분위기"
        case .shape: return "형태"
        }
    }
    var symbol: String {
        switch self {
        case .style: return "square.stack"
        case .light: return "sun.max"
        case .color: return "drop.halffull"
        case .local: return "circle.dashed"
        case .texture: return "circle.hexagongrid"
        case .mood: return "sparkles"
        case .shape: return "skew"
        }
    }
}

struct DevelopPanel: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var doc: PhotoDocument
    @AppStorage("adjustCategory") private var categoryRaw = AdjustCategory.light.rawValue
    @State private var band = 0
    @State private var newStyleName = ""
    @State private var confirmBatch = false
    @State private var batchResult: String?

    private var category: AdjustCategory { AdjustCategory(rawValue: categoryRaw) ?? .light }
    /// `developSimple` == true shows only the essential sliders, with explanations.
    private var simple: Bool { state.developSimple }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                quickCard
                categoryPicker
                switch category {
                case .style: styleCards
                case .light: lightCards
                case .color: colorCards
                case .local: localCards
                case .texture: textureCards
                case .mood: moodCards
                case .shape: shapeCards
                }
                footer
            }
            .padding(.bottom, 8)
        }
        .scrollIndicators(.never)
    }

    // MARK: Header

    private var quickCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("한 번에").font(.system(size: 13, weight: .semibold))
                Spacer()
                Toggle("모든 조절 보기", isOn: Binding(get: { !state.developSimple }, set: { state.developSimple = !$0 }))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.text2)
                    .help("끄면 핵심 조절과 설명만, 켜면 세부 조절까지 모두 보입니다")
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                QuickButton(title: "자동", symbol: "wand.and.stars") { doc.autoTone() }
                QuickButton(title: "밝게", symbol: "sun.max") { doc.nudge { $0.exposure = min(5, $0.exposure + 0.3) } }
                QuickButton(title: "어둡게", symbol: "moon") { doc.nudge { $0.exposure = max(-5, $0.exposure - 0.3) } }
                QuickButton(title: "또렷하게", symbol: "scope") {
                    doc.nudge { $0.clarity = min(100, $0.clarity + 15); $0.sharpen = min(150, $0.sharpen + 20) }
                }
                QuickButton(title: "생생하게", symbol: "paintpalette") { doc.nudge { $0.vibrance = min(100, $0.vibrance + 20) } }
                QuickButton(title: "안개 걷기", symbol: "cloud.sun") { doc.nudge { $0.dehaze = min(100, $0.dehaze + 15) } }
                QuickButton(title: "따뜻하게", symbol: "flame") { doc.nudge { $0.temperature = min(100, $0.temperature + 12) } }
                QuickButton(title: "시원하게", symbol: "snowflake") { doc.nudge { $0.temperature = max(-100, $0.temperature - 12) } }
            }
        }
        .card()
    }

    private var categoryPicker: some View {
        HStack(spacing: 4) {
            ForEach(AdjustCategory.allCases) { c in
                let on = c == category
                Button { withAnimation(.snappy(duration: 0.15)) { categoryRaw = c.rawValue } } label: {
                    VStack(spacing: 4) {
                        Image(systemName: c.symbol).font(.system(size: 14, weight: .medium))
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(on ? Theme.accent : Theme.fill))
                            .foregroundStyle(on ? Theme.onAccent : Theme.ink)
                        Text(c.label).font(.system(size: 10, weight: on ? .semibold : .regular))
                            .foregroundStyle(on ? Theme.accent : Theme.text2)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: Categories

    private var styleCards: some View {
        VStack(spacing: 12) {
            PanelSection(title: "LUT 룩", symbol: "camera.filters") {
                LUTGallery(doc: doc)
                if !doc.develop.lut.isEmpty {
                    AdjustSlider(title: "LUT 강도", value: binding(\.lutAmount), range: 0...100, format: "%.0f",
                                 defaultValue: 100, info: "LUT 느낌을 얼마나 강하게 적용할지 정합니다.",
                                 showInfo: simple, onBegin: { doc.checkpoint() })
                }
            }
            PanelSection(title: "기본 스타일", symbol: "square.stack") {
                PresetGallery(doc: doc, presets: Preset.builtIn)
            }
            PanelSection(title: "내 스타일", symbol: "heart") {
                if state.userPresets.isEmpty {
                    Text("지금 보정을 이름 붙여 저장하면 다른 사진에도 한 번에 쓸 수 있어요.")
                        .font(.system(size: 11)).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
                }
                PresetGallery(doc: doc, presets: state.userPresets, onDelete: { state.deleteUserPreset($0) })
                HStack {
                    TextField("스타일 이름", text: $newStyleName).textFieldStyle(.roundedBorder)
                    Button("저장") { state.saveUserPreset(named: newStyleName); newStyleName = "" }
                        .buttonStyle(.borderedProminent)
                }
                .controlSize(.small)
            }
        }
    }

    private var lightCards: some View {
        VStack(spacing: 12) {
            PanelSection(title: "빛", symbol: "sun.max") {
                if doc.isRawFile { RawBadge(active: doc.rawStage != nil) }
                adj("밝기", \.exposure, -5...5, format: "%+.2f", info: "사진 전체를 밝게(오른쪽) 또는 어둡게(왼쪽) 합니다.")
                adj("명암 차이", \.contrast, -100...100, info: "밝은 곳과 어두운 곳의 차이를 키워 또렷한 느낌을 줍니다.")
                adj("밝은 부분", \.highlights, -100...100, info: "하늘처럼 하얗게 날아간 부분을 되살리려면 왼쪽으로 옮기세요.")
                adj("그늘진 부분", \.shadows, -100...100, info: "그늘져서 잘 안 보이는 부분을 밝히려면 오른쪽으로 옮기세요.")
                if !simple {
                    adj("가장 밝은 점", \.whites, -100...100, info: "사진에서 가장 밝은 지점의 밝기를 정합니다.")
                    adj("가장 어두운 점", \.blacks, -100...100, info: "사진에서 가장 어두운 지점을 정합니다. 왼쪽으로 하면 묵직해집니다.")
                }
            }
            if !simple {
                PanelSection(title: "밝기 곡선", symbol: "point.topleft.down.to.point.bottomright.curvepath") {
                    ToneCurvePreview(settings: doc.develop).frame(height: 110)
                    adj("어두운 쪽", \.curveDarks, -100...100, info: "곡선의 아래쪽(어두운 톤)을 올리거나 내립니다.")
                    adj("가운데", \.curveMids, -100...100, info: "중간 밝기를 올리거나 내립니다.")
                    adj("밝은 쪽", \.curveLights, -100...100, info: "곡선의 위쪽(밝은 톤)을 올리거나 내립니다.")
                }
                PanelSection(title: "곡선 (RGB)", symbol: "scribble") {
                    CurveEditor(doc: doc)
                }
            }
        }
    }

    private var colorCards: some View {
        VStack(spacing: 12) {
            PanelSection(title: "색", symbol: "drop.halffull") {
                if doc.isRawFile { RawBadge(active: doc.rawStage != nil) }
                HStack {
                    Text("색 표현").font(.system(size: 12, weight: .medium))
                    Spacer()
                    Chip(title: "컬러", selected: !doc.develop.mono) { if doc.develop.mono { doc.nudge { $0.mono = false } } }
                    Chip(title: "흑백", selected: doc.develop.mono) { if !doc.develop.mono { doc.nudge { $0.mono = true } } }
                }
                adj("따뜻함", \.temperature, -100...100, gradient: [.blue, .white, .orange],
                    info: "왼쪽은 푸르고 시원하게, 오른쪽은 노랗고 따뜻하게.")
                if !simple {
                    adj("초록 ↔ 자홍", \.tint, -100...100, gradient: [.green, .white, .pink],
                        info: "형광등 아래서 찍어 초록빛·분홍빛이 돌 때 바로잡습니다.")
                }
                adj("생동감", \.vibrance, -100...100, info: "흐린 색을 자연스럽게 살립니다. 피부색은 과하지 않게 유지됩니다.")
                if !simple {
                    adj("진하기", \.saturation, -100...100, gradient: [.gray, .red, .orange, .yellow, .green, .blue, .purple],
                        info: "모든 색의 진하기를 똑같이 바꿉니다.")
                }
            }
            skinCard
            if !simple { bandCard }
            if !simple { gradeCard }
        }
    }

    /// Cinematic 3-way colour grading: tint shadows, midtones and highlights separately.
    private var gradeCard: some View {
        PanelSection(title: "컬러 그레이딩", symbol: "paintpalette.fill") {
            Text("그림자·중간 밝기·밝은 부분에 각각 색을 입혀 영화 같은 색감을 만듭니다.")
                .font(.system(size: 10.5)).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
            gradeZone("그림자", \.gradeShadowH, \.gradeShadowS, \.gradeShadowL)
            Divider().padding(.vertical, 1)
            gradeZone("중간 밝기", \.gradeMidH, \.gradeMidS, \.gradeMidL)
            Divider().padding(.vertical, 1)
            gradeZone("밝은 부분", \.gradeHighH, \.gradeHighS, \.gradeHighL)
            Divider().padding(.vertical, 1)
            adj("영역 혼합", \.gradeBlend, 0...100, format: "%.0f", info: "각 영역의 색이 번지는 정도입니다.")
        }
    }

    @ViewBuilder
    private func gradeZone(_ title: String, _ hue: WritableKeyPath<DevelopSettings, Double>,
                           _ sat: WritableKeyPath<DevelopSettings, Double>, _ lum: WritableKeyPath<DevelopSettings, Double>) -> some View {
        let h = doc.develop[keyPath: hue]
        HStack(spacing: 8) {
            Circle()
                .fill(Color(hue: h / 360, saturation: doc.develop[keyPath: sat] > 0 ? 0.85 : 0.0, brightness: 0.95))
                .frame(width: 16, height: 16)
                .overlay(Circle().stroke(Theme.border))
            Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.text2)
        }
        AdjustSlider(title: "색", value: binding(hue), range: 0...360, format: "%.0f°",
                     gradient: stride(from: 0.0, through: 1.0, by: 0.1).map { Color(hue: $0, saturation: 0.85, brightness: 0.95) },
                     onBegin: { doc.checkpoint() })
        adj("진하기", sat, 0...100, format: "%.0f", info: "이 영역에 색을 얼마나 진하게 입힐지 정합니다.")
        adj("밝기", lum, -100...100, info: "이 영역만 밝게(오른쪽) 또는 어둡게(왼쪽) 합니다.")
    }

    /// Portrait retouch that only affects skin-coloured areas.
    private var skinCard: some View {
        PanelSection(title: "피부톤", symbol: "person.crop.circle") {
            Text("사람 피부로 보이는 부분만 골라서 보정해요. 인물 사진에 쓰세요.")
                .font(.system(size: 10.5)).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
            adj("매끄럽게", \.skinSmooth, 0...100, format: "%.0f", info: "피부의 잡티·주름·질감을 부드럽게 합니다. 너무 높이면 인형처럼 보일 수 있어요.")
            adj("톤 고르게", \.skinEven, 0...100, format: "%.0f", info: "붉은 기와 얼룩덜룩함을 줄여 피부색을 고르게 만듭니다.")
            adj("따뜻하게", \.skinTone, -100...100, gradient: [.blue, .white, .orange],
                info: "피부를 더 혈색 좋고 따뜻하게(오른쪽) 또는 차갑게(왼쪽) 합니다.")
            adj("밝기", \.skinBright, -100...100, info: "피부만 밝게(오른쪽) 또는 어둡게(왼쪽) 합니다.")
        }
    }

    /// One colour at a time: pick a swatch, then shift its hue, strength and brightness.
    private var bandCard: some View {
        PanelSection(title: "색상별로", symbol: "paintpalette") {
            HStack(spacing: 0) {
                ForEach(HSLBand.allCases) { b in
                    let on = b.rawValue == band
                    let touched = doc.develop.hslHue[b.rawValue] != 0 || doc.develop.hslSat[b.rawValue] != 0 || doc.develop.hslLum[b.rawValue] != 0
                    Button { band = b.rawValue } label: {
                        Circle().fill(b.color)
                            .frame(width: on ? 24 : 18, height: on ? 24 : 18)
                            .overlay(Circle().stroke(Theme.surface, lineWidth: on ? 3 : 0))
                            .overlay(Circle().stroke(on ? Theme.accent : .clear, lineWidth: 2).padding(-2))
                            .overlay(alignment: .bottomTrailing) {
                                if touched && !on { Circle().fill(Theme.ink).frame(width: 5, height: 5) }
                            }
                            .frame(maxWidth: .infinity, minHeight: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(b.label)
                }
            }
            let b = HSLBand(rawValue: band) ?? .red
            Text("\(b.label) 계열").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.text2)
            AdjustSlider(title: "색 이동", value: bandBinding(\.hslHue), range: -100...100, gradient: hueGradient(b),
                         info: "이 색을 이웃한 색 쪽으로 옮깁니다.", showInfo: false, onBegin: { doc.checkpoint() })
            AdjustSlider(title: "진하기", value: bandBinding(\.hslSat), range: -100...100,
                         gradient: [Color(hue: hue(b), saturation: 0, brightness: 0.7), Color(hue: hue(b), saturation: 1, brightness: 0.95)],
                         info: "이 색만 더 진하게 또는 옅게 합니다.", onBegin: { doc.checkpoint() })
            AdjustSlider(title: "밝기", value: bandBinding(\.hslLum), range: -100...100,
                         gradient: [Color(hue: hue(b), saturation: 0.8, brightness: 0.25), Color(hue: hue(b), saturation: 0.4, brightness: 1)],
                         info: "이 색만 더 밝게 또는 어둡게 합니다.", onBegin: { doc.checkpoint() })
        }
    }

    private var textureCards: some View {
        PanelSection(title: "질감", symbol: "circle.hexagongrid") {
            adj("또렷함", \.clarity, -100...100, info: "윤곽과 질감을 또렷하게 합니다. 왼쪽은 부드러운 느낌.")
            adj("안개 걷기", \.dehaze, -100...100, info: "안개·먼지로 뿌연 느낌을 걷어냅니다.")
            if !simple {
                adj("날카롭게", \.sharpen, 0...150, format: "%.0f", info: "가는 디테일을 날카롭게 합니다.")
                adj("매끄럽게", \.noise, 0...100, format: "%.0f", info: "어두운 곳에서 찍어 생긴 자글자글한 점을 줄입니다.")
            }
        }
    }

    private var moodCards: some View {
        PanelSection(title: "분위기", symbol: "sparkles") {
            adj("가장자리 빛", \.vignette, -100...100, info: "사진 가장자리를 어둡게(왼쪽) 또는 밝게(오른쪽) 합니다.")
            adj("필름 입자", \.grain, 0...100, format: "%.0f", info: "필름 사진 같은 입자감을 더합니다.")
            adj("바랜 느낌", \.fade, 0...100, format: "%.0f", info: "검정을 살짝 띄워 오래된 사진 같은 느낌을 냅니다.")
        }
    }

    private var shapeCards: some View {
        VStack(spacing: 12) {
            PanelSection(title: "형태", symbol: "skew") {
                adj("수평 맞추기", \.straighten, -45...45, format: "%+.1f°", info: "기울어진 수평선을 바로 세웁니다.")
                HStack(spacing: 6) {
                    Button { doc.rotate(clockwise: false) } label: { Image(systemName: "rotate.left").frame(maxWidth: .infinity) }
                    Button { doc.rotate(clockwise: true) } label: { Image(systemName: "rotate.right").frame(maxWidth: .infinity) }
                    Button { doc.flip(horizontal: true) } label: { Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right").frame(maxWidth: .infinity) }
                    Button { doc.flip(horizontal: false) } label: { Image(systemName: "arrow.up.and.down.righttriangle.up.righttriangle.down").frame(maxWidth: .infinity) }
                }
                .controlSize(.small)
                Text("자르기는 '꾸미기'의 자르기 도구(C)를 쓰세요.")
                    .font(.system(size: 10.5)).foregroundStyle(Theme.text2)
            }
            if !simple {
                PanelSection(title: "렌즈 흔적 지우기", symbol: "camera.aperture") {
                    adj("둥글게 휜 선 펴기", \.distortion, -100...100,
                        info: "+ 는 바깥으로 볼록하게 휜 선을, − 는 안으로 오목하게 휜 선을 곧게 폅니다.")
                    adj("보라·초록 테두리", \.defringe, 0...100, format: "%.0f", info: "밝은 경계 주변의 보라·초록 테두리를 없앱니다.")
                    adj("빨강·청록 번짐", \.caRed, -100...100, gradient: [.cyan, .white, .red],
                        info: "사진 모서리 쪽 빨강·청록 색 번짐을 맞춥니다. 확대해서 보며 조절하세요.")
                    adj("파랑·노랑 번짐", \.caBlue, -100...100, gradient: [.yellow, .white, .blue],
                        info: "사진 모서리 쪽 파랑·노랑 색 번짐을 맞춥니다. 확대해서 보며 조절하세요.")
                }
            }
        }
    }

    // MARK: Local adjustments (masks)

    private var localCards: some View {
        VStack(spacing: 12) {
            PanelSection(title: "부분 보정", symbol: "circle.dashed") {
                Text("사진의 일부만 골라 밝기·색을 바꿉니다. 영역을 추가하고 아래에서 조절하세요. (바뀐 모습은 사진에 바로 반영됩니다.)")
                    .font(.system(size: 10.5)).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Button { addMask(.radial) } label: { Label("원형", systemImage: "circle.dashed").frame(maxWidth: .infinity) }
                    Button { addMask(.linear) } label: { Label("직선", systemImage: "line.diagonal").frame(maxWidth: .infinity) }
                    Button { addMask(.brush) } label: { Label("브러시", systemImage: "paintbrush.pointed").frame(maxWidth: .infinity) }
                }
                .controlSize(.small)
                .buttonStyle(.bordered)

                if doc.develop.masks.isEmpty {
                    Text("아직 추가된 영역이 없어요.").font(.system(size: 11)).foregroundStyle(Theme.text2)
                } else {
                    ForEach(doc.develop.masks) { m in maskRow(m) }
                }
            }
            if let id = state.activeMaskID, let m = doc.develop.masks.first(where: { $0.id == id }) {
                maskEditor(m)
            }
        }
    }

    private func maskIndex(_ m: LocalMask) -> Int { (doc.develop.masks.firstIndex { $0.id == m.id } ?? 0) + 1 }

    private func maskRow(_ m: LocalMask) -> some View {
        let on = state.activeMaskID == m.id
        return HStack(spacing: 8) {
            Button {
                if let i = doc.develop.masks.firstIndex(where: { $0.id == m.id }) {
                    doc.checkpoint(); doc.develop.masks[i].enabled.toggle()
                }
            } label: {
                Image(systemName: m.enabled ? "eye" : "eye.slash").foregroundStyle(m.enabled ? Theme.accent : Theme.text2)
            }
            .buttonStyle(.borderless)
            .help(m.enabled ? "이 영역 끄기" : "이 영역 켜기")

            Button { state.activeMaskID = on ? nil : m.id } label: {
                HStack(spacing: 6) {
                    Image(systemName: m.kind.symbol)
                    Text("\(m.kind.label) \(maskIndex(m))").font(.system(size: 12, weight: on ? .semibold : .regular))
                    Spacer()
                }
                .foregroundStyle(on ? Theme.accent : Theme.ink)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                if state.activeMaskID == m.id { state.activeMaskID = nil }
                doc.checkpoint(); doc.develop.masks.removeAll { $0.id == m.id }
            } label: { Image(systemName: "trash") }
            .buttonStyle(.borderless)
            .foregroundStyle(Theme.text2)
            .help("이 영역 삭제")
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func maskEditor(_ m: LocalMask) -> some View {
        PanelSection(title: "\(m.kind.label) \(maskIndex(m)) 조절", symbol: m.kind.symbol) {
            Toggle("영역 반전 (바깥쪽에 적용)", isOn: maskBind(m, \.inverted))
                .controlSize(.mini).font(.system(size: 11)).foregroundStyle(Theme.text2)
            switch m.kind {
            case .brush:
                Text("사진 위를 드래그해서 보정할 곳을 칠하세요.")
                    .font(.system(size: 10.5)).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Chip(title: "칠하기", selected: !state.maskPaintErase) { state.maskPaintErase = false }
                    Chip(title: "지우기", selected: state.maskPaintErase) { state.maskPaintErase = true }
                    Spacer()
                    Button("전체 지우기") {
                        if let i = doc.develop.masks.firstIndex(where: { $0.id == m.id }) {
                            doc.checkpoint(); doc.develop.masks[i].strokes = []
                        }
                    }
                    .controlSize(.small).disabled(m.strokes.isEmpty)
                }
                AdjustSlider(title: "브러시 크기", value: $state.maskBrushSize, range: 0.01...0.25, format: "%.2f")
                maskSlider(m, "가장자리 부드러움", \.feather, 0...1, format: "%.2f")
            case .radial:
                maskSlider(m, "위치 가로", \.cx, 0...1, format: "%.2f")
                maskSlider(m, "위치 세로", \.cy, 0...1, format: "%.2f")
                maskSlider(m, "크기", \.radius, 0.05...1.2, format: "%.2f")
                maskSlider(m, "가장자리 부드러움", \.feather, 0...1, format: "%.2f")
            case .linear:
                maskSlider(m, "위치 가로", \.cx, 0...1, format: "%.2f")
                maskSlider(m, "위치 세로", \.cy, 0...1, format: "%.2f")
                maskSlider(m, "각도", \.angle, -180...180, format: "%.0f°")
                maskSlider(m, "번짐 길이", \.length, 0.05...1, format: "%.2f")
            }
            Divider().padding(.vertical, 2)
            maskSlider(m, "밝기", \.adjust.exposure, -4...4, format: "%+.2f", gradient: nil)
            maskSlider(m, "명암", \.adjust.contrast, -100...100)
            maskSlider(m, "밝은 부분", \.adjust.highlights, -100...100)
            maskSlider(m, "그늘진 부분", \.adjust.shadows, -100...100)
            maskSlider(m, "따뜻함", \.adjust.temperature, -100...100, gradient: [.blue, .white, .orange])
            maskSlider(m, "진하기", \.adjust.saturation, -100...100)
            if !simple {
                maskSlider(m, "가장 밝은 점", \.adjust.whites, -100...100)
                maskSlider(m, "가장 어두운 점", \.adjust.blacks, -100...100)
                maskSlider(m, "색조", \.adjust.tint, -100...100, gradient: [.green, .white, .pink])
                maskSlider(m, "또렷함", \.adjust.clarity, -100...100)
            }
        }
    }

    private func maskBind<T>(_ m: LocalMask, _ kp: WritableKeyPath<LocalMask, T>) -> Binding<T> {
        Binding(
            get: { doc.develop.masks.first(where: { $0.id == m.id })?[keyPath: kp] ?? m[keyPath: kp] },
            set: { v in if let i = doc.develop.masks.firstIndex(where: { $0.id == m.id }) { doc.develop.masks[i][keyPath: kp] = v } }
        )
    }

    private func maskSlider(_ m: LocalMask, _ title: String, _ kp: WritableKeyPath<LocalMask, Double>,
                            _ range: ClosedRange<Double>, format: String = "%+.0f", gradient: [Color]? = nil) -> some View {
        AdjustSlider(title: title, value: maskBind(m, kp), range: range, format: format, gradient: gradient,
                     onBegin: { doc.checkpoint() })
    }

    private func addMask(_ kind: MaskKind) {
        doc.checkpoint()
        let m = LocalMask(kind: kind)
        doc.develop.masks.append(m)
        state.activeMaskID = m.id
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Button { doc.checkpoint(); doc.develop = DevelopSettings() } label: {
                Label("처음 상태로", systemImage: "arrow.counterclockwise")
            }
            .disabled(doc.develop.isDefault)
            Spacer()
            IconButton(symbol: "square.stack.3d.up", help: "이 보정을 보이는 사진 전체에 적용",
                       disabled: state.visiblePhotos.count < 2) { confirmBatch = true }
            IconButton(symbol: "doc.on.doc", help: "보정 값 복사 (⇧⌘C)") { state.copySettings() }
            IconButton(symbol: "doc.on.clipboard", help: "보정 값 붙여넣기 (⇧⌘V)", disabled: state.clipboard == nil) { state.pasteSettings() }
        }
        .controlSize(.small)
        .padding(.horizontal, 4)
        .confirmationDialog("이 보정을 지금 보이는 \(state.visiblePhotos.count)장에 모두 적용할까요?",
                            isPresented: $confirmBatch, titleVisibility: .visible) {
            Button("전체에 적용 (\(max(0, state.visiblePhotos.count - 1))장)") {
                let n = state.applyDevelopToVisible(from: doc)
                batchResult = "\(n)장에 보정을 적용했습니다."
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text("각 사진은 따로 되돌리기(⌘Z)할 수 있습니다.")
        }
        .overlay(alignment: .bottom) {
            if let batchResult {
                Text(batchResult).font(.system(size: 11)).foregroundStyle(Theme.text2)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(.regularMaterial))
                    .task { try? await Task.sleep(nanoseconds: 2_200_000_000); self.batchResult = nil }
            }
        }
    }

    // MARK: Helpers

    private func binding<T>(_ kp: WritableKeyPath<DevelopSettings, T>) -> Binding<T> {
        Binding(get: { doc.develop[keyPath: kp] }, set: { doc.develop[keyPath: kp] = $0 })
    }

    private func adj(_ title: String, _ kp: WritableKeyPath<DevelopSettings, Double>, _ range: ClosedRange<Double>,
                     format: String = "%+.0f", gradient: [Color]? = nil, info: String) -> some View {
        AdjustSlider(title: title, value: binding(kp), range: range, format: format, gradient: gradient,
                     info: info, showInfo: simple, onBegin: { doc.checkpoint() })
    }

    private func bandBinding(_ kp: WritableKeyPath<DevelopSettings, [Double]>) -> Binding<Double> {
        let i = band
        return Binding(get: { doc.develop[keyPath: kp][i] }, set: { doc.develop[keyPath: kp][i] = $0 })
    }

    private func hue(_ b: HSLBand) -> Double {
        [0.0, 30, 60, 120, 180, 240, 270, 300][b.rawValue] / 360
    }

    private func hueGradient(_ b: HSLBand) -> [Color] {
        let h = hue(b) * 360
        let a = (h - 30 + 360).truncatingRemainder(dividingBy: 360) / 360
        let c = (h + 30).truncatingRemainder(dividingBy: 360) / 360
        return [Color(hue: a, saturation: 0.8, brightness: 0.9), Color(hue: h / 360, saturation: 0.8, brightness: 0.9),
                Color(hue: c, saturation: 0.8, brightness: 0.9)]
    }
}

/// Visualises the parametric tone curve the sliders produce.
struct ToneCurvePreview: View {
    let settings: DevelopSettings
    var body: some View {
        Canvas { ctx, size in
            var grid = Path()
            for i in 1...3 {
                let x = size.width * CGFloat(i) / 4, y = size.height * CGFloat(i) / 4
                grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: size.height))
                grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: size.width, y: y))
            }
            ctx.stroke(grid, with: .color(.gray.opacity(0.18)), lineWidth: 1)
            var diag = Path()
            diag.move(to: CGPoint(x: 0, y: size.height)); diag.addLine(to: CGPoint(x: size.width, y: 0))
            ctx.stroke(diag, with: .color(.gray.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))

            let s = settings
            let ys: [Double] = [
                s.blacks / 100 * 0.12,
                0.25 + s.curveDarks / 100 * 0.15 + min(0, s.shadows) / 100 * 0.12 + s.blacks / 100 * 0.04,
                0.5 + s.curveMids / 100 * 0.15,
                0.75 + s.curveLights / 100 * 0.15 + max(0, s.highlights) / 100 * 0.1 + s.whites / 100 * 0.04,
                min(1, 1 + s.whites / 100 * 0.12),
            ]
            var curve = Path()
            for step in 0...64 {
                let t = Double(step) / 64
                let seg = min(3, Int(t * 4))
                let local = t * 4 - Double(seg)
                let p0 = ys[max(0, seg - 1)], p1 = ys[seg], p2 = ys[seg + 1], p3 = ys[min(4, seg + 2)]
                let l2: Double = local * local
                let l3: Double = l2 * local
                let c1: Double = p2 - p0
                let c2: Double = 2 * p0 - 5 * p1 + 4 * p2 - p3
                let c3: Double = 3 * p1 - 3 * p2 + p3 - p0
                let v: Double = 0.5 * (2 * p1 + c1 * local + c2 * l2 + c3 * l3)
                let pt = CGPoint(x: t * size.width, y: size.height - CGFloat(min(1, max(0, v))) * size.height)
                if step == 0 { curve.move(to: pt) } else { curve.addLine(to: pt) }
            }
            ctx.stroke(curve, with: .color(Theme.accent), lineWidth: 2)
        }
        .background(Theme.sunken)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

/// Tells the user whether exposure / white balance are being developed from the RAW data.
private struct RawBadge: View {
    let active: Bool
    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            Text("RAW")
                .font(.system(size: 9, weight: .heavy, design: .rounded))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Capsule().fill(active ? Theme.accent : Color.gray))
                .foregroundStyle(.white)
            Text(active
                 ? "밝기·따뜻함·초록↔자홍을 RAW 원본 데이터에서 계산해요. 날아간 밝은 부분도 더 잘 살아나요."
                 : "바탕 레이어를 직접 고쳐서 일반 사진처럼 보정하고 있어요. 실행 취소하면 RAW 보정으로 돌아가요.")
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.text2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .help(active ? "RAW 원본으로 보정 중" : "바탕 레이어가 수정되어 RAW 보정이 꺼졌습니다")
    }
}
