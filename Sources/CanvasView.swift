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
    @State private var maskDragging = false
    @State private var maskStroke: [CGPoint] = []
    @FocusState private var focused: Bool

    /// Index of the active mask when it is a brush mask being painted in the develop canvas.
    private var brushMaskIndex: Int? {
        guard !editing, state.module == .develop, let id = state.activeMaskID,
              let i = doc.develop.masks.firstIndex(where: { $0.id == id }),
              doc.develop.masks[i].kind == .brush else { return nil }
        return i
    }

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
                    if !editing, state.compareSplit, let before = doc.beforePreview {
                        splitCompare(lay, before: before)
                    }
                    strokeOverlay(lay)
                    if editing, state.tool == .crop, let r = state.cropRect {
                        CropOverlay(rect: lay.toViewRect(r), bounds: CGRect(origin: .zero, size: geo.size))
                    }
                    brushCursor(lay)
                    if !editing, state.module == .develop { maskHandles(lay) }
                    if brushMaskIndex != nil { maskPaintOverlay(lay) }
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
            .coordinateSpace(name: "canvasSpace")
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
        .onAppear { doc.wantsBefore = !editing && state.compareSplit }
        .onChange(of: state.compareSplit) { _, on in doc.wantsBefore = !editing && on }
        .onChange(of: editing) { _, e in doc.wantsBefore = !e && state.compareSplit }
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

    // MARK: Before/after split compare

    @ViewBuilder
    private func splitCompare(_ lay: CanvasLayout, before: CGImage) -> some View {
        let split = min(1, max(0, state.splitPos))
        let dividerX = lay.rect.minX + lay.rect.width * split
        // "Before" image, revealed on the left of the divider.
        Image(decorative: before, scale: 1)
            .resizable()
            .interpolation(.high)
            .frame(width: lay.rect.width, height: lay.rect.height)
            .mask(alignment: .leading) { Rectangle().frame(width: lay.rect.width * split) }
            .position(x: lay.rect.midX, y: lay.rect.midY)
            .allowsHitTesting(false)
        // Divider line + handle.
        Rectangle().fill(.white).frame(width: 2, height: lay.rect.height)
            .position(x: dividerX, y: lay.rect.midY)
            .shadow(radius: 2)
            .allowsHitTesting(false)
        Circle().fill(.white)
            .overlay(Image(systemName: "arrow.left.and.right").font(.system(size: 10, weight: .bold)).foregroundStyle(.black))
            .frame(width: 26, height: 26)
            .shadow(radius: 2)
            .position(x: dividerX, y: lay.rect.midY)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("canvasSpace"))
                    .onChanged { v in
                        guard lay.rect.width > 0 else { return }
                        state.splitPos = min(1, max(0, (v.location.x - lay.rect.minX) / lay.rect.width))
                    }
            )
        // Labels.
        compareLabel("원본").position(x: lay.rect.minX + 28, y: lay.rect.minY + 16)
        compareLabel("보정").position(x: lay.rect.maxX - 28, y: lay.rect.minY + 16)
    }

    private func compareLabel(_ t: String) -> some View {
        Text(t).font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(Capsule().fill(.black.opacity(0.55))).foregroundStyle(.white)
            .allowsHitTesting(false)
    }

    // MARK: Local-adjustment mask handles (draggable on the photo)

    @ViewBuilder
    private func maskHandles(_ lay: CanvasLayout) -> some View {
        if let id = state.activeMaskID, let i = doc.develop.masks.firstIndex(where: { $0.id == id }),
           doc.develop.masks[i].kind != .brush {
            let m = doc.develop.masks[i]
            let W = doc.canvasSize.width, H = doc.canvasSize.height
            let diag = hypot(W, H)
            let center = lay.toView(CGPoint(x: m.cx * W, y: m.cy * H))
            let tint = Color(red: 1, green: 0.85, blue: 0.2)

            // Shape outline.
            if m.kind == .radial {
                let rv = m.radius * diag / 2 * lay.scale
                Circle().stroke(tint, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .frame(width: rv * 2, height: rv * 2).position(center).allowsHitTesting(false)
            } else {
                let a = m.angle * .pi / 180
                let lenPx = m.length * diag
                let end = lay.toView(CGPoint(x: m.cx * W + cos(a) * lenPx, y: m.cy * H + sin(a) * lenPx))
                let perpA = CGSize(width: -sin(a), height: cos(a))
                let gl = max(lay.rect.width, lay.rect.height)
                Path { p in
                    p.move(to: CGPoint(x: center.x - perpA.width * gl, y: center.y - perpA.height * gl))
                    p.addLine(to: CGPoint(x: center.x + perpA.width * gl, y: center.y + perpA.height * gl))
                    p.move(to: center); p.addLine(to: end)
                }
                .stroke(tint, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                .allowsHitTesting(false)
            }

            // Handles.
            handle(at: center, lay: lay) { img in
                doc.develop.masks[i].cx = min(1, max(0, img.x / W))
                doc.develop.masks[i].cy = min(1, max(0, img.y / H))
            }
            if m.kind == .radial {
                let rv = m.radius * diag / 2 * lay.scale
                handle(at: CGPoint(x: center.x + rv, y: center.y), lay: lay) { img in
                    let d = hypot(img.x - m.cx * W, img.y - m.cy * H)
                    doc.develop.masks[i].radius = min(1.2, max(0.03, d / (diag / 2)))
                }
            } else {
                let a = m.angle * .pi / 180
                let lenPx = m.length * diag
                let end = lay.toView(CGPoint(x: m.cx * W + cos(a) * lenPx, y: m.cy * H + sin(a) * lenPx))
                handle(at: end, lay: lay) { img in
                    let vx = img.x - m.cx * W, vy = img.y - m.cy * H
                    doc.develop.masks[i].angle = atan2(vy, vx) * 180 / .pi
                    doc.develop.masks[i].length = min(1.5, max(0.03, hypot(vx, vy) / diag))
                }
            }
        }
    }

    /// Live in-progress brush stroke and brush-size cursor while painting a brush mask.
    @ViewBuilder
    private func maskPaintOverlay(_ lay: CanvasLayout) -> some View {
        let W = doc.canvasSize.width, H = doc.canvasSize.height
        let diag = hypot(W, H)
        let widthView = state.maskBrushSize * diag * 2 * lay.scale
        let color = state.maskPaintErase ? Color.red.opacity(0.4) : Color(red: 1, green: 0.85, blue: 0.2).opacity(0.5)
        if !maskStroke.isEmpty {
            let pts = maskStroke.map { lay.toView(CGPoint(x: $0.x * W, y: $0.y * H)) }
            if pts.count == 1 {
                Circle().fill(color).frame(width: widthView, height: widthView).position(pts[0]).allowsHitTesting(false)
            } else {
                Path { p in p.addLines(pts) }
                    .stroke(color, style: StrokeStyle(lineWidth: widthView, lineCap: .round, lineJoin: .round))
                    .allowsHitTesting(false)
            }
        }
        if let hover {
            Circle().stroke(Color.white.opacity(0.9), lineWidth: 1)
                .overlay(Circle().stroke(Color.black.opacity(0.6), lineWidth: 1).padding(1))
                .frame(width: max(6, widthView), height: max(6, widthView))
                .position(hover).allowsHitTesting(false)
        }
    }

    private func handle(at p: CGPoint, lay: CanvasLayout, _ update: @escaping (CGPoint) -> Void) -> some View {
        Circle()
            .fill(Color.white)
            .overlay(Circle().stroke(Color(red: 0.9, green: 0.6, blue: 0.1), lineWidth: 2))
            .frame(width: 16, height: 16)
            .position(p)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("canvasSpace"))
                    .onChanged { v in
                        if !maskDragging { maskDragging = true; doc.checkpoint() }
                        update(lay.toImage(v.location))
                    }
                    .onEnded { _ in maskDragging = false }
            )
    }

    private func dragGesture(_ lay: CanvasLayout) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                focused = true
                hover = v.location
                if brushMaskIndex != nil {
                    let p = lay.toImage(v.location)
                    let np = CGPoint(x: p.x / max(1, doc.canvasSize.width), y: p.y / max(1, doc.canvasSize.height))
                    if maskStroke.isEmpty { doc.checkpoint() }
                    if let last = maskStroke.last, hypot(last.x - np.x, last.y - np.y) < 0.002 { return }
                    maskStroke.append(np)
                    return
                }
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
                    state.cropRect = CropMath.dragRect(start: a, current: b, ratio: state.cropAspect, canvas: doc.canvasSize)
                case .eyedropper:
                    if let c = doc.sampleColor(at: lay.toImage(v.location)) { state.brushColor = Color(nsColor: c) }
                case .text:
                    break
                }
            }
            .onEnded { v in
                if let i = brushMaskIndex {
                    if !maskStroke.isEmpty {
                        doc.develop.masks[i].strokes.append(BrushStroke(points: maskStroke, radius: state.maskBrushSize, erase: state.maskPaintErase))
                    }
                    maskStroke = []
                    return
                }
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
                if state.module == .develop {
                    Toggle(isOn: $state.compareSplit) { Label("비교", systemImage: "rectangle.split.2x1") }
                        .toggleStyle(.button)
                        .help("보정 전·후를 좌우로 나눠 비교합니다")
                }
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
