import SwiftUI
import AppKit

struct CanvasLayout {
    let rect: CGRect
    let scale: CGFloat
    let fit: CGFloat
    func toImage(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - rect.minX) / scale, y: (p.y - rect.minY) / scale) }
    func toView(_ p: CGPoint) -> CGPoint { CGPoint(x: rect.minX + p.x * scale, y: rect.minY + p.y * scale) }
    func toViewRect(_ r: CGRect) -> CGRect {
        CGRect(x: rect.minX + r.minX * scale, y: rect.minY + r.minY * scale, width: r.width * scale, height: r.height * scale)
    }
}

/// The zoomable image viewport. In edit mode it also handles painting tools.
struct CanvasView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var doc: PhotoDocument
    let editing: Bool

    @State private var stroke: [CGPoint] = []
    @State private var pendingStroke: [CGPoint] = []
    @State private var panOrigin: CGSize?
    @State private var hover: CGPoint?
    @FocusState private var focused: Bool

    private var activeTool: Tool { editing ? state.tool : .hand }

    var body: some View {
        GeometryReader { geo in
            let lay = layout(geo.size)
            ZStack(alignment: .topLeading) {
                Theme.canvas
                if let img = doc.preview, doc.canvasSize.width > 0 {
                    CheckerView()
                        .frame(width: lay.rect.width, height: lay.rect.height)
                        .position(x: lay.rect.midX, y: lay.rect.midY)
                    Image(decorative: img, scale: 1)
                        .resizable()
                        .interpolation(lay.scale / doc.previewScale > 2.5 ? .none : .high)
                        .frame(width: lay.rect.width, height: lay.rect.height)
                        .position(x: lay.rect.midX, y: lay.rect.midY)
                        .shadow(color: .black.opacity(0.25), radius: 14, y: 4)
                    strokeOverlay(lay)
                    if editing, state.tool == .crop, let r = state.cropRect {
                        CropOverlay(rect: lay.toViewRect(r), bounds: CGRect(origin: .zero, size: geo.size))
                    }
                    brushCursor(lay)
                } else if doc.loadFailed {
                    Text("이미지를 열 수 없습니다").foregroundStyle(Theme.text2)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProgressView("불러오는 중…").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if doc.showBefore {
                    Text("원본")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .foregroundStyle(.white)
                        .background(Theme.accent)
                        .clipShape(Capsule())
                        .padding(.horizontal, 14).padding(.top, 54)
                }
            }
            .contentShape(Rectangle())
            .gesture(dragGesture(lay))
            .onContinuousHover { phase in
                if case .active(let p) = phase { hover = p } else { hover = nil }
            }
            .onAppear { state.fitScale = lay.fit * doc.previewScale > 0 ? lay.fit : 1 }
            .onChange(of: geo.size) { _, s in state.fitScale = layout(s).fit }
            .onChange(of: doc.canvasSize) { _, _ in state.fitScale = layout(geo.size).fit }
        }
        .clipped()
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(phases: .down) { handleKey($0) }
        .onChange(of: doc.preview) { _, _ in pendingStroke = [] }
    }

    private func layout(_ size: CGSize) -> CanvasLayout {
        let iw = max(doc.canvasSize.width, 1), ih = max(doc.canvasSize.height, 1)
        let fit = max(0.0001, min((size.width - 40) / iw, (size.height - 40) / ih))
        let scale = fit * state.zoom
        let w = iw * scale, h = ih * scale
        let rect = CGRect(x: (size.width - w) / 2 + state.pan.width, y: (size.height - h) / 2 + state.pan.height, width: w, height: h)
        return CanvasLayout(rect: rect, scale: scale, fit: fit)
    }

    @ViewBuilder
    private func strokeOverlay(_ lay: CanvasLayout) -> some View {
        let pts = stroke.isEmpty ? pendingStroke : stroke
        if !pts.isEmpty {
            let width = state.brushSize * lay.scale
            let color: Color = state.tool == .eraser ? Color.white.opacity(0.35)
                : state.tool == .heal ? Color(red: 1, green: 0.25, blue: 0.3).opacity(0.45)
                : state.brushColor.opacity(state.brushOpacity)
            if pts.count == 1 {
                let p = lay.toView(pts[0])
                Circle().fill(color).frame(width: width, height: width).position(p).allowsHitTesting(false)
            } else {
                Path { path in path.addLines(pts.map { lay.toView($0) }) }
                    .stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
                    .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private func brushCursor(_ lay: CanvasLayout) -> some View {
        if editing, let hover, state.tool.usesBrush {
            let d = max(4, state.brushSize * lay.scale)
            Circle()
                .stroke(Color.white.opacity(0.9), lineWidth: 1)
                .overlay(Circle().stroke(Color.black.opacity(0.6), lineWidth: 1).padding(1))
                .frame(width: d, height: d)
                .position(hover)
                .allowsHitTesting(false)
        }
    }

    private func dragGesture(_ lay: CanvasLayout) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                focused = true
                hover = v.location
                switch activeTool {
                case .hand:
                    if panOrigin == nil { panOrigin = state.pan }
                    state.pan = (panOrigin ?? .zero) + v.translation
                case .brush, .eraser, .heal:
                    let p = lay.toImage(v.location)
                    if let last = stroke.last, hypot(last.x - p.x, last.y - p.y) < 0.5 { return }
                    stroke.append(p)
                case .move:
                    guard doc.selectedIndex != nil else { return }
                    doc.moveOffset = CGSize(width: v.translation.width / lay.scale, height: v.translation.height / lay.scale)
                    doc.scheduleRender()
                case .crop:
                    let a = lay.toImage(v.startLocation), b = lay.toImage(v.location)
                    let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
                    state.cropRect = r.intersection(CGRect(origin: .zero, size: doc.canvasSize))
                case .eyedropper:
                    if let c = doc.sampleColor(at: lay.toImage(v.location)) { state.brushColor = Color(nsColor: c) }
                case .text:
                    break
                }
            }
            .onEnded { v in
                switch activeTool {
                case .hand:
                    panOrigin = nil
                case .brush, .eraser:
                    let erase = activeTool == .eraser
                    let base = erase ? CGColor(gray: 0, alpha: 1) : state.brushColor.cgColorSRGB
                    let color = base.copy(alpha: base.alpha * CGFloat(state.brushOpacity)) ?? base
                    pendingStroke = stroke
                    let pts = stroke
                    stroke = []
                    doc.commitStroke(pts, width: state.brushSize, color: color, erase: erase)
                case .heal:
                    let pts = stroke
                    stroke = []
                    guard !doc.isBusy else { return }
                    pendingStroke = pts
                    doc.heal(pts, width: state.brushSize)
                case .move:
                    doc.commitMove()
                case .crop:
                    if let r = state.cropRect, r.width < 4 || r.height < 4 { state.cropRect = nil }
                case .text:
                    let p = lay.toImage(v.location)
                    if CGRect(origin: .zero, size: doc.canvasSize).contains(p) { state.pendingText = TextRequest(point: p) }
                case .eyedropper:
                    state.tool = .brush
                }
            }
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        if press.modifiers.contains(.command) { return .ignored }
        switch press.key {
        case .leftArrow: state.step(-1); return .handled
        case .rightArrow: state.step(1); return .handled
        case .return:
            if editing, state.tool == .crop, let r = state.cropRect { doc.crop(to: r); state.cropRect = nil; return .handled }
            return .ignored
        case .escape:
            state.cropRect = nil; return .handled
        default: break
        }
        guard let c = press.characters.lowercased().first else { return .ignored }
        if c == "\\" { doc.showBefore.toggle(); return .handled }
        if editing {
            if let t = Tool.allCases.first(where: { $0.key == c }) { state.tool = t; return .handled }
            if c == "[" { state.brushSize = max(1, state.brushSize * 0.85); return .handled }
            if c == "]" { state.brushSize = min(800, state.brushSize * 1.18); return .handled }
        }
        return .ignored
    }
}

struct CropOverlay: View {
    let rect: CGRect
    let bounds: CGRect

    var body: some View {
        ZStack(alignment: .topLeading) {
            Path { p in
                p.addRect(bounds)
                p.addRect(rect)
            }
            .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
            Path { p in
                p.addRect(rect)
                for i in 1...2 {
                    let x = rect.minX + rect.width * CGFloat(i) / 3
                    let y = rect.minY + rect.height * CGFloat(i) / 3
                    p.move(to: CGPoint(x: x, y: rect.minY)); p.addLine(to: CGPoint(x: x, y: rect.maxY))
                    p.move(to: CGPoint(x: rect.minX, y: y)); p.addLine(to: CGPoint(x: rect.maxX, y: y))
                }
            }
            .stroke(Color.white.opacity(0.85), lineWidth: 1)
        }
        .allowsHitTesting(false)
    }
}

/// Zoom / compare controls shown above the canvas.
struct CanvasToolbar: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var doc: PhotoDocument

    var body: some View {
        HStack(spacing: 10) {
            if doc.canvasSize.width > 0 {
                Text("\(Int(doc.canvasSize.width)) × \(Int(doc.canvasSize.height))")
                    .font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.text2)
            }
            Group {
                Toggle(isOn: $doc.showBefore) { Label("원본 보기 (\\)", systemImage: "eye") }
                    .toggleStyle(.button)
                Divider().frame(height: 16)
                IconButton(symbol: "rotate.left", help: "반시계 방향 회전 (⌘[)") { doc.rotate(clockwise: false) }
                IconButton(symbol: "rotate.right", help: "시계 방향 회전 (⌘])") { doc.rotate(clockwise: true) }
                Divider().frame(height: 16)
            }
            IconButton(symbol: "minus.magnifyingglass", help: "축소 (⌘-)") { state.zoomBy(0.8) }
            Text("\(Int((state.fitScale * state.zoom * 100).rounded()))%")
                .font(.system(size: 11).monospacedDigit())
                .frame(width: 44)
            IconButton(symbol: "plus.magnifyingglass", help: "확대 (⌘=)") { state.zoomBy(1.25) }
            Button("맞춤") { state.zoomFit() }
            Button("100%") { state.zoomActual() }
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Capsule().fill(.regularMaterial))
        .overlay(Capsule().stroke(Theme.border))
        .fixedSize()
    }
}
