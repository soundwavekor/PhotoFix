import Foundation
import CoreGraphics
import CoreImage
import AppKit

// Standalone regression tests for PhotoFix's pure logic (no Xcode/SPM needed).
// Run with ./test.sh — it compiles the app sources (minus App.swift) together with this file.

// MARK: - Tiny assert framework

final class T {
    static var failures = 0
    static var checks = 0

    static func ok(_ cond: Bool, _ msg: String) {
        checks += 1
        if cond { print("  ✓ \(msg)") } else { failures += 1; print("  ✗ \(msg)") }
    }
    static func near(_ a: Double, _ b: Double, _ tol: Double, _ msg: String) {
        ok(abs(a - b) <= tol, "\(msg)  (\(String(format: "%.4f", a)) ≈ \(String(format: "%.4f", b)))")
    }
    static func section(_ name: String) { print("▶ \(name)") }
}

@main struct Runner {
    static func main() {
        testHSLRoundTrip()
        testCubeParser()
        testLUTApply()
        testProjectRoundTrip()
        testExportColorSpace()
        testExportNaming()
        testDevelopSettings()
        testSkinMask()
        testLocalMasks()
        testColorGrade()
        testCurves()
        testCropMath()
        testBatchApply()

        print("")
        if T.failures == 0 {
            print("✅ 전체 통과: \(T.checks)개 검사")
            exit(0)
        } else {
            print("❌ 실패 \(T.failures) / \(T.checks)")
            exit(1)
        }
    }

    // MARK: HSL

    static func testHSLRoundTrip() {
        T.section("HSL 왕복 변환")
        let colors: [(Double, Double, Double)] = [(0.8, 0.2, 0.3), (0.1, 0.6, 0.9), (0.5, 0.5, 0.5), (0, 0, 0), (1, 1, 1), (0.3, 0.7, 0.2)]
        for (r, g, b) in colors {
            let (h, s, l) = HSLCube.rgbToHsl(r, g, b)
            let (r2, g2, b2) = HSLCube.hslToRgb(h, s, l)
            T.near(r2, r, 0.002, "R 보존")
            T.near(g2, g, 0.002, "G 보존")
            T.near(b2, b, 0.002, "B 보존")
        }
    }

    // MARK: .cube parser

    static func testCubeParser() {
        T.section(".cube 파서")
        // 3D 항등 큐브 (크기 2)
        var s = "TITLE \"id\"\nLUT_3D_SIZE 2\n"
        for b in 0..<2 { for g in 0..<2 { for r in 0..<2 { s += "\(r) \(g) \(b)\n" } } }
        if let (size, rgb) = try? LUTLibrary.parseCube(Data(s.utf8)) {
            T.ok(size == 2, "3D 크기 파싱")
            T.ok(rgb.count == 2 * 2 * 2 * 3, "3D 값 개수")
            T.near(Double(rgb[0]), 0, 0.001, "첫 샘플 (0,0,0)")
            T.near(Double(rgb[rgb.count - 1]), 1, 0.001, "끝 샘플 (1,1,1)")
        } else { T.ok(false, "3D 큐브 파싱 실패") }

        // 1D 큐브 → 3D로 확장
        let oneD = "LUT_1D_SIZE 2\n0 0 0\n1 1 1\n"
        if let (size, _) = try? LUTLibrary.parseCube(Data(oneD.utf8)) {
            T.ok(size == LUTLibrary.cubeSize, "1D → 3D 확장 크기")
        } else { T.ok(false, "1D 큐브 파싱 실패") }

        // DOMAIN이 선언된 큐브도 파싱되는지
        var dom = "LUT_3D_SIZE 2\nDOMAIN_MIN 0 0 0\nDOMAIN_MAX 1 1 1\n"
        for b in 0..<2 { for g in 0..<2 { for r in 0..<2 { dom += "\(r) \(g) \(b)\n" } } }
        T.ok((try? LUTLibrary.parseCube(Data(dom.utf8))) != nil, "DOMAIN 선언 큐브 파싱")

        // 잘못된 파일은 거부
        T.ok((try? LUTLibrary.parseCube(Data("hello\n1 2\n".utf8))) == nil, "깨진 파일 거부")
        T.ok((try? LUTLibrary.parseCube(Data("LUT_3D_SIZE 2\n0 0 0\n".utf8))) == nil, "값 부족 큐브 거부")
    }

    // MARK: LUT application

    static func testLUTApply() {
        T.section("LUT 적용")
        let img = CIImage(cgImage: Renderer.blank(CGSize(width: 8, height: 8), fill: CGColor(red: 0.6, green: 0.3, blue: 0.2, alpha: 1)))
        // amount 0 이면 원본 그대로 (항등)
        let zero = LUTLibrary.apply(img, id: "trix", amount: 0)
        T.ok(zero === img, "강도 0은 원본 반환")
        // 흑백 LUT는 R=G=B 로 만든다
        let mono = LUTLibrary.apply(img, id: "trix", amount: 1)
        if let cg = Renderer.cgImage(mono, rect: img.extent),
           let ctx = Renderer.makeContext(CGSize(width: cg.width, height: cg.height)) {
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
            T.ok(abs(Int(p[0]) - Int(p[1])) <= 2 && abs(Int(p[1]) - Int(p[2])) <= 2, "흑백 LUT는 회색(R≈G≈B)")
        } else { T.ok(false, "흑백 LUT 렌더 실패") }
        // 없는 id 는 원본
        T.ok(LUTLibrary.apply(img, id: "존재안함", amount: 1) === img, "없는 LUT는 원본 반환")
    }

    // MARK: Project persistence

    static func testProjectRoundTrip() {
        T.section("편집 영속화 (레이어 저장/복원)")
        let src = URL(fileURLWithPath: "/tmp/photofix-자가테스트-\(UUID().uuidString).jpg")
        let size = CGSize(width: 24, height: 18)
        var l1 = Layer(name: "오버레이", image: Renderer.blank(size, fill: CGColor(red: 0, green: 0, blue: 1, alpha: 1)))
        l1.opacity = 0.4; l1.blend = .screen
        let dev = DevelopSettings.make { $0.contrast = 10; $0.lut = "portra"; $0.lutAmount = 70 }
        let snap = Project.Snapshot(source: src, layers: [Layer(name: "배경", image: Renderer.blank(size, fill: .white)), l1],
                                    size: size, selected: l1.id, develop: dev)
        T.ok(Project.save(snap), "사이드카 저장")
        T.ok(Project.exists(for: src), "사이드카 존재")
        if let r = Project.load(for: src) {
            T.ok(r.layers.count == 2, "레이어 수 보존")
            T.near(r.layers[1].opacity, 0.4, 0.001, "불투명도 보존")
            T.ok(r.layers[1].blend == .screen, "블렌드 보존")
            T.ok(r.selected == l1.id, "선택 레이어 보존")
            T.ok(r.develop.lut == "portra" && r.develop.contrast == 10, "보정값 보존")
        } else { T.ok(false, "사이드카 복원 실패") }
        Project.delete(for: src)
        T.ok(!Project.exists(for: src), "삭제 확인")
    }

    // MARK: Export color space

    static func testExportColorSpace() {
        T.section("내보내기 색 프로파일")
        let layer = Layer(name: "배경", image: Renderer.blank(CGSize(width: 10, height: 10), fill: CGColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1)))
        let dev = DevelopSettings.make { $0.vibrance = 30 }
        let sRGB = PhotoDocument.renderFinal(layers: [layer], size: CGSize(width: 10, height: 10), settings: dev, maxEdge: nil)
        T.ok(sRGB?.colorSpace?.name == CGColorSpace.sRGB as CFString, "기본은 sRGB 태그")
        let p3cs = CGColorSpace(name: CGColorSpace.displayP3)!
        let p3 = PhotoDocument.renderFinal(layers: [layer], size: CGSize(width: 10, height: 10), settings: dev, maxEdge: nil, colorSpace: p3cs)
        T.ok(p3?.colorSpace?.name == CGColorSpace.displayP3 as CFString, "P3 선택 시 P3 태그")
    }

    // MARK: Export naming

    static func testExportNaming() {
        T.section("내보내기 파일명 중복 처리")
        let out = ExportNaming.dedupe(["사진", "사진", "풍경", "사진", "풍경"])
        T.ok(out == ["사진", "사진-2", "풍경", "사진-3", "풍경-2"], "중복에 -2, -3 … 부여 (\(out.joined(separator: ", ")))")
    }

    // MARK: Develop settings

    static func testDevelopSettings() {
        T.section("보정 설정")
        T.ok(DevelopSettings().isDefault, "기본값은 isDefault")
        var d = DevelopSettings(); d.exposure = 1
        T.ok(!d.isDefault, "변경 후 non-default")
        d.temperature = 20; d.tint = 5
        let stripped = d.withoutRawStage
        T.ok(stripped.exposure == 0 && stripped.temperature == 0 && stripped.tint == 0, "RAW 단계 값 제거")
        T.ok(d.lut == "" && d.lutAmount == 100, "LUT 기본값")
        T.ok(DevelopSettings().skinNeutral, "피부 기본값은 skinNeutral")
        var k = DevelopSettings(); k.skinSmooth = 30
        T.ok(!k.skinNeutral, "피부 값 변경 후 non-neutral")
    }

    // MARK: Skin mask

    static func testSkinMask() {
        T.section("피부 마스크 선택성")
        func mean(_ r: Double, _ g: Double, _ b: Double) -> Int {
            let img = CIImage(cgImage: Renderer.blank(CGSize(width: 6, height: 6), fill: CGColor(red: r, green: g, blue: b, alpha: 1)))
            let mask = img.applyingFilter("CIColorCubeWithColorSpace", parameters: [
                "inputCubeDimension": SkinCube.size, "inputCubeData": SkinCube.data, "inputColorSpace": Renderer.colorSpace])
            let cg = Renderer.cgImage(mask, rect: img.extent)!
            let c = Renderer.makeContext(CGSize(width: 6, height: 6))!
            c.draw(cg, in: CGRect(x: 0, y: 0, width: 6, height: 6))
            let p = c.data!.assumingMemoryBound(to: UInt8.self)
            return (Int(p[0]) + Int(p[1]) + Int(p[2])) / 3
        }
        T.ok(mean(0.86, 0.66, 0.54) > 150, "피부색 → 마스크 밝음")
        T.ok(mean(0.45, 0.60, 0.90) < 20, "하늘색 → 마스크 어두움")
        T.ok(mean(0.30, 0.55, 0.25) < 20, "초록잎 → 마스크 어두움")
        // 피부 보정이 비피부(하늘)는 바꾸지 않는다
        let sky = Layer(name: "하늘", image: Renderer.blank(CGSize(width: 6, height: 6), fill: CGColor(red: 0.45, green: 0.6, blue: 0.9, alpha: 1)))
        let dev = DevelopSettings.make { $0.skinTone = 60; $0.skinBright = 40; $0.skinSmooth = 50 }
        let before = sky.image
        let after = PhotoDocument.renderFinal(layers: [sky], size: CGSize(width: 6, height: 6), settings: dev, maxEdge: nil)!
        let c1 = Renderer.makeContext(CGSize(width: 6, height: 6))!; c1.draw(before, in: CGRect(x: 0, y: 0, width: 6, height: 6))
        let c2 = Renderer.makeContext(CGSize(width: 6, height: 6))!; c2.draw(after, in: CGRect(x: 0, y: 0, width: 6, height: 6))
        let a = c1.data!.assumingMemoryBound(to: UInt8.self), b = c2.data!.assumingMemoryBound(to: UInt8.self)
        T.ok(abs(Int(a[0]) - Int(b[0])) <= 2 && abs(Int(a[2]) - Int(b[2])) <= 2, "피부 보정이 하늘은 그대로 둠")
    }

    // MARK: Local adjustments

    static func testLocalMasks() {
        T.section("부분 보정(마스크)")
        let W = 60, H = 60
        let gray = CIImage(cgImage: Renderer.blank(CGSize(width: W, height: H), fill: CGColor(gray: 0.5, alpha: 1)))
        func luma(_ ci: CIImage, _ x: Int, _ y: Int) -> Int {
            let cg = Renderer.cgImage(ci, rect: CGRect(x: 0, y: 0, width: W, height: H))!
            let c = Renderer.makeContext(CGSize(width: W, height: H))!
            c.draw(cg, in: CGRect(x: 0, y: 0, width: W, height: H))
            let p = c.data!.assumingMemoryBound(to: UInt8.self) + y * c.bytesPerRow + x * 4
            return (Int(p[0]) + Int(p[1]) + Int(p[2])) / 3
        }
        // 빈 조절은 무시
        T.ok(DevelopSettings().masksNeutral, "마스크 없으면 neutral")
        var withEmpty = DevelopSettings(); withEmpty.masks = [LocalMask(kind: .radial)]
        T.ok(withEmpty.masksNeutral, "조절값 없는 마스크는 neutral")

        // 원형: 중앙만 밝게
        var rad = DevelopSettings()
        var m = LocalMask(kind: .radial); m.radius = 0.4; m.feather = 0.3; m.adjust.exposure = 1.5
        rad.masks = [m]
        T.ok(!rad.masksNeutral, "조절 있는 마스크는 non-neutral")
        let ro = Develop.apply(gray, rad, scale: 1)
        let center = luma(ro, 30, 30), corner = luma(ro, 3, 3)
        T.ok(center > corner + 30, "원형 마스크: 중앙(\(center)) > 모서리(\(corner))")

        // 반전: 모서리만 밝게
        var inv = DevelopSettings(); var mi = m; mi.inverted = true; inv.masks = [mi]
        let io = Develop.apply(gray, inv, scale: 1)
        T.ok(luma(io, 3, 3) > luma(io, 30, 30) + 30, "반전 마스크: 모서리 > 중앙")

        // 비활성 마스크는 효과 없음
        var off = DevelopSettings(); var mo = m; mo.enabled = false; off.masks = [mo]
        T.ok(off.masksNeutral, "꺼진 마스크는 무시(masksNeutral)")

        // 브러시 마스크: 칠한 곳만 선택
        func maskLuma(_ lm: LocalMask, _ x: Int, _ y: Int) -> Int {
            let img = Masking.maskImage(lm, extent: CGRect(x: 0, y: 0, width: W, height: H))
            let cg = Renderer.cgImage(img, rect: CGRect(x: 0, y: 0, width: W, height: H))!
            let c = Renderer.makeContext(CGSize(width: W, height: H))!; c.draw(cg, in: CGRect(x: 0, y: 0, width: W, height: H))
            let p = c.data!.assumingMemoryBound(to: UInt8.self) + y * c.bytesPerRow + x * 4
            return (Int(p[0]) + Int(p[1]) + Int(p[2])) / 3
        }
        var brush = LocalMask(kind: .brush)
        brush.strokes = [BrushStroke(points: (1...9).map { CGPoint(x: 0.2, y: Double($0) / 10) }, radius: 0.05, erase: false)]
        T.ok(maskLuma(brush, 12, 30) > 150, "브러시: 칠한 곳 선택됨")
        T.ok(maskLuma(brush, 48, 30) < 20, "브러시: 안 칠한 곳 제외")
        var emptyBrush = LocalMask(kind: .brush); emptyBrush.adjust.exposure = 2
        T.ok(!emptyBrush.isActive, "스트로크 없는 브러시는 비활성")
        T.ok(brush.strokes.first?.points.count == 9, "브러시 스트로크 점 보존")
    }

    // MARK: Colour grading

    static func testColorGrade() {
        T.section("컬러 그레이딩")
        func rgb(_ v: Double, _ s: DevelopSettings) -> (Int, Int, Int) {
            let img = CIImage(cgImage: Renderer.blank(CGSize(width: 8, height: 8), fill: CGColor(gray: v, alpha: 1)))
            let cg = Renderer.cgImage(Develop.apply(img, s, scale: 1), rect: CGRect(x: 0, y: 0, width: 8, height: 8))!
            let c = Renderer.makeContext(CGSize(width: 8, height: 8))!; c.draw(cg, in: CGRect(x: 0, y: 0, width: 8, height: 8))
            let p = c.data!.assumingMemoryBound(to: UInt8.self)
            return (Int(p[0]), Int(p[1]), Int(p[2]))
        }
        T.ok(DevelopSettings().gradeNeutral, "기본은 gradeNeutral")
        var s = DevelopSettings()
        s.gradeShadowH = 240; s.gradeShadowS = 80   // 그림자 파랑
        s.gradeHighH = 30; s.gradeHighS = 80        // 밝은 영역 주황
        T.ok(!s.gradeNeutral, "조절 후 non-neutral")
        let dark = rgb(0.15, s), bright = rgb(0.85, s)
        T.ok(dark.2 > dark.0 + 30, "그림자 파랑 (B\(dark.2) > R\(dark.0))")
        T.ok(bright.0 > bright.2 + 30, "밝은 영역 주황 (R\(bright.0) > B\(bright.2))")
    }

    // MARK: Tone curves

    static func testCurves() {
        T.section("RGB 곡선")
        // 직선 2점은 항등이어야 한다 (Catmull-Rom 과대진동 회귀 방지)
        let line = [CurvePt(x: 0, y: 0), CurvePt(x: 1, y: 1)]
        T.near(Curves.eval(line, 0.3), 0.3, 0.001, "2점 직선은 정확히 선형")
        T.near(Curves.eval(line, 0.75), 0.75, 0.001, "2점 직선 0.75")
        T.ok([CurvePt]().isIdentityCurve && line.isIdentityCurve, "빈/직선 곡선은 항등")
        T.ok([CurvePt(x: 0, y: 0.2), CurvePt(x: 1, y: 1)].isIdentityCurve == false, "들린 곡선은 비항등")
        // 곡선은 제어점을 지난다
        let c = [CurvePt(x: 0, y: 0), CurvePt(x: 0.5, y: 0.8), CurvePt(x: 1, y: 1)]
        T.near(Curves.eval(c, 0.5), 0.8, 0.001, "제어점 통과")

        func rgb(_ v: Double, _ s: DevelopSettings) -> (Int, Int, Int) {
            let img = CIImage(cgImage: Renderer.blank(CGSize(width: 8, height: 8), fill: CGColor(gray: v, alpha: 1)))
            let cg = Renderer.cgImage(Develop.apply(img, s, scale: 1), rect: CGRect(x: 0, y: 0, width: 8, height: 8))!
            let ctx = Renderer.makeContext(CGSize(width: 8, height: 8))!; ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 8, height: 8))
            let p = ctx.data!.assumingMemoryBound(to: UInt8.self); return (Int(p[0]), Int(p[1]), Int(p[2]))
        }
        T.ok(DevelopSettings().curvesNeutral, "기본은 curvesNeutral")
        var lift = DevelopSettings(); lift.curveMaster = [CurvePt(x: 0, y: 0.3), CurvePt(x: 1, y: 1)]
        T.ok(!lift.curvesNeutral, "곡선 설정 후 non-neutral")
        T.ok(rgb(0.2, lift).0 > rgb(0.2, DevelopSettings()).0 + 20, "마스터 lift가 어두운 톤을 밝힘")
        var redUp = DevelopSettings(); redUp.curveR = [CurvePt(x: 0, y: 0.2), CurvePt(x: 1, y: 1)]
        let r = rgb(0.5, redUp)
        T.ok(r.0 > r.1 + 10 && abs(r.1 - r.2) <= 2, "R 곡선은 R만 올림 (R\(r.0) > G\(r.1)=B\(r.2))")
    }

    // MARK: Crop geometry

    static func testCropMath() {
        T.section("자르기 비율")
        // 가로 긴 캔버스에 1:1 → 세로(높이)에 맞춘 정사각형, 가로 중앙
        let sq = CropMath.centered(ratio: 1, canvas: CGSize(width: 200, height: 100))
        T.near(sq.width, 100, 0.01, "1:1 폭=높이")
        T.near(sq.height, 100, 0.01, "1:1 높이")
        T.near(sq.minX, 50, 0.01, "가로 중앙 정렬")
        T.near(sq.minY, 0, 0.01, "세로 꽉 참")
        // 16:9 는 캔버스보다 더 납작 → 폭에 맞춤
        let wide = CropMath.centered(ratio: 16.0 / 9, canvas: CGSize(width: 200, height: 200))
        T.near(wide.width, 200, 0.01, "16:9 폭 꽉 참")
        T.near(wide.height, 200 * 9 / 16, 0.5, "16:9 높이 비율")
        // 비율 고정 드래그: 결과가 정확히 그 비율
        let d = CropMath.dragRect(start: CGPoint(x: 10, y: 10), current: CGPoint(x: 90, y: 30), ratio: 2, canvas: CGSize(width: 200, height: 200))
        T.ok(d.width > 0 && abs(d.width / d.height - 2) < 0.02, "드래그가 2:1 비율 유지 (\(Int(d.width))×\(Int(d.height)))")
        // 자유 비율은 드래그 사각형 그대로
        let free = CropMath.dragRect(start: CGPoint(x: 10, y: 20), current: CGPoint(x: 60, y: 90), ratio: 0, canvas: CGSize(width: 200, height: 200))
        T.ok(abs(free.width - 50) < 0.01 && abs(free.height - 70) < 0.01, "자유 비율은 드래그 그대로")
        // 캔버스 밖으로 안 나감
        let clip = CropMath.dragRect(start: CGPoint(x: 150, y: 150), current: CGPoint(x: 400, y: 400), ratio: 1, canvas: CGSize(width: 200, height: 200))
        T.ok(clip.maxX <= 200.01 && clip.maxY <= 200.01, "캔버스 경계 안에 유지")
    }

    // MARK: Batch apply

    static func testBatchApply() {
        T.section("일괄 보정 적용")
        func doc() -> PhotoDocument { PhotoDocument(name: "t", size: CGSize(width: 10, height: 10), background: CGColor(gray: 1, alpha: 1)) }
        let a = doc(), b = doc(), c = doc()
        var s = DevelopSettings(); s.contrast = 33; s.lut = "velvia"; s.gradeHighH = 30; s.gradeHighS = 50
        let n = AppState.applyDevelop(s, to: [a, b, c])
        T.ok(n == 3, "3장에 적용 반환값")
        T.ok(a.develop.contrast == 33 && b.develop.lut == "velvia" && c.develop.gradeHighS == 50, "모든 사진에 보정 복사")
        // 각 사진 되돌리기 가능
        T.ok(a.canUndo && b.canUndo, "적용 후 되돌리기 가능")
        a.undo()
        T.ok(a.develop.contrast == 0, "되돌리면 원복")
        T.ok(b.develop.contrast == 33, "다른 사진은 영향 없음")
    }
}
