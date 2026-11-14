import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct MainView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(spacing: 0) {
            TopBar()
            Group {
                switch state.module {
                case .library: LibraryView()
                case .develop: DevelopModuleView()
                case .edit: EditModuleView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Dock()
        }
        .background(Theme.bg)
        .foregroundStyle(Theme.ink)
        .onDrop(of: [.fileURL], isTargeted: nil) { state.handleDrop($0) }
        .sheet(isPresented: $state.showExport) { ExportSheet().environmentObject(state) }
        .sheet(isPresented: $state.showNewCanvas) { NewCanvasSheet().environmentObject(state) }
        .sheet(item: $state.pendingFilter) { k in FilterSheet(kind: k).environmentObject(state) }
        .sheet(item: $state.pendingText) { r in TextSheet(request: r).environmentObject(state) }
        .sheet(isPresented: $state.showWelcome, onDismiss: {
            UserDefaults.standard.set(true, forKey: "didShowWelcome")
        }) { WelcomeSheet().environmentObject(state) }
    }
}

/// First-launch guide: the whole workflow on one screen.
struct WelcomeSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    private let steps: [(String, String, String)] = [
        ("tray.and.arrow.down", "사진 올려놓기", "위쪽 '가져오기'를 누르거나, 사진·폴더를 창에 끌어다 놓으세요."),
        (Module.library.symbol, "고르기", "아래쪽 도크에서 '고르기'를 누르세요. 마음에 드는 사진에 별점이나 하트를 주고, 더블 클릭하면 바로 다듬기로 넘어갑니다."),
        (Module.develop.symbol, "다듬기", "오른쪽 카드에서 빛·색·질감 중 하나를 골라 조절하세요. '스타일'을 누르면 분위기를 한 번에 바꿀 수 있어요. 원본은 그대로 안전합니다."),
        (Module.edit.symbol, "꾸미기", "사진 아래 도구 막대에서 '흠집 지우기'를 고르고 잡티·먼지·전선을 칠하면 자연스럽게 사라집니다. 글자 넣기와 자르기도 여기서 해요."),
        ("square.and.arrow.up", "저장하기", "완성되면 오른쪽 위 '저장하기'를 눌러 JPEG 등의 파일로 저장하세요."),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text("PhotoFix 작업대에 오신 걸 환영해요").font(.title2.weight(.bold))
                    Text("사진 보정이 처음이어도 괜찮아요. 이 순서대로만 따라 하세요.").foregroundStyle(Theme.text2)
                }
            }
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(steps.enumerated()), id: \.offset) { idx, step in
                    HStack(alignment: .top, spacing: 12) {
                        ZStack {
                            Circle().fill(Theme.accentSoft).frame(width: 32, height: 32)
                            Image(systemName: step.0).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.accent)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(idx + 1). \(step.1)").font(.system(size: 13, weight: .semibold))
                            Text(step.2).font(.system(size: 12)).foregroundStyle(Theme.text2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            Text("실수해도 걱정 마세요. ⌘Z(실행 취소)로 언제든 되돌릴 수 있어요. 이 안내는 '도움말' 메뉴에서 다시 볼 수 있어요.")
                .font(.system(size: 11)).foregroundStyle(Theme.text2)
            HStack {
                Spacer()
                Button("나중에") { dismiss() }
                Button("사진 가져오기") {
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { state.importPanel() }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(26)
        .frame(width: 560)
        .background(Theme.bg)
    }
}

// MARK: - Top bar

struct TopBar: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                ZStack {
                    Circle().fill(Theme.accent).frame(width: 22, height: 22)
                    Circle().stroke(Theme.onAccent, lineWidth: 2).frame(width: 10, height: 10)
                }
                Text("PhotoFix").font(.system(size: 15, weight: .heavy, design: .rounded))
                if let doc = state.current, state.module != .library {
                    Text("·").foregroundStyle(Theme.text2)
                    Text(doc.name).font(.system(size: 12)).foregroundStyle(Theme.text2).lineLimit(1).truncationMode(.middle)
                }
            }

            Spacer()

            if let doc = state.current { UndoButtons(doc: doc) }
            Button { state.importPanel() } label: { Label("가져오기", systemImage: "tray.and.arrow.down") }
                .buttonStyle(.bordered)
            Button { state.showNewCanvas = true } label: { Label("빈 캔버스", systemImage: "square.dashed") }
                .buttonStyle(.bordered)
            Button { state.showExport = true } label: { Label("저장하기", systemImage: "square.and.arrow.up") }
                .buttonStyle(.borderedProminent)
                .disabled(state.photos.isEmpty)
                .help("보정한 사진을 JPEG·PNG 등의 파일로 저장합니다")
            IconButton(symbol: "questionmark.circle", help: "사용 안내 보기") { state.showWelcome = true }
        }
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

private struct UndoButtons: View {
    @ObservedObject var doc: PhotoDocument
    var body: some View {
        HStack(spacing: 0) {
            IconButton(symbol: "arrow.uturn.backward", help: "실행 취소 (⌘Z)", disabled: !doc.canUndo) { doc.undo() }
            IconButton(symbol: "arrow.uturn.forward", help: "다시 실행 (⇧⌘Z)", disabled: !doc.canRedo) { doc.redo() }
        }
        .background(Capsule().fill(Theme.fill))
    }
}

// MARK: - Dock (filmstrip + mode switcher)

struct Dock: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(spacing: 8) {
            if state.module != .library && !state.photos.isEmpty {
                Filmstrip().frame(height: 58)
            }
            HStack(spacing: 4) {
                ForEach(Array(Module.allCases.enumerated()), id: \.element) { idx, m in
                    let on = state.module == m
                    Button { withAnimation(.snappy(duration: 0.2)) { state.module = m } } label: {
                        HStack(spacing: 8) {
                            Image(systemName: m.symbol).font(.system(size: 15, weight: .semibold))
                            VStack(alignment: .leading, spacing: 0) {
                                Text(m.label).font(.system(size: 13, weight: .semibold))
                                Text(m.caption).font(.system(size: 9.5)).opacity(0.8)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .foregroundStyle(on ? Theme.onAccent : Theme.ink)
                        .background(Capsule().fill(on ? Theme.accent : Color.clear))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("⌘\(idx + 1)")
                }
            }
            .padding(4)
            .background(Capsule().fill(Theme.surface))
            .overlay(Capsule().stroke(Theme.border))
            .shadow(color: .black.opacity(0.08), radius: 12, y: 3)
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 12)
    }
}

// MARK: - 고르기 (library)

struct LibraryView: View {
    @EnvironmentObject var state: AppState
    @FocusState private var focused: Bool

    var body: some View {
        if state.photos.isEmpty {
            EmptyStateView()
        } else {
            HStack(alignment: .top, spacing: 12) {
                VStack(spacing: 10) {
                    LibraryToolbar()
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: state.thumbSize), spacing: 14)], spacing: 14) {
                            ForEach(state.visiblePhotos) { doc in
                                LibraryCell(doc: doc, selected: doc.id == state.currentID, size: state.thumbSize)
                                    .gesture(TapGesture(count: 2).onEnded { state.open(doc, in: .develop) }
                                        .exclusively(before: TapGesture().onEnded { state.select(doc); focused = true }))
                                    .contextMenu {
                                        Button("다듬기에서 열기") { state.open(doc, in: .develop) }
                                        Button("꾸미기에서 열기") { state.open(doc, in: .edit) }
                                        if let url = doc.url {
                                            Button("Finder에서 보기") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                                        }
                                        Divider()
                                        Button("작업대에서 빼기") { state.remove(doc) }
                                    }
                            }
                        }
                        .padding(4)
                    }
                }
                LibraryInspector().frame(width: 290)
            }
            .padding(.horizontal, 16)
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onAppear { focused = true }
            .onKeyPress(phases: .down) { press in handleKey(press) }
        }
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        guard let doc = state.current else { return .ignored }
        switch press.key {
        case .leftArrow: state.step(-1); return .handled
        case .rightArrow: state.step(1); return .handled
        case .return: state.open(doc, in: .develop); return .handled
        case .delete, .deleteForward: state.remove(doc); return .handled
        default: break
        }
        guard let c = press.characters.first else { return .ignored }
        if let n = c.wholeNumberValue, (0...5).contains(n) { state.setRating(doc, n); return .handled }
        switch c {
        case "f": state.setFlag(doc, doc.flag == 1 ? 0 : 1)
        case "x": state.setFlag(doc, doc.flag == -1 ? 0 : -1)
        default: return .ignored
        }
        return .handled
    }
}

private struct LibraryToolbar: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        HStack(spacing: 8) {
            Text("사진 \(state.visiblePhotos.count)장")
                .font(.system(size: 15, weight: .bold, design: .rounded))
            if state.visiblePhotos.count != state.photos.count {
                Text("/ 전체 \(state.photos.count)장").font(.system(size: 12)).foregroundStyle(Theme.text2)
            }
            Spacer()
            Chip(title: "모두", selected: state.flagFilter == 0) { state.flagFilter = 0 }
            Chip(title: "하트만", symbol: "heart.fill", selected: state.flagFilter == 1) { state.flagFilter = 1 }
            Chip(title: "제외 숨기기", symbol: "eye.slash", selected: state.flagFilter == -1) { state.flagFilter = -1 }
            Menu {
                Button("별점 상관없이") { state.minRating = 0 }
                ForEach(1...5, id: \.self) { n in Button(String(repeating: "★", count: n) + " 이상") { state.minRating = n } }
            } label: {
                Label(state.minRating == 0 ? "별점" : "★\(state.minRating)+", systemImage: "star")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            Image(systemName: "square.grid.3x3").font(.system(size: 10)).foregroundStyle(Theme.text2)
            PillSlider(value: Binding(get: { Double(state.thumbSize) }, set: { state.thumbSize = CGFloat($0) }),
                       range: 110...340, origin: 110).frame(width: 100)
            Image(systemName: "square.grid.2x2").font(.system(size: 13)).foregroundStyle(Theme.text2)
        }
        .controlSize(.small)
        .padding(.horizontal, 4)
    }
}

private struct LibraryCell: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var doc: PhotoDocument
    let selected: Bool
    let size: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                ZStack {
                    Theme.sunken
                    if let t = doc.thumbnail {
                        Image(decorative: t, scale: 1).resizable().scaledToFill()
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(height: size * 0.72)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                HStack(spacing: 4) {
                    if doc.flag == 1 { badge("heart.fill", Theme.accent) }
                    if doc.flag == -1 { badge("eye.slash", Color.gray) }
                    if doc.isRawFile || (doc.url.map(RawSource.isRaw) ?? false) { textBadge("RAW") }
                    if !doc.develop.isDefault { badge("dial.medium", Theme.ink.opacity(0.7)) }
                }
                .padding(7)
            }
            HStack {
                Text(doc.name).font(.system(size: 10.5)).lineLimit(1).truncationMode(.middle).foregroundStyle(Theme.text2)
                Spacer(minLength: 4)
                StarRating(rating: doc.rating, size: 9) { state.setRating(doc, $0) }
            }
            .padding(.horizontal, 2)
        }
        .padding(7)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(selected ? Theme.accentSoft : Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(selected ? Theme.accent : Theme.border, lineWidth: selected ? 2 : 1))
        .shadow(color: .black.opacity(selected ? 0.1 : 0.04), radius: 6, y: 2)
        .opacity(doc.flag == -1 ? 0.45 : 1)
        .contentShape(Rectangle())
    }

    private func badge(_ symbol: String, _ color: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(Circle().fill(color))
    }

    private func textBadge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 8.5, weight: .heavy, design: .rounded))
            .foregroundStyle(.white)
            .padding(.horizontal, 6).frame(height: 20)
            .background(Capsule().fill(Color.black.opacity(0.55)))
    }
}

private struct LibraryInspector: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        ScrollView {
            if let doc = state.current {
                InspectorContent(doc: doc)
            } else {
                Text("고른 사진이 없어요").foregroundStyle(Theme.text2).padding(30).frame(maxWidth: .infinity).card()
            }
        }
        .scrollIndicators(.never)
    }
}

private struct InspectorContent: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var doc: PhotoDocument

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                if let t = doc.thumbnail {
                    Image(decorative: t, scale: 1).resizable().scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .frame(maxWidth: .infinity)
                }
                Text(doc.name).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                HStack {
                    StarRating(rating: doc.rating, size: 15) { state.setRating(doc, $0) }
                    Spacer()
                    Chip(title: "하트", symbol: doc.flag == 1 ? "heart.fill" : "heart", selected: doc.flag == 1) {
                        state.setFlag(doc, doc.flag == 1 ? 0 : 1)
                    }
                    .help("하트 (F)")
                    Chip(title: "제외", symbol: "eye.slash", selected: doc.flag == -1) {
                        state.setFlag(doc, doc.flag == -1 ? 0 : -1)
                    }
                    .help("제외 (X)")
                }
            }
            .card()

            PanelSection(title: "사진 정보", symbol: "info.circle") {
                if doc.info.isEmpty {
                    Text("정보 없음").font(.system(size: 11)).foregroundStyle(Theme.text2)
                }
                ForEach(Array(doc.info.enumerated()), id: \.offset) { pair in
                    let item = pair.element
                    HStack(alignment: .top) {
                        Text(item.0).font(.system(size: 11)).foregroundStyle(Theme.text2).frame(width: 70, alignment: .leading)
                        Text(item.1).font(.system(size: 11)).textSelection(.enabled)
                    }
                }
            }

            PanelSection(title: "바로 하기", symbol: "bolt") {
                Button { state.open(doc, in: .develop) } label: { Label("다듬기에서 열기", systemImage: Module.develop.symbol).frame(maxWidth: .infinity) }
                Button { state.open(doc, in: .edit) } label: { Label("꾸미기에서 열기", systemImage: Module.edit.symbol).frame(maxWidth: .infinity) }
                Button { state.copySettings() } label: { Label("보정 값 복사", systemImage: "doc.on.doc").frame(maxWidth: .infinity) }
                Button { state.pasteSettings(to: state.visiblePhotos) } label: {
                    Label("보이는 모든 사진에 붙여넣기", systemImage: "doc.on.clipboard").frame(maxWidth: .infinity)
                }
                .disabled(state.clipboard == nil)
                Button(role: .destructive) { state.remove(doc) } label: {
                    Label("작업대에서 빼기", systemImage: "trash").frame(maxWidth: .infinity)
                }
            }
            .controlSize(.small)

            Text("단축키: 0–5 별점 · F 하트 · X 제외 · ←/→ 이동 · Return 다듬기")
                .font(.system(size: 10))
                .foregroundStyle(Theme.text2)
                .padding(.horizontal, 4)
        }
        .padding(.bottom, 8)
    }
}
