import SwiftUI
import AppKit
import CoreImage
import UniformTypeIdentifiers

// MARK: - Modules & tools

enum Module: String, CaseIterable, Identifiable {
    case library, develop, edit
    var id: String { rawValue }
    var label: String {
        switch self {
        case .library: return "고르기"
        case .develop: return "다듬기"
        case .edit: return "꾸미기"
        }
    }
    /// What the mode is for, in plain words.
    var caption: String {
        switch self {
        case .library: return "사진 정리·별점"
        case .develop: return "빛과 색 보정"
        case .edit: return "지우기·그리기·글자"
        }
    }
    var symbol: String {
        switch self {
        case .library: return "rectangle.grid.2x2"
        case .develop: return "dial.medium"
        case .edit: return "scribble.variable"
        }
    }
}

enum Tool: String, CaseIterable, Identifiable {
    case heal, brush, eraser, move, text, crop, eyedropper, hand
    var id: String { rawValue }

    /// Short name shown under the toolbar icon.
    var name: String {
        switch self {
        case .heal: return "흠집 지우기"
        case .move: return "이동"
        case .hand: return "화면 이동"
        case .brush: return "브러시"
        case .eraser: return "지우개"
        case .text: return "글자"
        case .eyedropper: return "색 추출"
        case .crop: return "자르기"
        }
    }
    var label: String { "\(name) (\(String(key).uppercased()))" }

    /// One-line, beginner-friendly instruction shown in the hint bar.
    var hint: String {
        switch self {
        case .heal: return "지우고 싶은 잡티·먼지·전선 위를 브러시로 칠하세요. 손을 떼면 주변 질감으로 자연스럽게 채워집니다."
        case .move: return "선택한 레이어를 드래그해서 옮깁니다."
        case .hand: return "드래그해서 확대된 사진을 이리저리 움직입니다."
        case .brush: return "드래그해서 그림을 그립니다. 색은 도구 막대 오른쪽 끝 색상 칸에서 고르세요."
        case .eraser: return "드래그해서 선택한 레이어의 일부를 지웁니다."
        case .text: return "사진 위를 클릭하면 그 자리에 글자를 넣을 수 있습니다."
        case .eyedropper: return "사진을 클릭하면 그 지점의 색이 브러시 색으로 지정됩니다."
        case .crop: return "남길 영역을 드래그로 선택한 뒤 Return 키나 '자르기 적용'을 누르세요."
        }
    }
    var symbol: String {
        switch self {
        case .heal: return "bandage"
        case .move: return "arrow.up.and.down.and.arrow.left.and.right"
        case .hand: return "hand.raised"
        case .brush: return "paintbrush.pointed"
        case .eraser: return "eraser"
        case .text: return "textformat"
        case .eyedropper: return "eyedropper"
        case .crop: return "crop"
        }
    }
    var key: Character {
        switch self {
        case .heal: return "j"
        case .move: return "v"
        case .hand: return "h"
        case .brush: return "b"
        case .eraser: return "e"
        case .text: return "t"
        case .eyedropper: return "i"
        case .crop: return "c"
        }
    }
    var usesBrush: Bool { self == .brush || self == .eraser || self == .heal }
}

enum BlendMode: String, CaseIterable, Identifiable, Codable {
    case normal, multiply, screen, overlay, softLight, hardLight, darken, lighten, difference, color, luminosity
    var id: String { rawValue }
    var label: String {
        switch self {
        case .normal: return "표준"
        case .multiply: return "곱하기"
        case .screen: return "스크린"
        case .overlay: return "오버레이"
        case .softLight: return "소프트 라이트"
        case .hardLight: return "하드 라이트"
        case .darken: return "어둡게"
        case .lighten: return "밝게"
        case .difference: return "차이"
        case .color: return "색상"
        case .luminosity: return "광도"
        }
    }
    var filterName: String? {
        switch self {
        case .normal: return nil
        case .multiply: return "CIMultiplyBlendMode"
        case .screen: return "CIScreenBlendMode"
        case .overlay: return "CIOverlayBlendMode"
        case .softLight: return "CISoftLightBlendMode"
        case .hardLight: return "CIHardLightBlendMode"
        case .darken: return "CIDarkenBlendMode"
        case .lighten: return "CILightenBlendMode"
        case .difference: return "CIDifferenceBlendMode"
        case .color: return "CIColorBlendMode"
        case .luminosity: return "CILuminosityBlendMode"
        }
    }
}

// MARK: - Layer

struct Layer: Identifiable {
    var id = UUID()
    var name: String
    var image: CGImage { didSet { thumb = Renderer.thumbnail(of: image, maxEdge: 96) } }
    var opacity: Double = 1
    var blend: BlendMode = .normal
    var visible = true
    private(set) var thumb: CGImage?

    init(name: String, image: CGImage) {
        self.name = name
        self.image = image
        self.thumb = Renderer.thumbnail(of: image, maxEdge: 96)
    }

    func copy(named newName: String? = nil) -> Layer {
        var l = Layer(name: newName ?? name, image: image)
        l.opacity = opacity
        l.blend = blend
        l.visible = visible
        return l
    }
}

// MARK: - Develop settings (non-destructive)

struct DevelopSettings: Codable, Equatable {
    var exposure = 0.0
    var contrast = 0.0
    var highlights = 0.0
    var shadows = 0.0
    var whites = 0.0
    var blacks = 0.0

    var temperature = 0.0
    var tint = 0.0
    var vibrance = 0.0
    var saturation = 0.0
    var mono = false

    var curveDarks = 0.0
    var curveMids = 0.0
    var curveLights = 0.0

    var hslHue = [Double](repeating: 0, count: 8)
    var hslSat = [Double](repeating: 0, count: 8)
    var hslLum = [Double](repeating: 0, count: 8)

    var clarity = 0.0
    var dehaze = 0.0
    var sharpen = 0.0
    var noise = 0.0

    var vignette = 0.0
    var grain = 0.0
    var fade = 0.0
    var straighten = 0.0

    // Lens corrections
    var caRed = 0.0        // lateral CA: red/cyan channel scale
    var caBlue = 0.0       // lateral CA: blue/yellow channel scale
    var defringe = 0.0     // purple/green edge fringe removal
    var distortion = 0.0   // + corrects barrel, - corrects pincushion

    // LUT look ("" = none). Built-in id, or "file:<name>.cube" for an imported file.
    var lut = ""
    var lutAmount = 100.0

    // Skin-aware portrait retouch (applied only where skin is detected by colour).
    var skinSmooth = 0.0   // soften skin texture / blemishes
    var skinEven = 0.0     // even out blotchy skin (reduce redness/saturation variance)
    var skinTone = 0.0     // cooler (−) ↔ warmer (+) skin
    var skinBright = 0.0   // darken (−) ↔ brighten (+) skin
    var skinNeutral: Bool { skinSmooth == 0 && skinEven == 0 && skinTone == 0 && skinBright == 0 }

    // Local adjustments (radial / linear masks).
    var masks: [LocalMask] = []
    var masksNeutral: Bool { !masks.contains { $0.isActive } }

    // Colour grading (3-way): per-zone hue (0…360), strength (0…100), brightness (−100…100).
    var gradeShadowH = 0.0, gradeShadowS = 0.0, gradeShadowL = 0.0
    var gradeMidH = 0.0, gradeMidS = 0.0, gradeMidL = 0.0
    var gradeHighH = 0.0, gradeHighS = 0.0, gradeHighL = 0.0
    var gradeBlend = 50.0
    var gradeNeutral: Bool {
        gradeShadowS == 0 && gradeMidS == 0 && gradeHighS == 0 &&
        gradeShadowL == 0 && gradeMidL == 0 && gradeHighL == 0
    }

    // Freeform tone curves: master (all channels) plus per-channel R/G/B.
    var curveMaster: [CurvePt] = []
    var curveR: [CurvePt] = []
    var curveG: [CurvePt] = []
    var curveB: [CurvePt] = []
    var curvesNeutral: Bool {
        curveMaster.isIdentityCurve && curveR.isIdentityCurve && curveG.isIdentityCurve && curveB.isIdentityCurve
    }

    var isDefault: Bool { self == DevelopSettings() }
    var hslNeutral: Bool {
        hslHue.allSatisfy { $0 == 0 } && hslSat.allSatisfy { $0 == 0 } && hslLum.allSatisfy { $0 == 0 }
    }

    static func make(_ f: (inout DevelopSettings) -> Void) -> DevelopSettings {
        var s = DevelopSettings()
        f(&s)
        return s
    }
}

enum HSLBand: Int, CaseIterable, Identifiable {
    case red, orange, yellow, green, aqua, blue, purple, magenta
    var id: Int { rawValue }
    var label: String {
        ["빨강", "주황", "노랑", "초록", "청록", "파랑", "보라", "자홍"][rawValue]
    }
    var color: Color {
        let hues: [Double] = [0, 30, 60, 120, 180, 240, 270, 300]
        return Color(hue: hues[rawValue] / 360, saturation: 0.8, brightness: 0.95)
    }
}

struct Preset: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var settings: DevelopSettings

    static let builtIn: [Preset] = [
        Preset(name: "선명하게", settings: .make { $0.contrast = 20; $0.vibrance = 35; $0.clarity = 15; $0.saturation = 8 }),
        Preset(name: "흑백 클래식", settings: .make { $0.mono = true; $0.contrast = 25; $0.clarity = 10; $0.hslLum[1] = 15 }),
        Preset(name: "흑백 소프트", settings: .make { $0.mono = true; $0.contrast = -10; $0.fade = 30; $0.grain = 20 }),
        Preset(name: "따뜻한 오후", settings: .make { $0.temperature = 25; $0.tint = 5; $0.vibrance = 15; $0.highlights = -15 }),
        Preset(name: "시원한 아침", settings: .make { $0.temperature = -25; $0.vibrance = 10; $0.exposure = 0.1 }),
        Preset(name: "필름 페이드", settings: .make { $0.fade = 40; $0.contrast = -15; $0.saturation = -15; $0.grain = 25; $0.vignette = -15 }),
        Preset(name: "시네마틱", settings: .make {
            $0.contrast = 15; $0.highlights = -30; $0.shadows = 20; $0.temperature = -8
            $0.hslSat[1] = 15; $0.hslHue[5] = -15; $0.hslHue[4] = -20; $0.vignette = -20; $0.fade = 10
        }),
        Preset(name: "매트 인물", settings: .make { $0.fade = 25; $0.clarity = -15; $0.highlights = -20; $0.hslLum[1] = 15; $0.vibrance = -5 }),
        Preset(name: "드라마틱", settings: .make { $0.clarity = 40; $0.contrast = 30; $0.dehaze = 20; $0.vignette = -30; $0.saturation = -10 }),
        Preset(name: "HDR 룩", settings: .make { $0.highlights = -70; $0.shadows = 70; $0.clarity = 35; $0.vibrance = 25 }),
    ]
}

struct Histogram {
    var r: [Float]
    var g: [Float]
    var b: [Float]
    var l: [Float]
    var mean: Double
    var low: Double
    var high: Double
}

struct TextRequest: Identifiable {
    let id = UUID()
    let point: CGPoint
}

// MARK: - Filters (destructive, per layer)

enum FilterKind: String, CaseIterable, Identifiable {
    case gaussianBlur, motionBlur, unsharp, pixellate, crystallize, pointillize, noise, posterize, edges, sepia, invert, twirl, bloom, comic
    var id: String { rawValue }

    var label: String {
        switch self {
        case .gaussianBlur: return "가우시안 흐림"
        case .motionBlur: return "동작 흐림"
        case .unsharp: return "언샤프 마스크"
        case .pixellate: return "모자이크"
        case .crystallize: return "크리스탈화"
        case .pointillize: return "점묘화"
        case .noise: return "노이즈 추가"
        case .posterize: return "포스터화"
        case .edges: return "가장자리 찾기"
        case .sepia: return "세피아"
        case .invert: return "반전"
        case .twirl: return "돌리기"
        case .bloom: return "블룸 (빛 번짐)"
        case .comic: return "만화 효과"
        }
    }

    /// (range, default, label) – nil when the filter has no parameter.
    var parameter: (ClosedRange<Double>, Double, String)? {
        switch self {
        case .gaussianBlur: return (0...100, 8, "반경")
        case .motionBlur: return (0...150, 20, "거리")
        case .unsharp: return (0...3, 0.8, "양")
        case .pixellate: return (2...120, 16, "셀 크기")
        case .crystallize: return (2...120, 15, "셀 크기")
        case .pointillize: return (2...60, 8, "점 크기")
        case .noise: return (0...100, 20, "양")
        case .posterize: return (2...30, 6, "단계")
        case .edges: return (0...10, 3, "강도")
        case .sepia: return (0...1, 0.8, "강도")
        case .twirl: return (-6...6, 2, "각도")
        case .bloom: return (0...1, 0.6, "강도")
        case .invert, .comic: return nil
        }
    }

    func apply(_ input: CIImage, amount a: Double) -> CIImage {
        let extent = input.extent
        let center = CIVector(x: extent.midX, y: extent.midY)
        let clamped = input.clampedToExtent()
        let out: CIImage
        switch self {
        case .gaussianBlur:
            out = clamped.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: a])
        case .motionBlur:
            out = clamped.applyingFilter("CIMotionBlur", parameters: [kCIInputRadiusKey: a, kCIInputAngleKey: 0])
        case .unsharp:
            out = clamped.applyingFilter("CIUnsharpMask", parameters: [kCIInputRadiusKey: 3.0, kCIInputIntensityKey: a])
        case .pixellate:
            out = clamped.applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: a, kCIInputCenterKey: center])
        case .crystallize:
            out = clamped.applyingFilter("CICrystallize", parameters: [kCIInputRadiusKey: a, kCIInputCenterKey: center])
        case .pointillize:
            out = clamped.applyingFilter("CIPointillize", parameters: [kCIInputRadiusKey: a, kCIInputCenterKey: center])
        case .noise:
            out = Develop.grain(input, amount: a / 100 * 1.4, scale: 1)
        case .posterize:
            out = input.applyingFilter("CIColorPosterize", parameters: ["inputLevels": a])
        case .edges:
            out = clamped.applyingFilter("CIEdges", parameters: [kCIInputIntensityKey: a])
        case .sepia:
            out = input.applyingFilter("CISepiaTone", parameters: [kCIInputIntensityKey: a])
        case .invert:
            out = input.applyingFilter("CIColorInvert")
        case .twirl:
            out = clamped.applyingFilter("CITwirlDistortion", parameters: [
                kCIInputCenterKey: center,
                kCIInputRadiusKey: min(extent.width, extent.height) * 0.45,
                kCIInputAngleKey: a * .pi,
            ])
        case .bloom:
            out = clamped.applyingFilter("CIBloom", parameters: [kCIInputRadiusKey: max(extent.width, extent.height) * 0.01, kCIInputIntensityKey: a])
        case .comic:
            out = clamped.applyingFilter("CIComicEffect")
        }
        return out.cropped(to: extent)
    }
}

enum ExportFormat: String, CaseIterable, Identifiable {
    case jpeg, png, tiff, heic
    var id: String { rawValue }
    var label: String { rawValue.uppercased() }
    var ext: String { self == .jpeg ? "jpg" : rawValue }
    var utType: UTType {
        switch self {
        case .jpeg: return .jpeg
        case .png: return .png
        case .tiff: return .tiff
        case .heic: return .heic
        }
    }
    var lossy: Bool { self == .jpeg || self == .heic }
}

