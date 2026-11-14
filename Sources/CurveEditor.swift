import SwiftUI

// MARK: - Interactive tone-curve editor
//
// Drag a point to move it; drag on an empty spot to add one; select a point and press delete to
// remove it. Four channels: master (RGB together) and R / G / B. Endpoints move only vertically.

struct CurveEditor: View {
    @ObservedObject var doc: PhotoDocument
    @State private var channel = 0            // 0 master, 1 R, 2 G, 3 B
    @State private var selected: Int?
    @State private var dragging: Int?

    private let channels: [(String, Color)] = [("전체", .primary), ("빨강", .red), ("초록", .green), ("파랑", .blue)]

    private var curveKP: WritableKeyPath<DevelopSettings, [CurvePt]> {
        [\.curveMaster, \.curveR, \.curveG, \.curveB][channel]
    }
    private var points: [CurvePt] {
        let p = doc.develop[keyPath: curveKP]
        return p.count >= 2 ? p : [CurvePt(x: 0, y: 0), CurvePt(x: 1, y: 1)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("", selection: $channel) {
                ForEach(0..<channels.count, id: \.self) { i in Text(channels[i].0).tag(i) }
            }
            .pickerStyle(.segmented)
            .onChange(of: channel) { _, _ in selected = nil }

            GeometryReader { geo in
                let size = geo.size
                curveCanvas(size)
                    .contentShape(Rectangle())
                    .gesture(drag(in: size))
            }
            .frame(height: 150)
            .background(Theme.sunken)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Theme.border))

            HStack(spacing: 6) {
                Text("점을 끌어 옮기고, 빈 곳을 눌러 추가, 점을 고른 뒤 삭제하세요.")
                    .font(.system(size: 10)).foregroundStyle(Theme.text2)
                Spacer()
                Button {
                    if let i = selected, i > 0, i < points.count - 1 {
                        doc.checkpoint()
                        var p = points; p.remove(at: i); doc.develop[keyPath: curveKP] = p; selected = nil
                    }
                } label: { Image(systemName: "minus.circle") }
                .disabled(!(selected.map { $0 > 0 && $0 < points.count - 1 } ?? false))
                .help("선택한 점 삭제")
                Button {
                    doc.checkpoint(); doc.develop[keyPath: curveKP] = []; selected = nil
                } label: { Image(systemName: "arrow.counterclockwise") }
                .disabled(doc.develop[keyPath: curveKP].isIdentityCurve)
                .help("이 채널 곡선을 직선으로")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
        }
    }

    private func curveCanvas(_ size: CGSize) -> some View {
        Canvas { ctx, sz in
            let accent = channels[channel].1
            // Grid.
            var grid = Path()
            for i in 1..<4 {
                let x = sz.width * CGFloat(i) / 4, y = sz.height * CGFloat(i) / 4
                grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: sz.height))
                grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: sz.width, y: y))
            }
            ctx.stroke(grid, with: .color(.gray.opacity(0.18)), lineWidth: 1)
            var diag = Path(); diag.move(to: CGPoint(x: 0, y: sz.height)); diag.addLine(to: CGPoint(x: sz.width, y: 0))
            ctx.stroke(diag, with: .color(.gray.opacity(0.3)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))

            // Curve.
            let pts = points
            var curve = Path()
            let steps = 80
            for s in 0...steps {
                let x = Double(s) / Double(steps)
                let y = Curves.eval(pts, x)
                let p = CGPoint(x: CGFloat(x) * sz.width, y: (1 - CGFloat(y)) * sz.height)
                if s == 0 { curve.move(to: p) } else { curve.addLine(to: p) }
            }
            ctx.stroke(curve, with: .color(accent), lineWidth: 2)

            // Control points.
            for (i, pt) in pts.enumerated() {
                let c = CGPoint(x: CGFloat(pt.x) * sz.width, y: (1 - CGFloat(pt.y)) * sz.height)
                let r: CGFloat = selected == i ? 6 : 4.5
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: .color(accent))
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: .color(.white), lineWidth: 1.5)
            }
        }
    }

    private func drag(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                let nx = min(1, max(0, v.location.x / size.width))
                let ny = min(1, max(0, 1 - v.location.y / size.height))
                var p = points
                if dragging == nil {
                    // Grab the nearest point within range, or add a new one.
                    let grabR: CGFloat = 16
                    var best: (i: Int, d: CGFloat)?
                    for (i, pt) in p.enumerated() {
                        let c = CGPoint(x: CGFloat(pt.x) * size.width, y: (1 - CGFloat(pt.y)) * size.height)
                        let d = hypot(c.x - v.location.x, c.y - v.location.y)
                        if d < grabR && (best == nil || d < best!.d) { best = (i, d) }
                    }
                    doc.checkpoint()
                    if let best {
                        dragging = best.i
                    } else {
                        p.append(CurvePt(x: nx, y: ny))
                        p.sort { $0.x < $1.x }
                        dragging = p.firstIndex { abs($0.x - nx) < 1e-9 && abs($0.y - ny) < 1e-9 }
                        doc.develop[keyPath: curveKP] = p
                    }
                    selected = dragging
                }
                guard let i = dragging, i < p.count else { return }
                // Endpoints keep their x; interior points stay between their neighbours.
                if i == 0 { p[0].y = ny }
                else if i == p.count - 1 { p[i].y = ny }
                else {
                    let lo = p[i - 1].x + 0.01, hi = p[i + 1].x - 0.01
                    p[i].x = min(hi, max(lo, nx)); p[i].y = ny
                }
                doc.develop[keyPath: curveKP] = p
            }
            .onEnded { _ in dragging = nil }
    }
}
