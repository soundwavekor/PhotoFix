import SwiftUI

struct EditModuleView: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        if let doc = state.current {
            EditWorkspace(doc: doc).id(doc.id)
        } else {
            EmptyStateView()
        }
    }
}

private struct EditWorkspace: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var doc: PhotoDocument

    var body: some View {
        HStack(spacing: 12) {
            PhotoStage(doc: doc, editing: true) {
                VStack(spacing: 8) {
                    if doc.isBusy {
                        Label("흠집을 지우는 중…", systemImage: "bandage")
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(Capsule().fill(.regularMaterial))
                            .padding(.top, 56)
                    }
                    Spacer()
                    Text("\(state.tool.name) · \(state.tool.hint)")
                        .font(.system(size: 11))
                        .lineLimit(1)
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .background(Capsule().fill(.regularMaterial))
                        .padding(.horizontal, 20)
                    ToolPill()
                }
                .padding(.bottom, 12)
            }
            ScrollView {
                VStack(spacing: 12) {
                    ToolOptions(doc: doc)
                    LayersPanel(doc: doc)
                    PanelSection(title: "밝기 분포", symbol: "chart.bar", expanded: false) {
                        HistogramView(histogram: doc.histogram).frame(height: 80)
                    }
                }
                .padding(.bottom, 8)
            }
            .scrollIndicators(.never)
            .frame(width: 300)
        }
        .padding(.horizontal, 16)
    }
}

/// Floating horizontal tool tray that sits on the photo.
private struct ToolPill: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Tool.allCases) { t in
                let on = state.tool == t
                Button { state.tool = t } label: {
                    Image(systemName: t.symbol)
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 36, height: 36)
                        .foregroundStyle(on ? Theme.onAccent : Theme.ink)
                        .background(Circle().fill(on ? Theme.accent : Color.clear))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(t.label + "\n" + t.hint)
            }
            Divider().frame(height: 22).padding(.horizontal, 4)
            ColorPicker("", selection: $state.brushColor, supportsOpacity: false)
                .labelsHidden()
                .help("브러시·글자 색")
                .padding(.trailing, 4)
        }
        .padding(5)
        .background(Capsule().fill(Theme.surface))
        .overlay(Capsule().stroke(Theme.border))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
    }
}

private struct ToolOptions: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var doc: PhotoDocument

    var body: some View {
        PanelSection(title: state.tool.label, symbol: state.tool.symbol) {
            switch state.tool {
            case .heal:
                AdjustSlider(title: "브러시 크기", value: $state.brushSize, range: 2...400, format: "%.0f px", defaultValue: 30,
                             info: "지울 흠집보다 조금 크게 맞추세요.", showInfo: true)
                hint("① 사진을 확대(⌘+)해서 잡티를 잘 보이게 합니다.\n② 흠집 위를 칠합니다. 전선처럼 긴 것은 따라서 쭉 그으세요.\n③ 손을 떼면 자동으로 지워집니다. 마음에 안 들면 ⌘Z.")
                hint("선택한 레이어(\(doc.selectedIndex.map { doc.layers[$0].name } ?? "-"))에서 작업합니다.")
            case .brush, .eraser:
                AdjustSlider(title: "크기", value: $state.brushSize, range: 1...800, format: "%.0f px", defaultValue: 30)
                AdjustSlider(title: "불투명도", value: $state.brushOpacity, range: 0.05...1, format: "%.2f", defaultValue: 1)
                if state.tool == .brush {
                    ColorPicker("색상", selection: $state.brushColor, supportsOpacity: false).font(.system(size: 11))
                }
                hint("[ / ] 키로 브러시 크기 조절. 선택한 레이어에 그려집니다.")
            case .move:
                hint("드래그해서 선택한 레이어를 이동합니다.")
            case .hand:
                hint("드래그해서 화면을 이동합니다. ⌘+ / ⌘- 로 확대·축소.")
            case .text:
                ColorPicker("글자 색", selection: $state.brushColor, supportsOpacity: false).font(.system(size: 11))
                hint("캔버스를 클릭하면 그 위치에 새 텍스트 레이어를 만듭니다.")
            case .eyedropper:
                HStack {
                    RoundedRectangle(cornerRadius: 4).fill(state.brushColor).frame(width: 30, height: 20)
                    hint("이미지를 클릭해 색을 추출합니다.")
                }
            case .crop:
                CropRatioBar(doc: doc)
                if let r = state.cropRect {
                    Text("\(Int(r.width)) × \(Int(r.height)) px").font(.system(size: 11).monospacedDigit())
                }
                HStack {
                    Button("자르기 적용 (↩)") {
                        if let r = state.cropRect { doc.crop(to: r); state.cropRect = nil }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(state.cropRect == nil)
                    Button("취소") { state.cropRect = nil }
                }
                .controlSize(.small)
                hint("비율을 고르거나 자유롭게 드래그해 자를 영역을 정합니다. 모든 레이어가 잘립니다.")
            }
        }
    }

    private func hint(_ s: String) -> some View {
        Text(s).font(.system(size: 10)).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
    }
}

private struct LayersPanel: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var doc: PhotoDocument
    @State private var renaming: UUID?
    @State private var renameText = ""

    var body: some View {
        PanelSection(title: "레이어", symbol: "square.3.layers.3d") {
            if let i = doc.selectedIndex {
                let id = doc.layers[i].id
                HStack {
                    Text("혼합").font(.system(size: 11)).foregroundStyle(Theme.text2)
                    Picker("", selection: Binding(get: { doc.layers[i].blend }, set: { v in
                        doc.checkpoint(); doc.updateLayer(id) { $0.blend = v }
                    })) {
                        ForEach(BlendMode.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                }
                AdjustSlider(title: "불투명도",
                             value: Binding(get: { doc.layers[i].opacity * 100 }, set: { v in doc.updateLayer(id) { $0.opacity = v / 100 } }),
                             range: 0...100, format: "%.0f%%", defaultValue: 100, onBegin: { doc.checkpoint() })
            }

            VStack(spacing: 2) {
                ForEach(doc.layers.reversed()) { layer in
                    row(layer)
                }
            }

            HStack(spacing: 0) {
                IconButton(symbol: "plus.square", help: "새 레이어 (⇧⌘N)") { doc.addLayer() }
                IconButton(symbol: "photo.badge.plus", help: "이미지를 레이어로 가져오기") { state.importAsLayer() }
                IconButton(symbol: "plus.square.on.square", help: "레이어 복제 (⌘J)") { doc.duplicateLayer() }
                IconButton(symbol: "arrow.up", help: "위로") { doc.moveLayer(up: true) }
                IconButton(symbol: "arrow.down", help: "아래로") { doc.moveLayer(up: false) }
                IconButton(symbol: "square.stack.3d.down.right", help: "아래 레이어와 병합 (⌘E)") { doc.mergeDown() }
                Spacer()
                IconButton(symbol: "trash", help: "레이어 삭제", disabled: doc.layers.count <= 1) { doc.deleteLayer() }
            }
        }
    }

    private func row(_ layer: Layer) -> some View {
        let selected = layer.id == doc.selectedLayerID
        return HStack(spacing: 8) {
            Button {
                doc.checkpoint()
                doc.updateLayer(layer.id) { $0.visible.toggle() }
            } label: {
                Image(systemName: layer.visible ? "eye" : "eye.slash")
                    .font(.system(size: 11))
                    .foregroundStyle(layer.visible ? Theme.ink : Theme.text2)
                    .frame(width: 18)
            }
            .buttonStyle(.plain)

            ZStack {
                CheckerView()
                if let t = layer.thumb { Image(decorative: t, scale: 1).resizable().scaledToFit() }
            }
            .frame(width: 44, height: 33)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Theme.border))

            if renaming == layer.id {
                TextField("", text: $renameText, onCommit: {
                    let name = renameText
                    doc.updateLayer(layer.id) { $0.name = name }
                    renaming = nil
                })
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(layer.name).font(.system(size: 11)).lineLimit(1)
                    if layer.blend != .normal || layer.opacity < 1 {
                        Text("\(layer.blend.label) · \(Int(layer.opacity * 100))%")
                            .font(.system(size: 9)).foregroundStyle(Theme.text2)
                    }
                }
            }
            Spacer()
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(selected ? Theme.accentSoft : Theme.fill))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(selected ? Theme.accent : .clear, lineWidth: 1.5))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { renameText = layer.name; renaming = layer.id }
        .onTapGesture { doc.selectedLayerID = layer.id }
        .contextMenu {
            Button("이름 바꾸기") { renameText = layer.name; renaming = layer.id }
            Button("복제") { doc.selectedLayerID = layer.id; doc.duplicateLayer() }
            Button("아래 레이어와 병합") { doc.selectedLayerID = layer.id; doc.mergeDown() }
            Button("이미지 병합") { doc.flatten() }
            Divider()
            Button("삭제", role: .destructive) { doc.selectedLayerID = layer.id; doc.deleteLayer() }
        }
    }
}

/// Aspect-ratio presets for the crop tool.
private struct CropRatioBar: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var doc: PhotoDocument

    // label, width÷height (0 = free, -1 = original image ratio)
    private let ratios: [(String, Double)] = [
        ("자유", 0), ("원본", -1), ("1:1", 1), ("4:5", 0.8), ("5:4", 1.25),
        ("3:2", 1.5), ("2:3", 2.0 / 3), ("16:9", 16.0 / 9), ("9:16", 9.0 / 16),
    ]

    private func resolved(_ r: Double) -> Double {
        if r == -1 { return doc.canvasSize.height > 0 ? doc.canvasSize.width / doc.canvasSize.height : 1 }
        return r
    }

    private func isSelected(_ r: Double) -> Bool {
        if r == 0 { return state.cropAspect == 0 }
        return abs(state.cropAspect - resolved(r)) < 1e-4
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text("비율").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.text2)
                Spacer()
                Button {
                    if state.cropAspect > 0 { state.applyCropAspect(1 / state.cropAspect) }
                } label: { Image(systemName: "arrow.left.arrow.right") }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .disabled(state.cropAspect == 0)
                .help("가로·세로 비율 뒤집기")
            }
            ScrollView(.horizontal) {
                HStack(spacing: 5) {
                    ForEach(ratios, id: \.0) { item in
                        Chip(title: item.0, selected: isSelected(item.1)) {
                            state.applyCropAspect(item.1 == 0 ? 0 : resolved(item.1))
                        }
                    }
                }
            }
            .scrollIndicators(.never)
        }
    }
}
