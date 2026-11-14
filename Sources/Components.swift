import SwiftUI
import AppKit

// MARK: - Theme ("작업대": warm paper workbench, terracotta accent, light + dark)

enum Theme {
    private static func hex(_ v: UInt32, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                blue: CGFloat(v & 0xFF) / 255, alpha: a)
    }
    private static func dyn(_ light: NSColor, _ dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
    }

    /// Window background: warm paper.
    static let bg = dyn(hex(0xF3EFE7), hex(0x1E1B18))
    /// Floating cards.
    static let surface = dyn(hex(0xFFFDF8), hex(0x2A2622))
    /// Recessed wells (histogram, inputs, thumbnails).
    static let sunken = dyn(hex(0xE9E3D8), hex(0x161412))
    /// Backdrop behind the photo.
    static let canvas = dyn(hex(0xE2DCD0), hex(0x121110))
    static let ink = dyn(hex(0x2B2622), hex(0xF2EDE5))
    static let text2 = dyn(hex(0x2B2622, 0.56), hex(0xF2EDE5, 0.56))
    static let border = dyn(hex(0x2B2622, 0.10), hex(0xFFFFFF, 0.08))
    static let fill = dyn(hex(0x2B2622, 0.06), hex(0xFFFFFF, 0.07))
    static let accent = dyn(hex(0xD2552A), hex(0xEF7A4C))
    static let accentSoft = dyn(hex(0xD2552A, 0.13), hex(0xEF7A4C, 0.20))
    static let onAccent = Color.white
    static let star = dyn(hex(0xE09A1F), hex(0xF2B544))

    static let cardRadius: CGFloat = 14
}

extension View {
    /// Floating rounded card used throughout the workbench layout.
    func card(padding: CGFloat = 14) -> some View {
        self.padding(padding)
            .background(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).stroke(Theme.border))
            .shadow(color: .black.opacity(0.06), radius: 10, y: 3)
    }
}

struct CheckerView: View {
    static let tile: NSImage = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
        NSColor(white: 0.92, alpha: 1).setFill()
        rect.fill()
        NSColor(white: 0.80, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 8, height: 8).fill()
        NSRect(x: 8, y: 8, width: 8, height: 8).fill()
        return true
    }
    var body: some View {
        Image(nsImage: Self.tile).resizable(resizingMode: .tile)
    }
}

/// Card with a title and an optional fold control.
struct PanelSection<Content: View>: View {
    let title: String
    var symbol: String? = nil
    @State var expanded = true
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(.snappy(duration: 0.2)) { expanded.toggle() }
            } label: {
                HStack(spacing: 7) {
                    if let symbol {
                        Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accent)
                    }
                    Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.ink)
                    Spacer()
                    Image(systemName: expanded ? "minus" : "plus")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.text2)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(Theme.fill))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded {
                VStack(alignment: .leading, spacing: 12) { content() }
            }
        }
        .card()
    }
}

/// Capsule slider: the filled part grows from the neutral point, so you can see at a glance
/// how far and in which direction a value has been moved.
struct PillSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var origin: Double = 0
    var gradient: [Color]? = nil
    var onBegin: () -> Void = {}
    @State private var dragging = false

    var body: some View {
        GeometryReader { g in
            let w = max(1, g.size.width - 16)
            let span = range.upperBound - range.lowerBound
            let t = CGFloat((min(range.upperBound, max(range.lowerBound, value)) - range.lowerBound) / span)
            let o = CGFloat((min(range.upperBound, max(range.lowerBound, origin)) - range.lowerBound) / span)
            ZStack(alignment: .leading) {
                Group {
                    if let gradient {
                        Capsule().fill(LinearGradient(colors: gradient, startPoint: .leading, endPoint: .trailing)).opacity(0.75)
                    } else {
                        Capsule().fill(Theme.fill)
                    }
                }
                .frame(height: 8)
                if gradient == nil {
                    Capsule().fill(Theme.accent)
                        .frame(width: max(0, abs(t - o) * w), height: 8)
                        .offset(x: 8 + min(t, o) * w)
                }
                Circle()
                    .fill(Theme.surface)
                    .overlay(Circle().stroke(Theme.accent, lineWidth: dragging ? 3 : 2))
                    .frame(width: 16, height: 16)
                    .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                    .offset(x: t * w)
            }
            .frame(width: g.size.width, height: g.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    if !dragging { dragging = true; onBegin() }
                    let nt = min(1, max(0, (v.location.x - 8) / w))
                    value = range.lowerBound + Double(nt) * span
                }
                .onEnded { _ in dragging = false })
        }
        .frame(height: 18)
    }
}

/// Labelled slider with value chip; double-click the label to reset.
struct AdjustSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var format: String = "%+.0f"
    var defaultValue: Double = 0
    var gradient: [Color]? = nil
    var info: String? = nil
    var showInfo = false
    var onBegin: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .onTapGesture(count: 2) { onBegin(); value = defaultValue }
                Spacer()
                if value != defaultValue {
                    Button { onBegin(); value = defaultValue } label: {
                        Image(systemName: "arrow.uturn.backward").font(.system(size: 9, weight: .semibold))
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Theme.text2)
                    .help("원래대로")
                }
                Text(value == 0 && format.hasPrefix("%+") ? "0" : String(format: format, value))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(value == defaultValue ? Theme.text2 : Theme.accent)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(value == defaultValue ? Theme.fill : Theme.accentSoft))
            }
            PillSlider(value: $value, range: range, origin: defaultValue, gradient: gradient, onBegin: onBegin)
            if showInfo, let info {
                Text(info).font(.system(size: 10.5)).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .help((info.map { $0 + "\n" } ?? "") + "이름을 더블 클릭하면 원래대로 돌아갑니다.")
    }
}

/// Small tip strip.
struct HintBar: View {
    let symbol: String
    let text: String
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(Theme.accent)
            Text(text).lineLimit(2).foregroundStyle(Theme.ink)
            Spacer(minLength: 0)
        }
        .font(.system(size: 11))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.accentSoft))
    }
}

/// One-click action tile.
struct QuickButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 15)).foregroundStyle(Theme.accent)
                Text(title).font(.system(size: 10.5, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
                    .foregroundStyle(Theme.ink)
            }
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Theme.fill))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Rounded chip button (category pickers, filters).
struct Chip: View {
    let title: String
    var symbol: String? = nil
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)) }
                Text(title).font(.system(size: 11.5, weight: .medium))
            }
            .padding(.horizontal, 11).padding(.vertical, 6)
            .foregroundStyle(selected ? Theme.onAccent : Theme.ink)
            .background(Capsule().fill(selected ? Theme.accent : Theme.fill))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct StarRating: View {
    let rating: Int
    var size: CGFloat = 11
    let onSet: (Int) -> Void
    var body: some View {
        HStack(spacing: 2) {
            ForEach(1...5, id: \.self) { i in
                Image(systemName: i <= rating ? "star.fill" : "star")
                    .font(.system(size: size))
                    .foregroundStyle(i <= rating ? Theme.star : Theme.text2.opacity(0.6))
                    .onTapGesture { onSet(i == rating ? 0 : i) }
            }
        }
    }
}

struct HistogramView: View {
    let histogram: Histogram?

    var body: some View {
        Canvas { ctx, size in
            guard let h = histogram else { return }
            func path(_ a: [Float]) -> Path {
                var p = Path()
                p.move(to: CGPoint(x: 0, y: size.height))
                for i in 0..<256 {
                    let x = CGFloat(i) / 255 * size.width
                    p.addLine(to: CGPoint(x: x, y: size.height - CGFloat(a[i]) * (size.height - 4)))
                }
                p.addLine(to: CGPoint(x: size.width, y: size.height))
                p.closeSubpath()
                return p
            }
            ctx.fill(path(h.l), with: .color(Color.gray.opacity(0.35)))
            ctx.stroke(path(h.r), with: .color(Color(red: 0.86, green: 0.25, blue: 0.2).opacity(0.8)), lineWidth: 1)
            ctx.stroke(path(h.g), with: .color(Color(red: 0.2, green: 0.62, blue: 0.3).opacity(0.8)), lineWidth: 1)
            ctx.stroke(path(h.b), with: .color(Color(red: 0.2, green: 0.4, blue: 0.9).opacity(0.8)), lineWidth: 1)
        }
        .background(Theme.sunken)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

struct IconButton: View {
    let symbol: String
    let help: String
    var disabled = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 28, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(Theme.ink)
        .disabled(disabled)
        .help(help)
    }
}

struct EmptyStateView: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        VStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Theme.accentSoft).frame(width: 104, height: 104)
                Image(systemName: "photo.stack").font(.system(size: 44, weight: .light)).foregroundStyle(Theme.accent)
            }
            Text("작업대가 비어 있어요").font(.title2.weight(.semibold)).foregroundStyle(Theme.ink)
            Text("사진이나 폴더를 이 창에 끌어다 놓아도 됩니다. RAW·JPEG·HEIC·PNG·TIFF 지원")
                .foregroundStyle(Theme.text2)
            HStack(spacing: 12) {
                Button { state.importPanel() } label: {
                    Label("사진 가져오기", systemImage: "tray.and.arrow.down").padding(.horizontal, 8)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                Button { state.showNewCanvas = true } label: {
                    Label("빈 캔버스", systemImage: "square.dashed").padding(.horizontal, 8)
                }
                .controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct Filmstrip: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    ForEach(state.visiblePhotos) { doc in
                        FilmstripCell(doc: doc, selected: doc.id == state.currentID)
                            .id(doc.id)
                            .onTapGesture { state.select(doc) }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
            }
            .onChange(of: state.currentID) { _, id in
                if let id { withAnimation { proxy.scrollTo(id, anchor: .center) } }
            }
        }
    }
}

private struct FilmstripCell: View {
    @ObservedObject var doc: PhotoDocument
    let selected: Bool
    var body: some View {
        ZStack {
            Theme.sunken
            if let t = doc.thumbnail {
                Image(decorative: t, scale: 1).resizable().scaledToFill()
            }
        }
        .frame(width: 64, height: 48)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(selected ? Theme.accent : Theme.border, lineWidth: selected ? 2.5 : 1))
        .scaleEffect(selected ? 1.06 : 1)
        .animation(.snappy(duration: 0.15), value: selected)
        .opacity(doc.flag == -1 ? 0.4 : 1)
    }
}
