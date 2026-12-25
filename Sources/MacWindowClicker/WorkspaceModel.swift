import AppKit
import Combine
import UniformTypeIdentifiers
import ApplicationServices
import ClickerCore

enum DragPlacement: Equatable {
    case start, end(CGPoint)
}

enum PointHandle { case start, end }

@MainActor
final class WorkspaceModel: ObservableObject {
    @Published private(set) var sessions: [WindowSession] = []
    @Published private(set) var selectedSessionID: UUID = UUID()
    @Published var pendingCloseID: UUID?
    @Published var windows: [WindowTarget] = []
    @Published var query = ""
    @Published var message: String?
    @Published var refreshing = false
    @Published private(set) var dragPlacement: DragPlacement?
    @Published private(set) var accessibility = AXIsProcessTrusted()
    @Published private(set) var eventAccess = CGPreflightPostEventAccess()
    @Published var maximumLoopDepth: Int {
        didSet { UserDefaults.standard.set(maximumLoopDepth, forKey: "workspace.maximumLoopDepth") }
    }
    @Published private(set) var saveLabel = "自动保存"
    var activeSession: WindowSession { sessions.first { $0.id == selectedSessionID } ?? sessions[0] }
    var plan: ClickPlan { get { activeSession.plan } set { activeSession.plan = newValue } }
    var target: WindowTarget? { get { activeSession.target } set { activeSession.target = newValue } }
    var selectedPoint: UUID? { get { activeSession.selectedPoint } set { activeSession.selectedPoint = newValue } }
    var preview: WindowPreview? { get { activeSession.preview } set { activeSession.preview = newValue } }
    var capturing: Bool { activeSession.capturing }
    var engine: RunEngine { activeSession.engine }
    var busyCount: Int { sessions.filter { $0.engine.state.busy }.count }
    var allPaused: Bool { busyCount > 0 && sessions.filter { $0.engine.state.busy }.allSatisfy { $0.engine.state == .paused } }
    var onShowMainWindow: (() -> Void)?
    var onShowSettings: (() -> Void)?
    let hotkeys = GlobalHotkeys()
    private let picker = PointPicker()
    private let menuBar = MenuBarControl()
    private var subscriptions: [AnyCancellable] = []
    private var saveSubscription: AnyCancellable?
    private let changes = PassthroughSubject<Void, Never>()
    private var allowAutosave = true
    private var historyNeedsPruning = false
    private let store: WorkspaceStore

    init() {
        let savedDepth = UserDefaults.standard.object(forKey: "workspace.maximumLoopDepth") as? Int
        maximumLoopDepth = savedDepth.flatMap { LoopGroup.nestingDepthRange.contains($0) ? $0 : nil }
            ?? LoopGroup.defaultNestingDepth
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("MacWindowClicker", isDirectory: true)
        store = WorkspaceStore(url: base.appendingPathComponent("workspace.json"), legacyURL: base.appendingPathComponent("session.json"))
        do {
            let document = try store.load()
            sessions = document.sessions.map { WindowSession(saved: $0) }; selectedSessionID = document.selectedID
            pruneRunHistory()
        } catch {
            let session = WindowSession(saved: SavedSession())
            sessions = [session]; selectedSessionID = session.id
            message = "上次的方案读取失败，原文件已保留。可导入其他方案，或新建标签。"; allowAutosave = false
        }
        observeSessions()
        saveSubscription = changes.debounce(for: .milliseconds(450), scheduler: RunLoop.main)
            .sink { [weak self] in self?.save() }
        hotkeys.onStop = { [weak self] in self?.stopAll(source: "全局停止快捷键") }
        hotkeys.onPause = { [weak self] in self?.togglePauseAll() }
        menuBar.onShow = { [weak self] in self?.onShowMainWindow?() }
        menuBar.onSettings = { [weak self] in self?.onShowSettings?() }
        menuBar.onPause = { [weak self] in self?.togglePauseAll() }
        menuBar.onStop = { [weak self] in self?.stopAll(source: "菜单栏停止") }
        refreshWindows()
    }
    private func observeSessions() {
        subscriptions.removeAll()
        for session in sessions {
            session.engine.onReconnect = { [weak self, weak session] window in
                guard let self, let session, self.sessions.contains(where: { $0 === session }),
                      !self.sessions.contains(where: { $0 !== session && $0.target?.isSameWindow(as: window) == true })
                else { return false }
                session.target = window
                session.preview = nil
                session.plan.targetHint = window.hint
                self.refreshWindows()
                return true
            }
            session.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &subscriptions)
            session.engine.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &subscriptions)
            session.$plan.dropFirst().sink { [weak self] _ in self?.changes.send() }.store(in: &subscriptions)
        }
    }
    private func save() {
        guard allowAutosave else { return }
        do {
            try store.save(WorkspaceDocument(sessions: sessions.map { SavedSession(id: $0.id, plan: $0.plan) }, selectedID: selectedSessionID))
            saveLabel = "已自动保存 · \(sessions.count) 个标签"
            if historyNeedsPruning { pruneRunHistory() }
        } catch { saveLabel = "修改尚未保存" }
    }
    private func pruneRunHistory() {
        historyNeedsPruning = false
        guard let directory = WindowSession.historyDirectory else { return }
        RunHistory.pruneArchives(in: directory, keeping: Set(sessions.map(\.id)))
    }
    func selectSession(_ id: UUID) {
        guard sessions.contains(where: { $0.id == id }), id != selectedSessionID else { return }
        NSApp.keyWindow?.makeFirstResponder(nil); picker.cancel()
        cancelDragPlacement()
        selectedSessionID = id; changes.send()
    }
    func requestClose(_ id: UUID) {
        guard let session = sessions.first(where: { $0.id == id }) else { return }
        if session.engine.state.busy { pendingCloseID = id } else { closeSession(id) }
    }
    func confirmClose() {
        if let id = pendingCloseID { closeSession(id) }; pendingCloseID = nil
    }
    private func closeSession(_ id: UUID) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        if id == selectedSessionID { cancelDragPlacement() }
        picker.cancel(); sessions[index].engine.shutdown(reason: "关闭标签", reportEnd: true)
        sessions.remove(at: index)
        historyNeedsPruning = true
        if sessions.isEmpty {
            let session = WindowSession(saved: SavedSession())
            sessions = [session]
        }
        if selectedSessionID == id { selectedSessionID = sessions[min(index, sessions.count - 1)].id }
        observeSessions(); changes.send()
    }
    func togglePauseAll() {
        let resume = allPaused
        for session in sessions where session.engine.state.busy && session.engine.state != .stopping {
            if (session.engine.state == .paused) == resume { session.engine.togglePause() }
        }
    }
    func stopAll(source: String = "全部停止") {
        picker.cancel()
        for session in sessions { session.engine.stop(source: source) }
    }

    var filteredWindows: [WindowTarget] {
        query.isEmpty ? windows : windows.filter { ($0.owner + " " + $0.label).localizedCaseInsensitiveContains(query) }
    }
    var title: String { plan.windowCoordinates ? (target.map { $0.owner + " · " + $0.label } ?? "请选择要使用此方案的窗口") : "整个屏幕" }
    var canvasFrame: CGRect {
        if plan.windowCoordinates { return CGRect(origin: .zero, size: target?.frame.size ?? CGSize(width: 800, height: 600)) }
        let frame = WindowCatalog.desktopFrame
        return frame.isNull ? CGRect(x: 0, y: 0, width: 1280, height: 800) : frame
    }
    var canEdit: Bool { !engine.state.busy }
    var coordinateNote: String {
        plan.windowCoordinates ? "以窗口左上角为 (0, 0)，包含标题栏；单位为点。" : "以主屏幕左上角为 (0, 0)；多显示器坐标可能为负数。"
    }

    func refreshPermissions() {
        let trusted = AXIsProcessTrusted()
        let canPost = CGPreflightPostEventAccess()
        if accessibility != trusted { accessibility = trusted }
        if eventAccess != canPost { eventAccess = canPost }
    }
    func refreshWindows() {
        refreshPermissions()
        guard !refreshing else { return }
        refreshing = true
        Task { @MainActor in
            let items = await Task.detached(priority: .userInitiated) { WindowCatalog.list(includeTitles: true) }.value
            windows = items; refreshing = false
            for session in sessions where !session.engine.state.busy {
                if let previous = session.target,
                   let current = items.first(where: { $0.isSameWindow(as: previous) }) {
                    if previous.frame.size != current.frame.size { session.preview = nil }
                    session.target = current
                }
            }
        }
    }
    func choose(_ window: WindowTarget?) {
        NSApp.keyWindow?.makeFirstResponder(nil); picker.cancel()
        cancelDragPlacement()
        if let existing = sessions.first(where: { session in
            if let window { return session.target?.isSameWindow(as: window) == true }
            return !session.plan.windowCoordinates
        }) { selectSession(existing.id); return }
        if let window,
           let saved = sessions.first(where: { session in
               guard !session.engine.state.busy, session.plan.windowCoordinates, session.plan.targetHint == window.hint else { return false }
               return session.target == nil || (try? WindowCatalog.resolve(session.target!)) == nil
           }) {
            selectSession(saved.id)
        } else if !(window != nil && canEdit && plan.windowCoordinates && target == nil) {
            guard appendSession(ClickPlan()) else { return }
        }
        guard canEdit else { return }
        target = window; preview = nil
        plan.windowCoordinates = window != nil; plan.targetHint = window?.hint
        if window == nil { plan.mode = .foreground; plan.reconnectSeconds = nil }
        else if plan.points.isEmpty && plan.mode == .foreground { plan.mode = .background }
        selectedPoint = plan.points.first?.id; changes.send()
    }
    @discardableResult private func appendSession(_ plan: ClickPlan) -> Bool {
        guard sessions.count < 30 else { message = "最多保留 30 个标签，请先关闭不需要的标签。"; return false }
        cancelDragPlacement()
        let session = WindowSession(saved: SavedSession(plan: plan))
        sessions.append(session); selectedSessionID = session.id
        observeSessions(); changes.send()
        return true
    }
    func newPlan() {
        NSApp.keyWindow?.makeFirstResponder(nil); picker.cancel()
        var blank = ClickPlan(); blank.windowCoordinates = true; blank.mode = .background
        if appendSession(blank) { allowAutosave = true; changes.send() }
    }
    func addPoint(at position: CGPoint? = nil, in conditionID: UUID? = nil, otherwise: Bool = false) {
        guard canEdit, plan.points.count < ClickPlan.maximumSteps else { return }
        let fallback = plan.windowCoordinates ? CGPoint(x: canvasFrame.midX, y: canvasFrame.midY) : CGPoint(x: CGDisplayBounds(CGMainDisplayID()).midX, y: CGDisplayBounds(CGMainDisplayID()).midY)
        let p = position ?? fallback
        let point = ClickPoint(name: "点击点 \(plan.points.count + 1)", x: floor(p.x), y: floor(p.y))
        if let conditionID {
            do { try plan.appendStep(point, in: conditionID, otherwise: otherwise) }
            catch { message = error.localizedDescription; return }
        } else {
            plan.points.append(point)
        }
        selectedPoint = point.id
    }
    func beginDragPlacement() {
        guard canEdit, plan.points.count < ClickPlan.maximumSteps else { return }
        NSApp.keyWindow?.makeFirstResponder(nil)
        picker.cancel()
        dragPlacement = .start
    }

    func saveImageClick(_ sample: ImageClick, pointID: UUID?, sessionID: UUID, target: WindowTarget) throws {
        guard canEdit, activeSession.id == sessionID, self.target?.isSameWindow(as: target) == true else {
            throw PlanError.message("原目标窗口或标签已更改，请重新打开找图设置。")
        }
        try sample.validate()
        let stepID: UUID
        var updated = plan
        if let pointID {
            guard let index = updated.points.firstIndex(where: { $0.id == pointID && $0.imageClick != nil }) else {
                throw PlanError.message("原找图步骤已移除。")
            }
            updated.points[index].imageClick = sample
            stepID = pointID
        } else {
            guard updated.points.count < ClickPlan.maximumSteps else {
                throw PlanError.message("此方案的步骤已达上限。")
            }
            let step = ClickPoint(imageClick: sample)
            updated.points.append(step)
            stepID = step.id
        }
        try checkImageCapacity(replacingActivePlanWith: updated)
        plan = updated
        selectedPoint = stepID
    }

    func cancelDragPlacement() {
        if dragPlacement != nil { dragPlacement = nil }
    }

    func tapCanvas(at position: CGPoint) {
        guard canEdit, plan.points.count < ClickPlan.maximumSteps, canvasFrame.contains(position) else { return }
        guard let dragPlacement else { addPoint(at: position); return }
        let coordinate = CGPoint(x: floor(position.x), y: floor(position.y))
        switch dragPlacement {
        case .start:
            self.dragPlacement = .end(coordinate)
        case .end(let start):
            guard coordinate != start else { return }
            let point = ClickPoint(name: "拖动 \(plan.points.count + 1)", x: start.x, y: start.y,
                                   drag: DragMotion(end: coordinate))
            plan.points.append(point)
            selectedPoint = point.id
            cancelDragPlacement()
        }
    }

    func repositionPoint(_ id: UUID, handle: PointHandle, to position: CGPoint) {
        guard canEdit, position.x.isFinite, position.y.isFinite,
              canvasFrame.contains(position), let index = plan.points.firstIndex(where: { $0.id == id }) else { return }
        var point = plan.points[index]
        switch handle {
        case .start:
            guard position != point.drag?.end else { return }
            point.x = position.x
            point.y = position.y
        case .end:
            guard point.drag != nil, position != point.position else { return }
            point.drag?.endX = position.x
            point.drag?.endY = position.y
        }
        plan.points[index] = point
        selectedPoint = id
    }
    func removePoint(_ id: UUID) {
        removePoints([id])
    }
    func removePoints(_ ids: Set<UUID>) {
        guard canEdit, !ids.isEmpty else { return }
        plan.points.removeAll { ids.contains($0.id) }
        if let selectedPoint, ids.contains(selectedPoint) { self.selectedPoint = plan.points.first?.id }
    }
    func setAllPointsEnabled(_ enabled: Bool) {
        guard canEdit else { return }
        plan.points = plan.points.map { point in
            var point = point
            point.enabled = enabled
            return point
        }
    }
    func movePoint(_ id: UUID, by offset: Int) {
        guard canEdit else { return }
        let siblings = plan.siblingIDs(for: id)
        guard let index = siblings.firstIndex(of: id), siblings.indices.contains(index + offset) else { return }
        movePoint(id, relativeTo: siblings[index + offset], placement: offset < 0 ? .before : .after)
    }
    func movePoint(_ id: UUID, relativeTo otherID: UUID, placement: ClickPlan.MovePlacement) {
        guard canEdit else { return }
        var updated = plan
        guard updated.moveStep(id, relativeTo: otherID, placement: placement, maximumDepth: maximumLoopDepth) else { return }
        plan = updated
        if updated.points.contains(where: { $0.id == id }) { selectedPoint = id }
    }
    func createGroup(start: UUID, end: UUID, name: String, rounds: Int, roundInterval: RoundInterval?,
                     condition: ExecutionCondition? = nil, hasOtherwise: Bool = false) throws {
        guard canEdit else { throw PlanError.message("请在任务停止后编辑循环组。") }
        var updated = plan
        try updated.createGroup(start: start, end: end, name: name, rounds: rounds,
                                maximumDepth: maximumLoopDepth, roundInterval: roundInterval, condition: condition, hasOtherwise: hasOtherwise)
        try checkImageCapacity(replacingActivePlanWith: updated)
        plan = updated
    }
    func editGroup(_ id: UUID, name: String, rounds: Int, roundInterval: RoundInterval?) throws {
        guard canEdit else { throw PlanError.message("请在任务停止后编辑循环组。") }
        try plan.editGroup(id, name: name, rounds: rounds, roundInterval: roundInterval)
    }
    func editCondition(_ id: UUID, name: String, condition: ExecutionCondition, hasOtherwise: Bool) throws {
        guard canEdit else { throw PlanError.message("请在任务停止后编辑判断条件。") }
        var updated = plan
        try updated.editCondition(id, name: name, condition: condition, hasOtherwise: hasOtherwise)
        try checkImageCapacity(replacingActivePlanWith: updated)
        plan = updated
    }
    func addCondition(after sibling: UUID?, name: String, condition: ExecutionCondition, hasOtherwise: Bool) throws {
        guard canEdit else { throw PlanError.message("请在任务停止后添加判断条件。") }
        var updated = plan
        try updated.addCondition(after: sibling, name: name, condition: condition,
                                 hasOtherwise: hasOtherwise, maximumDepth: maximumLoopDepth)
        try checkImageCapacity(replacingActivePlanWith: updated)
        plan = updated
    }
    func ungroup(_ id: UUID) {
        guard canEdit else { return }
        if let block = plan.executionBlock(for: id), !block.otherwiseChildren.isEmpty {
            message = "请先把否则分支中的项目移出，再移除判断条件。"
            return
        }
        plan.ungroup(id)
    }
    func duplicate(_ ids: Set<UUID>, placement: ClickPlan.DuplicatePlacement) {
        guard canEdit else { return }
        var updated = plan
        guard let firstCopy = updated.duplicateSteps(ids, placement: placement) else { return }
        do { try checkImageCapacity(replacingActivePlanWith: updated) }
        catch { message = error.localizedDescription; return }
        plan = updated
        selectedPoint = firstCopy
    }
    private func checkImageCapacity(replacingActivePlanWith updated: ClickPlan) throws {
        let otherBytes = sessions.filter { $0.id != activeSession.id }.reduce(0) { $0 + $1.plan.imageSampleBytes }
        guard updated.imageSampleBytes <= ImageClick.planByteLimit,
              otherBytes + updated.imageSampleBytes <= ImageClick.workspaceByteLimit else {
            throw PlanError.message("样图总量已达上限，请减少样图数量或缩小框选范围。")
        }
    }
    func pickPoint() {
        guard canEdit else { return }
        cancelDragPlacement()
        let session = activeSession
        do {
            let frame = try target.map { try WindowCatalog.resolve($0).frame }
            if plan.windowCoordinates && frame == nil { throw PlanError.message("请先选择目标窗口。") }
            picker.begin(targetFrame: frame) { [weak self] global in
                guard let self = self, self.activeSession.id == session.id, let global = global else { return }
                let point = frame.map { CGPoint(x: global.x - $0.minX, y: global.y - $0.minY) } ?? global
                self.addPoint(at: point)
            }
        } catch { message = error.localizedDescription }
    }
    func capturePreview() {
        guard let target = target, canEdit, !capturing else { return }
        let session = activeSession
        session.capturing = true
        Task { @MainActor in
            defer { session.capturing = false }
            do {
                let image = try await PreviewCapture.capture(target)
                if self.sessions.contains(where: { $0.id == session.id }), session.target?.id == target.id && session.target?.pid == target.pid {
                    let current = try WindowCatalog.resolve(target)
                    guard abs(current.frame.width - image.logicalSize.width) < 1,
                          abs(current.frame.height - image.logicalSize.height) < 1 else {
                        throw PlanError.message("截取期间窗口大小发生变化，请重新截取预览。")
                    }
                    session.target = current
                    session.preview = image; refreshWindows()
                    // Opt-in, local-only diagnostic capture. The flag is never
                    // created by normal application use.
                    let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
                        .appendingPathComponent("MacWindowClicker", isDirectory: true)
                    if FileManager.default.fileExists(atPath: cache.appendingPathComponent("enable-preview-diagnostics").path),
                       let png = NSBitmapImageRep(cgImage: image.image).representation(using: .png, properties: [:]) {
                        try? png.write(to: cache.appendingPathComponent("target-preview.png"), options: .atomic)
                    }
                }
            } catch { message = error.localizedDescription }
        }
    }
    func requestOperationAccess() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        if AXIsProcessTrusted() && !CGPreflightPostEventAccess() { _ = CGRequestPostEventAccess() }
        refreshPermissions()
    }
    func start() {
        NSApp.keyWindow?.makeFirstResponder(nil)
        cancelDragPlacement()
        guard hotkeys.stopAvailable else { message = "紧急停止快捷键注册失败，可能被其他软件占用。请退出冲突软件后重新打开Mac多窗口连点器。"; return }
        engine.start(plan: plan, target: plan.windowCoordinates ? target : nil)
    }
    func testSelectedPoint() {
        NSApp.keyWindow?.makeFirstResponder(nil)
        cancelDragPlacement()
        guard canEdit, let id = selectedPoint, var point = plan.points.first(where: { $0.id == id }) else { return }
        guard hotkeys.stopAvailable else { message = "紧急停止快捷键不可用，请重新打开应用。"; return }
        var test = plan
        test.reconnectSeconds = nil
        point.count = 1; point.enabled = true
        test.keepOnlyStep(point)
        test.rounds = 1; test.repeatForever = false
        if test.startMode == .scheduled {
            test.startDelay = test.mode == .foreground ? 3 : 0
            test.startMode = test.mode == .foreground ? .countdown : .immediate
        }
        engine.start(plan: test, target: plan.windowCoordinates ? target : nil)
    }
    func importPlan() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]; panel.allowsMultipleSelection = false
        panel.message = "导入点击方案；窗口方案需要重新选择一个当前窗口。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let loaded = try PlanStore(url: url).load()
            let currentBytes = sessions.reduce(0) { $0 + $1.plan.imageSampleBytes }
            guard currentBytes + loaded.imageSampleBytes <= ImageClick.workspaceByteLimit else {
                throw PlanError.message("所有标签的样图总量已达上限。")
            }
            if appendSession(loaded) { allowAutosave = true; changes.send() }
        } catch { message = "导入失败：" + error.localizedDescription }
    }

    func exportPlan() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]; panel.nameFieldStringValue = "点击方案.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try PlanStore(url: url).save(plan) }
        catch { message = "导出失败：" + error.localizedDescription }
    }
    func shutdown() {
        picker.cancel()
        for session in sessions { session.engine.shutdown() }
        save()
        RunHistory.flush()
    }
}
