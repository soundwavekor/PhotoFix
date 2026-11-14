import SwiftUI
import AppKit

@main
struct PhotoFixApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var state = AppState.shared

    var body: some Scene {
        WindowGroup("PhotoFix") {
            MainView()
                .environmentObject(state)
                .frame(minWidth: 1100, minHeight: 680)
                .tint(Theme.accent)
        }
        .commands { AppCommands(state: state) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) { AppState.shared.flushSaves() }
    func application(_ application: NSApplication, open urls: [URL]) {
        AppState.shared.importURLs(urls)
    }
}

struct AppCommands: Commands {
    @ObservedObject var state: AppState

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("빈 캔버스…") { state.showNewCanvas = true }.keyboardShortcut("n")
            Button("사진 가져오기…") { state.importPanel() }.keyboardShortcut("i", modifiers: [.command, .shift])
            Button("이미지를 레이어로 가져오기…") { state.importAsLayer() }.disabled(state.current == nil)
            Divider()
            Button("저장하기…") { state.showExport = true }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(state.photos.isEmpty)
        }
        CommandGroup(replacing: .undoRedo) {
            Button("실행 취소") { state.current?.undo() }.keyboardShortcut("z")
            Button("다시 실행") { state.current?.redo() }.keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("보정 값 복사") { state.copySettings() }.keyboardShortcut("c", modifiers: [.command, .shift])
            Button("보정 값 붙여넣기") { state.pasteSettings() }.keyboardShortcut("v", modifiers: [.command, .shift])
        }
        CommandMenu("이미지") {
            Button("시계 방향 90° 회전") { state.current?.rotate(clockwise: true) }.keyboardShortcut("]")
            Button("반시계 방향 90° 회전") { state.current?.rotate(clockwise: false) }.keyboardShortcut("[")
            Button("가로로 뒤집기") { state.current?.flip(horizontal: true) }
            Button("세로로 뒤집기") { state.current?.flip(horizontal: false) }
            Divider()
            Button("자동 톤") { state.current?.autoTone() }.keyboardShortcut("u", modifiers: [.command, .shift])
            Button("보정 처음으로") { state.current?.checkpoint(); state.current?.develop = DevelopSettings() }
            Divider()
            Button("이 보정을 보이는 사진 전체에 적용") {
                if let c = state.current { state.applyDevelopToVisible(from: c) }
            }
            .disabled(state.current == nil || state.visiblePhotos.count < 2)
        }
        CommandMenu("레이어") {
            Button("새 레이어") { state.current?.addLayer() }.keyboardShortcut("n", modifiers: [.command, .shift])
            Button("레이어 복제") { state.current?.duplicateLayer() }.keyboardShortcut("j")
            Button("레이어 삭제") { state.current?.deleteLayer() }
            Divider()
            Button("아래 레이어와 병합") { state.current?.mergeDown() }.keyboardShortcut("e")
            Button("이미지 병합") { state.current?.flatten() }
        }
        CommandMenu("필터") {
            ForEach(FilterKind.allCases) { k in
                Button(k.label + (k.parameter == nil ? "" : "…")) {
                    if k.parameter == nil { state.current?.applyFilter(k, amount: 0) } else { state.pendingFilter = k }
                }
            }
        }
        CommandGroup(replacing: .help) {
            Button("PhotoFix 사용 안내") { state.showWelcome = true }
        }
        CommandGroup(before: .toolbar) {
            Button("고르기") { state.module = .library }.keyboardShortcut("1")
            Button("다듬기") { state.module = .develop }.keyboardShortcut("2")
            Button("꾸미기") { state.module = .edit }.keyboardShortcut("3")
            Divider()
            Button("확대") { state.zoomBy(1.25) }.keyboardShortcut("=")
            Button("축소") { state.zoomBy(0.8) }.keyboardShortcut("-")
            Button("화면에 맞추기") { state.zoomFit() }.keyboardShortcut("0")
            Button("실제 픽셀 (100%)") { state.zoomActual() }.keyboardShortcut("1", modifiers: [.command, .option])
            Divider()
        }
    }
}
