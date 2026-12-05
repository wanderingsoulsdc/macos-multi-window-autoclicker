import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let notifications = RunNotifications.shared
    var workspace: WorkspaceModel?
    var showMainWindow: (() -> Void)?
    func applicationWillTerminate(_ notification: Notification) { workspace?.shutdown() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showMainWindow?() }
        return true
    }
}

@main
struct ClickerApp: App {
    @StateObject private var model = WorkspaceModel()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    init() {
        if CommandLine.arguments.contains("--diagnose-target") {
            TargetDiagnostics.printSavedTarget()
            exit(0)
        }
    }
    var body: some Scene {
        Window("Mac多窗口连点器", id: "main") {
            WorkspaceWindowContent(model: model, delegate: delegate)
        }
        .defaultSize(width: 1180, height: 790)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新建窗口标签") { model.newPlan() }.keyboardShortcut("n")
                Button("导入方案…") { model.importPlan() }.keyboardShortcut("o")
                Button("导出方案…") { model.exportPlan() }.keyboardShortcut("s", modifiers: [.command, .shift])
            }
            CommandMenu("运行") {
                Button("启动当前方案") { model.start() }.disabled(model.engine.state.busy)
                Button("全部暂停 / 继续  ⌃⌘P") { model.togglePauseAll() }
                Button("全部停止  ⌃⌘Esc") { model.stopAll(source: "运行菜单") }
            }
        }
        Window("极简模式", id: "compact") {
            WorkspaceWindowContent(model: model, delegate: delegate, compact: true)
        }
        .windowResizability(.contentSize)
        .commandsRemoved()
        Settings {
            AppSettingsView(model: model)
        }
    }
}

private struct WorkspaceWindowContent: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var model: WorkspaceModel
    let delegate: AppDelegate
    var compact = false

    var body: some View {
        Group {
            if compact {
                CompactWindowView(model: model, engine: model.engine, onExpand: showMain)
            } else {
                MainView(model: model, engine: model.engine) {
                    model.cancelDragPlacement()
                    openWindow(id: "compact")
                    dismissWindow(id: "main")
                }
                .id(model.selectedSessionID)
                .frame(minWidth: 1050, minHeight: 700)
            }
        }
        .tint(WorkbenchPalette(scheme: scheme).accent)
        .onAppear {
            delegate.workspace = model
            let show = showMain
            model.onShowMainWindow = show
            delegate.showMainWindow = show
            let settings = openSettings
            model.onShowSettings = { NSApp.activate(); settings() }
        }
    }

    private var showMain: () -> Void {
        let open = openWindow
        let dismiss = dismissWindow
        return {
            NSApp.activate()
            open(id: "main")
            dismiss(id: "compact")
        }
    }
}
