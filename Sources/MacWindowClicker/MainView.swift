import SwiftUI
import Combine
import ClickerCore

private struct ImageStepEdit: Identifiable {
    let id = UUID()
    let sessionID: UUID
    let target: WindowTarget
    let preview: WindowPreview?
    let point: ClickPoint?
}

struct MainView: View {
    @ObservedObject var model: WorkspaceModel
    @ObservedObject var engine: RunEngine
    let onCompact: () -> Void
    @Environment(\.colorScheme) private var scheme
    private var palette: WorkbenchPalette { WorkbenchPalette(scheme: scheme) }
    @AppStorage("workspace.arrangement") private var arrangementRaw = WorkspaceArrangement.sideBySide.rawValue
    @AppStorage("workspace.stackedProportion") private var stackedProportion = 0.62
    @AppStorage("workspace.sideProportion") private var sideProportion = 0.56
    @State private var pendingStepDeletion: Set<UUID>?
    @State private var imageEdit: ImageStepEdit?
    @State private var groupEditor: GroupEditorRequest?
    @State private var showHistory = false
    @State private var inspectorTab = InspectorTab.step

    private enum InspectorTab: String, CaseIterable {
        case step = "步骤设置"
        case run = "运行设置"
    }

    private var arrangement: WorkspaceArrangement { WorkspaceArrangement(rawValue: arrangementRaw) ?? .sideBySide }
    private var splitProportion: Binding<Double> {
        Binding(get: { arrangement == .stacked ? stackedProportion : sideProportion },
                set: { if arrangement == .stacked { stackedProportion = $0 } else { sideProportion = $0 } })
    }
    private let permissionTimer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()
    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(palette.line).frame(height: 1)
            HStack(spacing: 0) {
                WorkbenchSidebar(model: model).frame(width: 210)
                Rectangle().fill(palette.line).frame(width: 1)
                workspace.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Rectangle().fill(palette.line).frame(height: 1)
            RunBar(model: model, engine: engine)
        }
        .background(palette.paper)
        .onExitCommand { model.cancelDragPlacement() }
        .onReceive(permissionTimer) { _ in model.refreshPermissions() }
        .sheet(item: $imageEdit) { edit in
            ImageClickEditor(target: edit.target, initialPreview: edit.preview, existing: edit.point?.imageClick) { sample in
                try model.saveImageClick(sample, pointID: edit.point?.id, sessionID: edit.sessionID, target: edit.target)
            }
        }
        .alert("提示", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("知道了", role: .cancel) { model.message = nil }
        } message: { Text(model.message ?? "") }
        .confirmationDialog("此标签仍在运行，停止任务并关闭标签？", isPresented: Binding(get: { model.pendingCloseID != nil }, set: { if !$0 { model.pendingCloseID = nil } }), titleVisibility: .visible) {
            Button("停止并关闭标签", role: .destructive) { model.confirmClose() }
            Button("取消", role: .cancel) { model.pendingCloseID = nil }
        } message: { Text("其他标签会继续运行。关闭后此标签的方案也会移除，可先取消并导出保存。") }
    }

    private var header: some View {
        HStack(spacing: 11) {
            Image(nsImage: BrandIcon.headerImage).resizable().frame(width: 36, height: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("MultiClick").font(.system(size: 17, weight: .semibold)).tracking(-0.35)
                Text("Mac 多窗口连点器").font(.caption).foregroundStyle(palette.muted)
            }
            Spacer()
            Text(model.saveLabel).font(.caption).foregroundStyle(palette.muted).lineLimit(1)
            Divider().frame(height: 20).padding(.horizontal, 2)
            Button("导入", systemImage: "square.and.arrow.down") { model.importPlan() }
            Button("导出", systemImage: "square.and.arrow.up") { model.exportPlan() }
            Button("极简模式", systemImage: "arrow.down.right.and.arrow.up.left", action: onCompact)
            SettingsLink { Label("设置", systemImage: "gearshape") }
        }
        .buttonStyle(.bordered).controlSize(.regular)
        .padding(.horizontal, 16).padding(.vertical, 11)
        .background(palette.header)
    }

    private var workspace: some View {
        VStack(alignment: .leading, spacing: 11) {
            workspaceHeader
            HStack(spacing: 12) {
                AdjustableWorkspace(arrangement: arrangement, proportion: splitProportion) {
                    PointCanvas(model: model, engine: engine)
                } sequence: {
                    if arrangement == .sideBySide {
                        GeometryReader { geometry in
                            VStack(spacing: 0) {
                                sequencePanel.frame(maxHeight: .infinity)
                                Rectangle().fill(palette.line).frame(height: 1)
                                inspector.frame(height: max(154, min(330, geometry.size.height * 0.45)))
                            }
                            .background(palette.lifted)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(palette.line).allowsHitTesting(false))
                        }
                    } else {
                        sequencePanel
                            .background(palette.lifted, in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(palette.line).allowsHitTesting(false))
                    }
                }
                if arrangement == .stacked {
                    inspector.frame(width: 254)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(palette.line).allowsHitTesting(false))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(14)
    }

    private var workspaceHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.activeSession.label)
                        .font(.system(size: 19, weight: .semibold)).lineLimit(1).help(model.title)
                    Text(model.plan.windowCoordinates && model.target == nil ? "从左侧选择目标窗口。" : model.coordinateNote)
                        .font(.caption).foregroundStyle(palette.muted).lineLimit(1)
                }
                Spacer(minLength: 8)
                Picker("操作模式", selection: $model.plan.mode) {
                    ForEach(ClickMode.allCases) { mode in
                        Text(mode.title(includesDrag: model.plan.includesDrag)).tag(mode)
                            .disabled(!model.plan.windowCoordinates && mode != .foreground)
                    }
                }.labelsHidden().frame(width: 184).disabled(!model.canEdit)
            }
            HStack(alignment: .center, spacing: 8) {
                modeNote
                Spacer(minLength: 4)
                Picker("预览与执行顺序布局", selection: $arrangementRaw) {
                    ForEach(WorkspaceArrangement.allCases) { choice in
                        Label(choice.title, systemImage: choice.symbol).tag(choice.rawValue)
                    }
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small).frame(width: 154)
                Button("运行记录", systemImage: "clock.arrow.circlepath") { showHistory.toggle() }
                    .controlSize(.small)
                    .popover(isPresented: $showHistory, arrowEdge: .top) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("运行记录").font(.headline)
                            RunHistoryPanel(records: engine.logs)
                        }
                        .padding(15).frame(width: 500, height: 280)
                        .background(palette.paper)
                    }
            }
        }
    }

    @ViewBuilder private var modeNote: some View {
        switch model.plan.mode {
        case .background:
            VStack(alignment: .leading, spacing: 4) {
                Label("尽量不移动鼠标、不切换前台；发送结束不代表目标已响应。", systemImage: "cursorarrow.motionlines")
                if model.target?.bundleID?.localizedCaseInsensitiveContains("wechat") == true {
                    Text("微信小游戏可能需要后台 Command 模式，切换后可先单次试运行。")
                        .foregroundStyle(palette.waiting)
                }
            }.font(.system(size: 11)).foregroundStyle(.secondary)
        case .commandBackground:
            Label("部分软件会为带 Command 的操作赋予不同含义，请先单次试运行。", systemImage: "command")
                .font(.system(size: 11)).foregroundStyle(palette.waiting)
        case .foreground:
            Label("前台任务依次执行。操作时目标窗口须在前台且无遮挡。", systemImage: "cursorarrow")
                .font(.system(size: 11)).foregroundStyle(palette.waiting)
        }
    }

    private var sequencePanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("执行顺序").font(.headline)
                Text("\(model.plan.points.count) 步").font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                batchStepMenu
            }
            HStack(spacing: 10) {
                Button { model.testSelectedPoint() } label: { Label("单次试运行", systemImage: "target") }
                    .disabled(!model.canEdit || model.dragPlacement != nil || model.selectedPoint == nil || (model.plan.windowCoordinates && model.target == nil))
                    .help("执行选中的步骤一次")
                Button { model.pickPoint() } label: { Label("屏幕取点", systemImage: "scope") }
                    .disabled(!model.canEdit || (model.plan.windowCoordinates && model.target == nil))
                Spacer(minLength: 0)
                Menu {
                    Group {
                        Button("添加点击点", systemImage: "cursorarrow.click") { model.cancelDragPlacement(); model.addPoint() }
                        Button("添加拖动", systemImage: "arrow.right") { model.beginDragPlacement() }
                        Button("找图并点击…", systemImage: "viewfinder") { editImageStep(nil) }
                            .disabled(model.target == nil)
                    }.disabled(model.plan.points.count >= ClickPlan.maximumSteps)
                    Button("添加判断条件…", systemImage: "arrow.triangle.branch") { addCondition() }
                } label: { Image(systemName: "plus") }
                    .fixedSize().help("添加步骤").accessibilityLabel("添加步骤")
                    .disabled(!model.canEdit)
            }.font(.system(size: 11)).controlSize(.small)
            pointList.frame(maxHeight: .infinity)
        }
        .padding(11)
        .alert("删除已勾选的 \(pendingStepDeletion?.count ?? 0) 步？", isPresented: Binding(
            get: { pendingStepDeletion != nil }, set: { if !$0 { pendingStepDeletion = nil } }
        ), presenting: pendingStepDeletion) { ids in
            Button("删除", role: .destructive) { model.removePoints(ids) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("这些步骤将从当前方案移除，并自动保存。")
        }
    }

    private var batchStepMenu: some View {
        let checked = Set(model.plan.activePoints.map(\.id))
        let count = model.plan.points.count
        let canCopy = !checked.isEmpty && count + checked.count <= ClickPlan.maximumSteps
        return Menu("批量 · \(checked.count)") {
            Button("全部勾选") { model.setAllPointsEnabled(true) }.disabled(checked.count == count)
            Button("全部取消勾选") { model.setAllPointsEnabled(false) }.disabled(checked.isEmpty)
            Divider()
            Button("复制到各条下方") { model.duplicate(checked, placement: .belowEach) }.disabled(!canCopy)
            Button("复制到列表底部") { model.duplicate(checked, placement: .bottom) }.disabled(!canCopy)
            Button("删除已勾选步骤", role: .destructive) { pendingStepDeletion = checked }.disabled(checked.isEmpty)
        }
        .controlSize(.small).fixedSize()
        .accessibilityLabel("批量操作，已勾选 \(checked.count) 步")
        .help("对已勾选步骤批量操作。勾选也决定哪些步骤会执行。")
        .disabled(!model.canEdit || count == 0)
    }

    private var pointList: some View {
        Group {
            if model.plan.executionBlocks.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "plus.circle.dashed").font(.system(size: 28)).foregroundStyle(.tertiary)
                    Text("还没有步骤").font(.system(size: 13, weight: .medium))
                    Text("点击画布添加点击点，或在「＋」菜单选择步骤类型。")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                StepList(model: model, engine: engine, groupEditor: $groupEditor)
            }
        }
    }

    private func addCondition() {
        model.cancelDragPlacement()
        let selectedIndex = model.plan.points.firstIndex { $0.id == model.selectedPoint }
        let sibling = selectedIndex.flatMap { index in
            model.plan.executionBlocks.first { $0.indices.contains(index) }?.id
        }
        groupEditor = .insertCondition(UUID(), after: sibling)
    }

    private var inspector: some View {
        VStack(alignment: .leading, spacing: 0) {
            Picker("设置面板", selection: $inspectorTab) {
                ForEach(InspectorTab.allCases, id: \.self) { tab in Text(tab.rawValue).tag(tab) }
            }
            .pickerStyle(.segmented).labelsHidden()
            .padding(.horizontal, 11).padding(.top, 10).padding(.bottom, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    switch inspectorTab {
                    case .step:
                        if let point = model.plan.points.first(where: { $0.id == model.selectedPoint }) {
                            Label(point.kind, systemImage: point.imageClick != nil ? "viewfinder" : (point.drag != nil ? "arrow.right" : "cursorarrow.click"))
                                .font(.caption.weight(.semibold)).foregroundStyle(palette.muted)
                            PointInspector(model: model, id: point.id, editImage: { editImageStep(point) })
                                .id(point.id).disabled(!model.canEdit)
                        } else {
                            Text("选中一个步骤以调整坐标、次数和间隔。")
                                .font(.caption).foregroundStyle(palette.muted)
                        }
                    case .run:
                        runSettings
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.bottom, 12)
            }
            .id(inspectorTab)
        }
        .background(palette.pane)
    }

    private var runSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("持续循环，直到手动停止", isOn: $model.plan.repeatForever).font(.caption)
                HStack {
                    Text("执行轮数").font(.caption)
                    Spacer()
                    TextField("轮数", value: $model.plan.rounds, format: .number).frame(width: 76)
                        .disabled(model.plan.repeatForever)
                }
                launchSettings
                RoundIntervalSettings(interval: $model.plan.roundInterval,
                                      totalRounds: model.plan.repeatForever ? nil : model.plan.rounds)
                if model.plan.windowCoordinates {
                    Divider()
                    Toggle("窗口关闭后自动重连", isOn: Binding(
                        get: { model.plan.reconnectSeconds != nil },
                        set: { enabled in
                            model.plan.reconnectSeconds = enabled ? ClickPlan.defaultReconnectSeconds : nil
                            if !enabled { model.plan.reconnectDelaySeconds = nil }
                        }
                    )).font(.caption)
                    if model.plan.reconnectSeconds != nil {
                        HStack {
                            Text("最多等待")
                            Spacer()
                            TextField("等待秒数", value: Binding(
                                get: { model.plan.reconnectSeconds ?? ClickPlan.defaultReconnectSeconds },
                                set: { model.plan.reconnectSeconds = $0 }
                            ), format: .number.grouping(.never)).frame(width: 64)
                            Text("秒")
                        }.font(.caption)
                        if let seconds = model.plan.reconnectSeconds, !ClickPlan.reconnectRange.contains(seconds) {
                            Text("请输入 1～3600 秒。").font(.caption).foregroundStyle(palette.danger)
                        }
                        HStack {
                            Text("重连后等待")
                            Spacer()
                            TextField("重连后等待秒数", value: Binding(
                                get: { model.plan.reconnectDelaySeconds ?? 0 },
                                set: { model.plan.reconnectDelaySeconds = $0 }
                            ), format: .number.grouping(.never)).frame(width: 64)
                            Text("秒")
                        }.font(.caption)
                        if !ClickPlan.reconnectDelayRange.contains(model.plan.reconnectDelaySeconds ?? 0) {
                            Text("请输入 0～3600 秒。").font(.caption).foregroundStyle(palette.danger)
                        }
                        Text("重连同一应用中唯一的同名窗口。等待结束后从第 1 轮开头执行，设为 0 秒则立即执行。")
                            .font(.caption).foregroundStyle(palette.muted).fixedSize(horizontal: false, vertical: true)

                    }
                }
            }
            .textFieldStyle(.roundedBorder).disabled(!model.canEdit)
            Rectangle().fill(palette.line).frame(height: 1)
            let ready = model.accessibility && model.eventAccess
            Label(ready ? "操作权限已就绪" : "需要辅助功能权限",
                  systemImage: ready ? "checkmark.circle.fill" : "lock.circle")
                .font(.caption.weight(.medium)).foregroundStyle(ready ? palette.accent : palette.waiting)
            if !ready {
                SettingsLink { Text("在设置中检查权限") }.controlSize(.small)
            }
        }
    }

    private func editImageStep(_ point: ClickPoint?) {
        guard model.canEdit, let target = model.target else { return }
        model.cancelDragPlacement()
        imageEdit = ImageStepEdit(sessionID: model.activeSession.id, target: target, preview: model.preview, point: point)
    }

    private var launchSettings: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("启动方式", selection: Binding(get: { model.plan.startMode }, set: { mode in
                if mode == .scheduled && (model.plan.scheduledStart ?? .distantPast) <= .now {
                    model.plan.scheduledStart = suggestedStart
                }
                model.plan.startMode = mode
            })) {
                ForEach(StartMode.allCases) { mode in Text(mode.title).tag(mode) }
            }.font(.caption)

            switch model.plan.startMode {
            case .immediate:
                EmptyView()
            case .countdown:
                HStack {
                    Text("倒计时").font(.caption)
                    Spacer()
                    TextField("倒计时秒数", value: $model.plan.startDelay, format: .number)
                        .frame(width: 72)
                    Text("秒").font(.caption).foregroundStyle(.secondary)
                }
                Text("可设为 0～86,400 秒。").font(.caption2).foregroundStyle(.secondary)
            case .scheduled:
                ScheduledDatePicker(selection: Binding(
                    get: { model.plan.scheduledStart ?? suggestedStart },
                    set: { date in model.plan.scheduledStart = Calendar.current.dateInterval(of: .second, for: date)?.start ?? date }
                ))
                    .fixedSize()
                Text("按本机时间启动一次。预约期间请保持应用运行、Mac 唤醒。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private var suggestedStart: Date {
        let next = Date.now.addingTimeInterval(300)
        return Calendar.current.dateInterval(of: .minute, for: next)?.start ?? next
    }
}

struct PointRow: View {
    @ObservedObject var model: WorkspaceModel
    @ObservedObject var engine: RunEngine
    let point: ClickPoint
    let index: Int
    @Binding var drag: StepListDrag?
    let canReorder: Bool
    let createGroup: (() -> Void)?
    let createCondition: (() -> Void)?
    let endDrag: (CGPoint) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 6) {
            reorderHandle
            Toggle("启用 \(point.name)", isOn: Binding(get: { model.plan.points.first { $0.id == point.id }?.enabled ?? false }, set: { value in
                if let i = model.plan.points.firstIndex(where: { $0.id == point.id }) { model.plan.points[i].enabled = value }
            })).labelsHidden().toggleStyle(.checkbox).disabled(!model.canEdit)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    if point.drag != nil { Image(systemName: "arrow.right").foregroundStyle(.tint) }
                    if point.imageClick != nil { Image(systemName: "viewfinder").foregroundStyle(.tint) }
                    Text(point.displayName(at: index)).lineLimit(1)
                }.font(.system(size: 12, weight: .medium))
                Text(point.imageClick != nil ? "按图定位" : (point.drag.map { coordinateText(point.position) + " → " + coordinateText($0.end) } ?? coordinateText(point.position)))
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 3)
            Text("\(point.count) 次").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Text("\(point.interval.formatted(.number.precision(.fractionLength(0...2))))s").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 42, alignment: .trailing)
            if engine.currentPoint == point.id && engine.state.busy { Image(systemName: "play.fill").foregroundStyle(.tint).font(.caption) }
            Menu {
                stepActions
            } label: {
                Image(systemName: "ellipsis").frame(width: 20, height: 20)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("步骤操作")
            .accessibilityLabel("第 \(index + 1) 步操作")
            .disabled(!model.canEdit)
        }.padding(.horizontal, 8).padding(.vertical, 9).contentShape(Rectangle())
            .background(model.selectedPoint == point.id ? WorkbenchPalette(scheme: scheme).selected : .clear, in: RoundedRectangle(cornerRadius: 6))
            .opacity(point.enabled ? 1 : 0.5)
            .onTapGesture { model.selectedPoint = point.id }
            .contextMenu { stepActions }
    }

    @ViewBuilder private var reorderHandle: some View {
        StepSortHandle(model: model, id: point.id, label: "拖拽排序第 \(index + 1) 步",
                       enabled: canReorder, drag: $drag, endDrag: endDrag) {
            Text(String(index + 1)).font(.system(size: 11, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 4).frame(minWidth: 21, minHeight: 23)
                .background(.primary.opacity(0.05), in: Capsule())
        }
    }

    @ViewBuilder private var stepActions: some View {
        if let createGroup {
            Button("创建循环组…", systemImage: "repeat", action: createGroup).disabled(!model.canEdit)
        }
        if let createCondition {
            Button("添加判断条件…", systemImage: "arrow.triangle.branch", action: createCondition).disabled(!model.canEdit)
        }
        if createGroup != nil || createCondition != nil { Divider() }
        StepCopyActions(model: model, id: point.id)
        Divider()
        Button("删除此步骤", systemImage: "trash", role: .destructive) {
            model.removePoint(point.id)
        }
        .disabled(!model.canEdit)
    }

    private func coordinateText(_ position: CGPoint) -> String {
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1))
        return "(\(Double(position.x).formatted(format)), \(Double(position.y).formatted(format)))"
    }
}

private struct StepCopyActions: View {
    @ObservedObject var model: WorkspaceModel
    let id: UUID
    var body: some View {
        Group {
            Button("复制到本条下方") { model.duplicate([id], placement: .belowEach) }
            Button("复制到列表底部") { model.duplicate([id], placement: .bottom) }
        }.disabled(!model.canEdit || model.plan.points.count >= ClickPlan.maximumSteps)
    }
}

struct RoundIntervalSettings: View {
    private enum Mode: String, CaseIterable {
        case none = "不等待"
        case fixed = "固定秒数"
        case random = "范围随机"
    }

    @Binding var interval: RoundInterval?
    let totalRounds: Int?

    private var mode: Binding<Mode> {
        Binding(get: {
            guard let interval else { return .none }
            return interval.maximum == nil ? .fixed : .random
        }, set: { mode in
            let everyRounds = interval?.everyRounds ?? 1
            switch mode {
            case .none: interval = nil
            case .fixed: interval = RoundInterval(minimum: interval?.minimum ?? 5, everyRounds: everyRounds)
            case .random:
                let minimum = interval?.minimum ?? 3
                interval = RoundInterval(minimum: minimum, maximum: max(minimum, 10), everyRounds: everyRounds)
            }
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("轮次间隔", selection: mode) {
                ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.font(.caption)
            if let interval {
                HStack {
                    Text("每隔").font(.caption)
                    Spacer()
                    TextField("每几轮等待一次", value: Binding(
                        get: { self.interval?.everyRounds ?? 1 },
                        set: { self.interval?.everyRounds = $0 }
                    ), format: .number)
                    .frame(width: 72)
                    Text("轮等待一次").font(.caption)
                }
                secondsField(interval.maximum == nil ? "等待时间" : "最短等待", value: Binding(
                    get: { self.interval?.minimum ?? 0 },
                    set: { self.interval?.minimum = $0 }
                ))
                if interval.maximum != nil {
                    secondsField("最长等待", value: Binding(
                        get: { self.interval?.maximum ?? 0 },
                        set: { self.interval?.maximum = $0 }
                    ))
                }
                switch Result(catching: interval.validate) {
                case .failure(let error):
                    Text(error.localizedDescription)
                        .font(.caption2).foregroundStyle(.red)
                case .success:
                    Text(totalRounds.map { $0 <= interval.everyRounds } == true
                         ? "当前执行轮数下不会触发等待。" : "完成指定轮数后，开始下一轮前等待。")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func secondsField(_ label: String, value: Binding<Double>) -> some View {
        HStack {
            Text(label).font(.caption)
            Spacer()
            TextField(label, value: value, format: .number).frame(width: 72)
            Text("秒").font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct PointInspector: View {
    @ObservedObject var model: WorkspaceModel
    let id: UUID
    let editImage: () -> Void
    private var point: Binding<ClickPoint> {
        Binding(get: { model.plan.points.first { $0.id == id } ?? ClickPoint(id: id) }, set: { value in
            if model.canEdit, let index = model.plan.points.firstIndex(where: { $0.id == id }) { model.plan.points[index] = value }
        })
    }
    private var drag: Binding<DragMotion> {
        Binding(get: { point.wrappedValue.drag ?? DragMotion(end: .zero) }, set: { point.wrappedValue.drag = $0 })
    }

    var body: some View {
        let step = point.wrappedValue
        VStack(alignment: .leading, spacing: 13) {
            TextField("\(step.kind)名称", text: point.name)
            if let imageClick = step.imageClick {
                Button("编辑样图与找图设置…", systemImage: "viewfinder", action: editImage)
                    .disabled(model.target == nil)
                Text("最多等 \(imageClick.timeout.formatted()) 秒 · 超时\(imageClick.onTimeout.title)")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                coordinateFields(step.drag == nil ? "" : "起点 ", x: point.x, y: point.y)
            }
            if let motion = step.drag {
                coordinateFields("终点 ", x: drag.endX, y: drag.endY)
                Text(displacement(from: step.position, to: motion.end)).font(.caption).foregroundStyle(.secondary)
                secondsField("单次拖动耗时", value: drag.duration).help("0.1～10 秒")
            }
            HStack { Text(step.drag == nil ? "点击次数" : "拖动次数").font(.caption); Spacer(); TextField("次数", value: point.count, format: .number).frame(width: 82) }
            secondsField("每次执行后等待", value: point.interval)
            HStack(spacing: 8) {
                Menu {
                    StepCopyActions(model: model, id: id)
                } label: { Image(systemName: "doc.on.doc") }
                    .fixedSize().help("复制步骤").accessibilityLabel("复制步骤")
                Spacer()
                Button(role: .destructive) { model.removePoint(id) } label: { Image(systemName: "trash") }.help("删除").accessibilityLabel("删除步骤")
            }
        }.textFieldStyle(.roundedBorder)
    }

    private func coordinateFields(_ prefix: String, x: Binding<Double>, y: Binding<Double>) -> some View {
        HStack(spacing: 10) {
            coordinateField(prefix + "X", value: x)
            coordinateField(prefix + "Y", value: y)
        }
    }

    private func coordinateField(_ label: String, value: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            TextField(label, value: value, format: .number)
        }
    }

    private func secondsField(_ label: String, value: Binding<Double>) -> some View {
        HStack {
            Text(label).font(.caption)
            Spacer()
            TextField(label, value: value, format: .number.precision(.fractionLength(0...2))).frame(width: 66)
            Text("秒").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func displacement(from start: CGPoint, to end: CGPoint) -> String {
        let dx = Double(end.x - start.x), dy = Double(end.y - start.y)
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...2))
        let horizontal = dx == 0 ? nil : "向\(dx > 0 ? "右" : "左") \(abs(dx).formatted(format)) 点"
        let vertical = dy == 0 ? nil : "向\(dy > 0 ? "下" : "上") \(abs(dy).formatted(format)) 点"
        let parts = [horizontal, vertical].compactMap { $0 }
        return parts.isEmpty ? "起点和终点须分开" : parts.joined(separator: " · ")
    }
}

private struct RunBar: View {
    @ObservedObject var model: WorkspaceModel
    @ObservedObject var engine: RunEngine
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = WorkbenchPalette(scheme: scheme)
        VStack(spacing: 8) {
            HStack(spacing: 15) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 10) {
                        RunStatusLabel(state: engine.state, title: engine.statusTitle)
                        if let countdown = engine.countdownText {
                            Text(countdown).font(.caption.monospacedDigit()).foregroundStyle(palette.waiting)
                        }
                        Text(engine.sentSummary).font(.caption.monospacedDigit()).foregroundStyle(palette.muted)
                    }
                    Text(engine.detail)
                        .font(.caption).foregroundStyle(engine.state == .failed ? palette.danger : palette.muted)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 5) {
                    RunControls(model: model, engine: engine)
                    Text(model.hotkeys.stopAvailable
                         ? "⌃⌘Esc 全部停止 · ⌃⌘P 全部暂停 / 继续"
                         : "停止快捷键被占用，请重新打开应用")
                        .font(.caption2).foregroundStyle(model.hotkeys.stopAvailable ? palette.muted : palette.danger)
                }
            }
            RunProgressTrack(sent: engine.sent, total: engine.total)
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
        .background(palette.pane)
    }
}
