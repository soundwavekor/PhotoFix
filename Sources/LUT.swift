import Foundation
import CoreImage
import AppKit
import simd
import UniformTypeIdentifiers

// MARK: - LUT looks
//
// A LUT ("look-up table") maps every input colour to an output colour. PhotoFix ships a set of
// built-in looks modelled on well-known film stocks and grading styles (generated procedurally as
// 33³ cubes), and can import standard Adobe/Resolve `.cube` files. LUTs run on gamma-encoded sRGB,
// the space nearly all creative .cube files expect.

enum LUTCategory: String, CaseIterable, Identifiable {
    case film, cinema, mood, mono, user
    var id: String { rawValue }
    var label: String {
        switch self {
        case .film: return "필름"
        case .cinema: return "영화"
        case .mood: return "감성"
        case .mono: return "흑백"
        case .user: return "내 LUT"
        }
    }
}

struct LUTLook: Identifiable, Equatable {
    let id: String
    let name: String
    let category: LUTCategory
    /// What it is modelled on / when to use it (tooltip).
    let note: String
    /// Built-in looks: colour transform on 0…1 sRGB values. Nil for imported files.
    let transform: ((V3) -> V3)?
    /// Imported looks: the .cube file inside the app's LUT folder.
    let file: URL?

    static func == (a: LUTLook, b: LUTLook) -> Bool { a.id == b.id }
}

typealias V3 = SIMD3<Double>

/// Small colour-grading toolkit the built-in looks are written with.
private enum G {
    static func luma(_ c: V3) -> Double { 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z }
    static func clamp(_ c: V3) -> V3 { simd_clamp(c, V3(repeating: 0), V3(repeating: 1)) }
    static func mix(_ a: V3, _ b: V3, _ t: Double) -> V3 { a + (b - a) * t }
    static func smooth(_ x: Double) -> Double { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }

    /// Saturation around luminance (k = 1 unchanged, 0 grey).
    static func sat(_ c: V3, _ k: Double) -> V3 { let l = luma(c); return V3(repeating: l) + (c - V3(repeating: l)) * k }

    /// Filmic S-curve on each channel; k > 0 adds contrast, k < 0 flattens.
    static func curve(_ c: V3, _ k: Double, pivot: Double = 0.5) -> V3 {
        func f(_ x: Double) -> Double {
            let x = min(1, max(0, x))
            let s: Double = x < pivot ? pivot * pow(x / pivot, 1 + k) : 1 - (1 - pivot) * pow((1 - x) / (1 - pivot), 1 + k)
            return s
        }
        return V3(f(c.x), f(c.y), f(c.z))
    }

    /// Maps 0…1 onto black…white per channel (lifted blacks = matte, lowered whites = soft roll-off).
    static func levels(_ c: V3, black: V3, white: V3) -> V3 { black + c * (white - black) }

    /// Per-channel gamma (values < 1 brighten that channel's midtones).
    static func gamma(_ c: V3, _ g: V3) -> V3 {
        V3(pow(max(0, c.x), g.x), pow(max(0, c.y), g.y), pow(max(0, c.z), g.z))
    }

    /// Adds a colour offset to shadows and another to highlights.
    static func split(_ c: V3, shadows: V3, highlights: V3, balance: Double = 0) -> V3 {
        let l = min(1, max(0, luma(c) + balance))
        let ws = (1 - l) * (1 - l), wh = l * l
        return c + shadows * ws + highlights * wh
    }

    /// Shifts one hue range: hue in degrees ±, saturation multiplier, lightness offset.
    static func hue(_ c: V3, center: Double, width: Double = 40, shift: Double = 0, sat: Double = 1, light: Double = 0) -> V3 {
        var (h, s, l) = HSLCube.rgbToHsl(c.x, c.y, c.z)
        if s < 0.0001 { return c }
        var d = abs(h * 360 - center)
        if d > 180 { d = 360 - d }
        let w = smooth(1 - d / width)
        if w <= 0 { return c }
        var nh = h * 360 + shift * w
        nh = nh.truncatingRemainder(dividingBy: 360); if nh < 0 { nh += 360 }
        h = nh / 360
        let ns = min(1, max(0, s * (1 + (sat - 1) * w)))
        l = min(1, max(0, l + light * w * s))
        let (r, g, b) = HSLCube.hslToRgb(h, ns, l)
        return V3(r, g, b)
    }

    /// Black & white with channel weights (like shooting through a colour filter).
    static func mono(_ c: V3, _ w: V3) -> V3 { V3(repeating: simd_dot(c, w / (w.x + w.y + w.z))) }

    /// Colours a grey value: shadows towards `dark`, highlights towards `light`.
    static func tone(_ l: Double, dark: V3, light: V3, amount: Double) -> V3 {
        let base = V3(repeating: l)
        let tint = mix(dark, light, smooth(l))
        let mid = 4 * l * (1 - l)   // strongest in the midtones, pure black/white stay neutral
        return mix(base, base * tint * 1.0 / max(0.001, luma(tint)), amount * mid)
    }
}

enum LUTLibrary {
    static let cubeSize = 33

    // MARK: Built-in looks

    static let builtIn: [LUTLook] = [
        // Film stocks
        look("portra", "인물 필름", .film, "Kodak Portra 계열. 따뜻하고 부드러운 피부, 살짝 들뜬 그림자.") { c in
            var c = G.levels(c, black: V3(0.035, 0.03, 0.025), white: V3(0.99, 0.975, 0.94))
            c = G.curve(c, 0.12)
            c = G.split(c, shadows: V3(0.0, 0.01, 0.02), highlights: V3(0.025, 0.012, -0.02))
            c = G.hue(c, center: 25, width: 35, shift: 3, sat: 0.92, light: 0.03)   // skin
            c = G.hue(c, center: 120, width: 50, shift: -12, sat: 0.75)              // greens → olive
            return G.sat(c, 0.9)
        },
        look("gold", "데일리 필름", .film, "Kodak Gold·ColorPlus 계열. 노르스름한 햇살과 진한 색.") { c in
            var c = G.gamma(c, V3(0.95, 0.97, 1.1))
            c = G.curve(c, 0.22)
            c = G.split(c, shadows: V3(0.015, 0.0, -0.02), highlights: V3(0.03, 0.02, -0.04))
            c = G.hue(c, center: 210, width: 50, sat: 0.85)
            return G.sat(c, 1.12)
        },
        look("fuji400h", "후지 파스텔", .film, "Fuji Pro 400H 계열. 민트빛 초록, 맑은 하이라이트, 차분한 색.") { c in
            var c = G.levels(c, black: V3(0.04, 0.05, 0.05), white: V3(0.98, 0.99, 0.985))
            c = G.curve(c, 0.05)
            c = G.split(c, shadows: V3(-0.01, 0.015, 0.02), highlights: V3(0.005, 0.0, 0.015))
            c = G.hue(c, center: 110, width: 55, shift: 18, sat: 0.85, light: 0.04)  // greens → mint
            c = G.hue(c, center: 25, width: 30, sat: 0.88, light: 0.02)
            return G.sat(c, 0.88)
        },
        look("superia", "후지 데일리", .film, "Fuji Superia 계열. 초록·청록이 살아나고 약간 차가운 색감.") { c in
            var c = G.curve(c, 0.2)
            c = G.split(c, shadows: V3(-0.02, 0.01, 0.02), highlights: V3(-0.005, 0.01, 0.0))
            c = G.hue(c, center: 120, width: 50, shift: 10, sat: 1.1)
            c = G.hue(c, center: 0, width: 30, shift: 6, sat: 1.05)
            return G.sat(c, 1.05)
        },
        look("velvia", "선명한 슬라이드", .film, "Fuji Velvia 계열. 강한 채도와 깊은 하늘, 풍경용.") { c in
            var c = G.curve(c, 0.38)
            c = G.hue(c, center: 220, width: 50, shift: 5, sat: 1.25, light: -0.06)
            c = G.hue(c, center: 110, width: 50, sat: 1.2)
            c = G.hue(c, center: 0, width: 40, sat: 1.15)
            return G.sat(c, 1.3)
        },
        look("kodachrome", "클래식 슬라이드", .film, "Kodachrome 계열. 진한 빨강, 깊은 청록 하늘, 단단한 명암.") { c in
            var c = G.curve(c, 0.3)
            c = G.gamma(c, V3(0.96, 1.0, 1.06))
            c = G.hue(c, center: 0, width: 35, sat: 1.25, light: -0.03)
            c = G.hue(c, center: 210, width: 45, shift: -12, sat: 1.15, light: -0.05)
            c = G.hue(c, center: 55, width: 30, shift: -5, sat: 1.1)
            c = G.split(c, shadows: V3(0.0, 0.005, 0.015), highlights: V3(0.02, 0.015, -0.02))
            return G.sat(c, 1.08)
        },
        look("cinestill", "텅스텐 야경", .film, "CineStill 800T 계열. 푸른 그림자와 붉게 번지는 조명, 밤 사진용.") { c in
            var c = G.gamma(c, V3(1.08, 1.0, 0.9))
            c = G.levels(c, black: V3(0.02, 0.035, 0.06), white: V3(1, 0.98, 0.96))
            c = G.split(c, shadows: V3(-0.03, 0.01, 0.05), highlights: V3(0.05, 0.0, -0.03), balance: 0.05)
            c = G.hue(c, center: 15, width: 40, shift: -6, sat: 1.15)
            return G.curve(c, 0.15)
        },
        look("instant", "인스턴트", .film, "Polaroid 계열. 바랜 색, 초록빛 그림자, 크림색 하이라이트.") { c in
            var c = G.levels(c, black: V3(0.07, 0.09, 0.08), white: V3(0.96, 0.94, 0.86))
            c = G.curve(c, -0.08)
            c = G.split(c, shadows: V3(-0.01, 0.02, 0.01), highlights: V3(0.025, 0.015, -0.01))
            return G.sat(c, 0.78)
        },
        look("crossproc", "크로스 프로세스", .film, "슬라이드 필름을 네거티브로 현상한 듯한 연두빛 하이라이트와 푸른 그림자.") { c in
            var c = G.gamma(c, V3(0.9, 0.85, 1.25))
            c = G.curve(c, 0.35)
            c = G.split(c, shadows: V3(-0.01, 0.0, 0.06), highlights: V3(0.02, 0.04, -0.05))
            return G.sat(c, 1.2)
        },

        // Cinema grades
        look("tealorange", "틸 & 오렌지", .cinema, "블록버스터 영화의 대표 색보정. 청록 그림자와 주황 피부.") { c in
            var c = G.curve(c, 0.18)
            c = G.split(c, shadows: V3(-0.04, 0.01, 0.045), highlights: V3(0.04, 0.01, -0.035))
            c = G.hue(c, center: 25, width: 40, shift: 2, sat: 1.12)
            c = G.hue(c, center: 200, width: 70, shift: -15, sat: 1.1)
            c = G.hue(c, center: 110, width: 45, shift: 40, sat: 0.7)   // greens pushed to teal
            return c
        },
        look("bleach", "블리치 바이패스", .cinema, "은 잔류 현상 기법. 채도는 낮고 명암은 거칠게 강한 전쟁·스릴러 룩.") { c in
            let l = G.luma(c)
            var c = G.mix(c, V3(repeating: l), 0.5)
            c = G.curve(c, 0.45)
            return G.mix(c, c * (0.85 + 0.3 * l), 0.5)
        },
        look("matrix", "무디 그린", .cinema, "디지털 스릴러풍. 초록빛 그림자와 눌린 명암.") { c in
            var c = G.gamma(c, V3(1.1, 0.95, 1.08))
            c = G.split(c, shadows: V3(-0.01, 0.03, 0.0), highlights: V3(-0.01, 0.02, -0.02))
            c = G.curve(c, 0.25)
            return G.sat(c, 0.75)
        },
        look("daynight", "낮을 밤처럼", .cinema, "Day for night. 낮에 찍은 장면을 푸른 달밤처럼.") { c in
            var c = G.sat(c, 0.35)
            c = c * V3(0.55, 0.68, 0.95)
            c = G.gamma(c, V3(1.25, 1.2, 1.05))
            return G.curve(c, 0.15, pivot: 0.35)
        },
        look("seventies", "70년대", .cinema, "70년대 영화 필름. 따뜻한 갈색, 바랜 파랑, 부드러운 명암.") { c in
            var c = G.levels(c, black: V3(0.06, 0.045, 0.03), white: V3(0.98, 0.94, 0.85))
            c = G.gamma(c, V3(0.92, 0.98, 1.12))
            c = G.hue(c, center: 220, width: 60, shift: -20, sat: 0.6)
            return G.sat(c, 0.92)
        },
        look("nordic", "북유럽 차가움", .cinema, "스칸디나비아 드라마풍. 차갑고 맑은 색, 낮은 채도, 들뜬 검정.") { c in
            var c = G.levels(c, black: V3(0.05, 0.06, 0.075), white: V3(0.97, 0.985, 1))
            c = G.split(c, shadows: V3(-0.01, 0.005, 0.025), highlights: V3(-0.01, 0.0, 0.01))
            c = G.curve(c, 0.08)
            return G.sat(c, 0.7)
        },
        look("noir", "네오 누아르", .cinema, "자홍·청록 네온 조명의 밤 도시.") { c in
            var c = G.curve(c, 0.3)
            c = G.split(c, shadows: V3(0.01, -0.02, 0.05), highlights: V3(0.03, -0.01, 0.02))
            c = G.hue(c, center: 300, width: 60, sat: 1.25)
            c = G.hue(c, center: 190, width: 50, sat: 1.2)
            return G.hue(c, center: 60, width: 50, shift: -20, sat: 0.8)
        },

        // Moods / lifestyle
        look("golden", "골든 아워", .mood, "해 질 녘 금빛. 따뜻한 하이라이트와 장밋빛 피부.") { c in
            var c = G.split(c, shadows: V3(0.02, 0.0, -0.01), highlights: V3(0.06, 0.035, -0.04))
            c = G.gamma(c, V3(0.95, 0.99, 1.06))
            c = G.hue(c, center: 25, width: 40, sat: 1.08, light: 0.02)
            return G.curve(c, 0.1)
        },
        look("pastel", "파스텔", .mood, "밝고 여린 색, 낮은 명암. 꽃·디저트·인테리어 사진에.") { c in
            var c = G.levels(c, black: V3(0.12, 0.11, 0.12), white: V3(1, 0.99, 0.99))
            c = G.curve(c, -0.15)
            c = G.split(c, shadows: V3(0.01, 0.0, 0.02), highlights: V3(0.01, 0.0, 0.0))
            return G.sat(c, 0.8)
        },
        look("cafe", "카페 브라운", .mood, "차분한 갈색 톤. 초록·파랑을 눌러 따뜻하고 아늑하게.") { c in
            var c = G.levels(c, black: V3(0.05, 0.035, 0.02), white: V3(0.98, 0.95, 0.9))
            c = G.hue(c, center: 120, width: 60, shift: -25, sat: 0.45)
            c = G.hue(c, center: 220, width: 60, sat: 0.5)
            c = G.hue(c, center: 30, width: 40, sat: 1.05, light: -0.02)
            return G.curve(c, 0.1)
        },
        look("airy", "화사한 하늘", .mood, "밝고 청량한 여름 느낌. 맑은 하늘색과 깨끗한 흰색.") { c in
            var c = G.gamma(c, V3(0.88, 0.86, 0.84))
            c = G.split(c, shadows: V3(-0.005, 0.005, 0.02), highlights: V3(0.0, 0.005, 0.01))
            c = G.hue(c, center: 200, width: 50, shift: -5, sat: 1.15, light: 0.03)
            c = G.hue(c, center: 25, width: 30, sat: 0.95, light: 0.02)
            return G.sat(c, 1.05)
        },
        look("pop", "비비드 팝", .mood, "쨍한 원색. 음식·여행 스냅에.") { c in
            var c = G.curve(c, 0.25)
            c = G.sat(c, 1.35)
            return G.hue(c, center: 25, width: 30, sat: 0.9)   // keep skin sane
        },
        look("autumn", "가을", .mood, "초록을 노랑·주황으로 옮겨 단풍 느낌을 냅니다.") { c in
            var c = G.hue(c, center: 100, width: 60, shift: -35, sat: 1.1)
            c = G.hue(c, center: 40, width: 30, shift: -6, sat: 1.15)
            c = G.split(c, shadows: V3(0.01, 0.0, -0.01), highlights: V3(0.03, 0.015, -0.03))
            return G.curve(c, 0.15)
        },

        // Black & white
        look("trix", "흑백 고대비", .mono, "Kodak Tri-X 계열. 거친 명암, 빨강 필터로 하늘이 짙어집니다.") { c in
            let l = G.mono(c, V3(0.5, 0.42, 0.08)).x
            return G.curve(V3(repeating: l), 0.5)
        },
        look("hp5", "흑백 실버", .mono, "Ilford HP5 계열. 은은한 회색 계조, 부드러운 명암.") { c in
            let l = G.mono(c, V3(0.3, 0.6, 0.1)).x
            let v = G.levels(V3(repeating: l), black: V3(repeating: 0.04), white: V3(repeating: 0.97))
            return G.curve(v, 0.12)
        },
        look("selenium", "셀레늄 톤", .mono, "암실 셀레늄 토닝. 차가운 보랏빛 그림자의 흑백.") { c in
            let l = G.curve(G.mono(c, V3(0.35, 0.55, 0.1)), 0.2).x
            return G.tone(l, dark: V3(0.92, 0.9, 1.08), light: V3(1.0, 0.99, 0.97), amount: 0.6)
        },
        look("sepia", "세피아", .mono, "오래된 갈색 사진.") { c in
            let l = G.levels(G.mono(c, V3(0.33, 0.5, 0.17)), black: V3(repeating: 0.05), white: V3(repeating: 0.95)).x
            return G.tone(l, dark: V3(1.12, 0.98, 0.82), light: V3(1.06, 1.0, 0.88), amount: 0.9)
        },
        look("cyanotype", "청사진", .mono, "시아노타입 인화. 깊은 프러시안 블루.") { c in
            let l = G.mono(c, V3(0.3, 0.6, 0.1)).x
            let dark = V3(0.02, 0.12, 0.3), light = V3(0.9, 0.95, 1.0)
            return G.mix(dark, light, G.smooth(l * 1.05))
        },
    ]

    private static func look(_ id: String, _ name: String, _ cat: LUTCategory, _ note: String, _ f: @escaping (V3) -> V3) -> LUTLook {
        LUTLook(id: id, name: name, category: cat, note: note, transform: f, file: nil)
    }

    // MARK: Imported .cube files

    static var folder: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = support.appendingPathComponent("PhotoFix/LUTs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func userLooks() -> [LUTLook] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension.lowercased() == "cube" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .map { url in
                LUTLook(id: "file:" + url.lastPathComponent, name: url.deletingPathExtension().lastPathComponent,
                        category: .user, note: "가져온 LUT 파일 (\(url.lastPathComponent))", transform: nil, file: url)
            }
    }

    static func look(id: String) -> LUTLook? {
        if id.isEmpty { return nil }
        if let b = builtIn.first(where: { $0.id == id }) { return b }
        if id.hasPrefix("file:") {
            let url = folder.appendingPathComponent(String(id.dropFirst(5)))
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return LUTLook(id: id, name: url.deletingPathExtension().lastPathComponent, category: .user,
                           note: "", transform: nil, file: url)
        }
        return nil
    }

    /// Copies .cube files into the app's LUT folder after checking they parse. Returns the new ids
    /// and the names of files that could not be read.
    static func importFiles(_ urls: [URL]) -> (added: [String], failed: [String]) {
        var added: [String] = [], failed: [String] = []
        for u in urls {
            guard (try? parseCube(Data(contentsOf: u))) != nil else { failed.append(u.lastPathComponent); continue }
            var dest = folder.appendingPathComponent(u.lastPathComponent)
            var n = 2
            while FileManager.default.fileExists(atPath: dest.path) {
                dest = folder.appendingPathComponent("\(u.deletingPathExtension().lastPathComponent) \(n).cube")
                n += 1
            }
            do { try FileManager.default.copyItem(at: u, to: dest); added.append("file:" + dest.lastPathComponent) }
            catch { failed.append(u.lastPathComponent) }
        }
        return (added, failed)
    }

    static func delete(_ look: LUTLook) {
        guard let f = look.file else { return }
        try? FileManager.default.removeItem(at: f)
        lock.lock(); cache.removeValue(forKey: look.id); lock.unlock()
    }

    enum CubeError: Error { case invalid }

    /// Parses an Adobe/Resolve .cube file (3D, or 1D expanded to 3D) into RGBA float cube data.
    static func parseCube(_ data: Data) throws -> (size: Int, rgb: [Float]) {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { throw CubeError.invalid }
        var size3 = 0, size1 = 0
        var dmin = V3(0, 0, 0), dmax = V3(1, 1, 1)
        var values: [Float] = []
        values.reserveCapacity(33 * 33 * 33 * 3)
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let head = parts.first else { continue }
            if let first = Float(head) {
                guard parts.count >= 3, let g = Float(parts[1]), let b = Float(parts[2]) else { throw CubeError.invalid }
                values.append(first); values.append(g); values.append(b)
                continue
            }
            switch head.uppercased() {
            case "LUT_3D_SIZE": size3 = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
            case "LUT_1D_SIZE": size1 = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
            case "DOMAIN_MIN":
                if parts.count >= 4, let r = Double(parts[1]), let g = Double(parts[2]), let b = Double(parts[3]) { dmin = V3(r, g, b) }
            case "DOMAIN_MAX":
                if parts.count >= 4, let r = Double(parts[1]), let g = Double(parts[2]), let b = Double(parts[3]) { dmax = V3(r, g, b) }
            default: continue   // TITLE, LUT_3D_INPUT_RANGE, etc.
            }
        }
        // Output values are plain colours; DOMAIN only describes the input axes, which we assume
        // to be 0…1. Rescale if a file declares another domain.
        let span = dmax - dmin
        let needsDomain = dmin != V3(0, 0, 0) || dmax != V3(1, 1, 1)

        if size3 >= 2 {
            guard values.count == size3 * size3 * size3 * 3 else { throw CubeError.invalid }
            if needsDomain { // resample onto a 0…1 grid
                let src = values
                return (size3, sampleGrid(size3) { p in
                    let q = simd_clamp((p - dmin) / span, V3(repeating: 0), V3(repeating: 1))
                    return trilinear(src, size3, q)
                })
            }
            return (size3, values)
        }
        if size1 >= 2 {
            guard values.count == size1 * 3 else { throw CubeError.invalid }
            func lookup(_ x: Double, _ ch: Int) -> Double {
                let t = min(1, max(0, (x - dmin[ch]) / span[ch])) * Double(size1 - 1)
                let i = min(size1 - 2, Int(t)), f = t - Double(i)
                return Double(values[i * 3 + ch]) * (1 - f) + Double(values[(i + 1) * 3 + ch]) * f
            }
            return (cubeSize, sampleGrid(cubeSize) { p in V3(lookup(p.x, 0), lookup(p.y, 1), lookup(p.z, 2)) })
        }
        throw CubeError.invalid
    }

    /// Evaluates `f` on an n³ grid in .cube order (red fastest), returning RGB triples.
    private static func sampleGrid(_ n: Int, _ f: (V3) -> V3) -> [Float] {
        var out = [Float](repeating: 0, count: n * n * n * 3)
        let d = Double(n - 1)
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            let v = f(V3(Double(r) / d, Double(g) / d, Double(b) / d))
            let i = ((b * n + g) * n + r) * 3
            out[i] = Float(v.x); out[i + 1] = Float(v.y); out[i + 2] = Float(v.z)
        } } }
        return out
    }

    private static func trilinear(_ rgb: [Float], _ n: Int, _ p: V3) -> V3 {
        let s = p * Double(n - 1)
        let i0 = SIMD3<Int>(min(n - 2, Int(s.x)), min(n - 2, Int(s.y)), min(n - 2, Int(s.z)))
        let f = s - V3(Double(i0.x), Double(i0.y), Double(i0.z))
        func at(_ r: Int, _ g: Int, _ b: Int) -> V3 {
            let i = ((b * n + g) * n + r) * 3
            return V3(Double(rgb[i]), Double(rgb[i + 1]), Double(rgb[i + 2]))
        }
        let c00 = G.mix(at(i0.x, i0.y, i0.z), at(i0.x + 1, i0.y, i0.z), f.x)
        let c10 = G.mix(at(i0.x, i0.y + 1, i0.z), at(i0.x + 1, i0.y + 1, i0.z), f.x)
        let c01 = G.mix(at(i0.x, i0.y, i0.z + 1), at(i0.x + 1, i0.y, i0.z + 1), f.x)
        let c11 = G.mix(at(i0.x, i0.y + 1, i0.z + 1), at(i0.x + 1, i0.y + 1, i0.z + 1), f.x)
        return G.mix(G.mix(c00, c10, f.y), G.mix(c01, c11, f.y), f.z)
    }

    // MARK: Cube data for Core Image

    /// Full-strength RGB cube per look, cached.
    private static var cache: [String: (size: Int, rgb: [Float])] = [:]
    private static var mixed: (key: String, size: Int, data: Data)?
    private static let lock = NSLock()

    private static func baseCube(_ look: LUTLook) -> (size: Int, rgb: [Float])? {
        lock.lock()
        if let c = cache[look.id] { lock.unlock(); return c }
        lock.unlock()
        var result: (size: Int, rgb: [Float])?
        if let f = look.transform {
            result = (cubeSize, sampleGrid(cubeSize) { G.clamp(f($0)) })
        } else if let url = look.file, let data = try? Data(contentsOf: url), var parsed = try? parseCube(data) {
            if parsed.size > 64 {  // Core Image's cube limit; resample
                let src = parsed
                parsed = (64, sampleGrid(64) { trilinear(src.rgb, src.size, $0) })
            }
            result = parsed
        }
        if let result { lock.lock(); cache[look.id] = result; lock.unlock() }
        return result
    }

    /// RGBA float cube data blended with identity by `amount` (0…1).
    static func cube(id: String, amount: Double) -> (size: Int, data: Data)? {
        let key = "\(id)@\(amount)"
        lock.lock()
        if let m = mixed, m.key == key { lock.unlock(); return (m.size, m.data) }
        lock.unlock()
        guard let lk = look(id: id), let base = baseCube(lk) else { return nil }
        let n = base.size
        let a = Float(min(1, max(0, amount)))
        let d = Float(n - 1)
        var buf = [Float](repeating: 1, count: n * n * n * 4)
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            let i = (b * n + g) * n + r
            let id3 = (Float(r) / d, Float(g) / d, Float(b) / d)
            buf[i * 4] = id3.0 + (base.rgb[i * 3] - id3.0) * a
            buf[i * 4 + 1] = id3.1 + (base.rgb[i * 3 + 1] - id3.1) * a
            buf[i * 4 + 2] = id3.2 + (base.rgb[i * 3 + 2] - id3.2) * a
        } } }
        let data = buf.withUnsafeBufferPointer { Data(buffer: $0) }
        lock.lock(); mixed = (key, n, data); lock.unlock()
        return (n, data)
    }

    static func apply(_ img: CIImage, id: String, amount: Double) -> CIImage {
        guard amount > 0, let cube = cube(id: id, amount: amount) else { return img }
        return img.applyingFilter("CIColorCubeWithColorSpace", parameters: [
            "inputCubeDimension": cube.size,
            "inputCubeData": cube.data,
            "inputColorSpace": Renderer.colorSpace,
        ])
    }
}
