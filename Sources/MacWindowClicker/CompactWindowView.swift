import SwiftUI

struct CompactWindowView: View {
    @ObservedObject var model: WorkspaceModel
    @ObservedObject var engine: RunEngine
    let onExpand: () -> Void
    @AppStorage("compact.alwaysOnTop") private var isPinned = false
    @Environment(\.colorScheme) private var scheme
    private var palette: WorkbenchPalette { WorkbenchPalette(scheme: scheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("窗口方案").font(.caption2).foregroundStyle(palette.muted)
                    Picker("当前方案", selection: Binding(get: { model.selectedSessionID }, set: model.selectSession)) {
                        ForEach(model.sessions) { session in
                            Text(session.engine.state.busy ? "\(session.label) · \(session.engine.state.title)" : session.label)
                                .tag(session.id)
                        }
                    }
                    .labelsHidden().frame(maxWidth: .infinity)
                }
                Toggle(isOn: $isPinned) { Label("置顶", systemImage: isPinned ? "pin.fill" : "pin") }
                    .toggleStyle(.button)
                    .help(isPinned ? "取消小窗置顶" : "将小窗置顶")
                Button("展开", systemImage: "arrow.up.left.and.arrow.down.right", action: onExpand)
                    .help("返回完整界面")
            }
            .padding(12).background(palette.header)
            Rectangle().fill(palette.line).frame(height: 1)
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 7) {
                    RunStatusLabel(state: engine.state, title: engine.statusTitle)
                    if let countdown = engine.countdownText {
                        Text(countdown).font(.caption.monospacedDigit()).foregroundStyle(palette.waiting)
                    }
                    Spacer(minLength: 4)
                    Text(engine.sentSummary).font(.caption.monospacedDigit()).foregroundStyle(palette.muted)
                }
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(engine.state == .failed ? palette.danger : palette.muted)
                        .lineLimit(engine.state == .failed ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    if model.busyCount > 1 {
                        Text("\(model.busyCount) 个任务进行中").font(.caption2).foregroundStyle(palette.muted)
                    } else if model.hotkeys.stopAvailable {
                        Text("⌃⌘Esc 全部停止").font(.caption2).foregroundStyle(palette.muted)
                    }
                    Spacer()
                    RunControls(model: model, engine: engine)
                }
                RunProgressTrack(sent: engine.sent, total: engine.total)
            }
            .padding(12).background(palette.pane)
        }
        .frame(width: 386, alignment: .leading)
        .background(CompactWindowLevel(isPinned: isPinned))
        .alert("提示", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("知道了", role: .cancel) { model.message = nil }
        } message: {
            Text(model.message ?? "")
        }
    }

    private var detail: String? {
        if engine.state != .idle { return engine.detail }
        if model.plan.windowCoordinates && model.target == nil { return "请展开界面并绑定目标窗口。" }
        if model.plan.runnableBlocks.isEmpty { return "请展开界面并添加或启用步骤。" }
        return nil
    }
}

struct RunControls: View {
    @ObservedObject var model: WorkspaceModel
    @ObservedObject var engine: RunEngine
    @Environment(\.colorScheme) private var scheme

    private var startTitle: String {
        switch model.plan.startMode {
        case .immediate: return "开始运行"
        case .countdown: return "开始倒计时"
        case .scheduled: return "预约启动"
        }
    }

    var body: some View {
        let palette = WorkbenchPalette(scheme: scheme)
        HStack(spacing: 9) {
            if engine.state.busy {
                Button(engine.state == .paused ? "继续" : "暂停", systemImage: engine.state == .paused ? "play.fill" : "pause.fill") {
                    engine.togglePause()
                }
                .disabled(engine.state == .stopping)
                Button(engine.scheduledDate == nil ? "停止" : "取消预约", systemImage: "stop.fill", role: .destructive) {
                    engine.stop()
                }
                .buttonStyle(.bordered).tint(palette.danger)
            } else {
                Button(startTitle, systemImage: model.plan.startMode == .scheduled ? "clock" : "play.fill") { model.start() }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.action)
                    .disabled(model.dragPlacement != nil || model.plan.runnableBlocks.isEmpty || (model.plan.windowCoordinates && model.target == nil))
            }
        }
    }
}

private struct CompactWindowLevel: NSViewRepresentable {
    let isPinned: Bool

    func makeNSView(context: Context) -> WindowLevelView { WindowLevelView() }

    func updateNSView(_ view: WindowLevelView, context: Context) {
        view.isPinned = isPinned
    }

    final class WindowLevelView: NSView {
        var isPinned = false { didSet { updateLevel() } }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateLevel()
        }

        private func updateLevel() {
            let level: NSWindow.Level = isPinned ? .floating : .normal
            if let window, window.level != level { window.level = level }
        }
    }
}
