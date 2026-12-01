import AppKit
import ApplicationServices
import ClickerCore

private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
private let resultDir = root.appendingPathComponent("Validation/results")
private let targetURL = resultDir.appendingPathComponent("target.json")
private let commandURL = resultDir.appendingPathComponent("target-command.json")
private let reportURL = resultDir.appendingPathComponent("production-integration.json")

private func json(_ url: URL) -> [String: Any] {
    guard let data = try? Data(contentsOf: url), let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
    return value
}
private func save(_ value: [String: Any], to url: URL) {
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]) { try? data.write(to: url, options: .atomic) }
}

@MainActor
final class IntegrationController: NSObject, NSApplicationDelegate {
    let engine = RunEngine()
    let secondEngine = RunEngine()
    var secondProcess: Process?
    var process: Process?
    var checks: [[String: Any]] = []
    var endings: [RunEnd] = []
    var observations: [String: Any] = [:]
    var window: NSWindow!
    var label: NSTextField!
    func applicationDidFinishLaunching(_ notification: Notification) {
        window = NSWindow(contentRect: NSRect(x: 650, y: 200, width: 440, height: 180), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "正式版 · 自有窗口集成测试"
        window.isReleasedWhenClosed = false
        label = NSTextField(wrappingLabelWithString: "正在检查正式版的点击次数、顺序、暂停、停止、窗口移动和失效处理。只点击自有靶窗口。")
        label.frame = NSRect(x: 25, y: 35, width: 390, height: 110)
        window.contentView?.addSubview(label); window.orderFrontRegardless()
        engine.onEnd = { [weak self] end in self?.endings.append(end) }
        Task { @MainActor in await run() }
    }
    func require(_ condition: Bool, _ text: String) throws {
        checks.append(["check": text, "passed": condition])
        label.stringValue = text + (condition ? "：通过" : "：失败")
        guard condition else { throw PlanError.message(text) }
    }
    func wait(timeout: Double = 6, until condition: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while !condition() {
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw PlanError.message("等待测试状态超时：\(engine.detail)") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
    func spawn() async throws -> WindowTarget {
        if let process = process, process.isRunning { process.terminate(); try await Task.sleep(nanoseconds: 100_000_000) }
        try? FileManager.default.removeItem(at: targetURL)
        try? FileManager.default.removeItem(at: commandURL)
        let child = Process()
        child.executableURL = root.appendingPathComponent("Validation/build/ProbeTarget.app/Contents/MacOS/ProbeTarget")
        child.arguments = ["--target", "--commands", commandURL.path]
        try child.run(); process = child
        try await wait { json(targetURL)["pid"] as? Int == Int(child.processIdentifier) && json(targetURL)["selfCheckPassed"] as? Bool == true }
        try await Task.sleep(nanoseconds: 500_000_000)
        guard let target = WindowCatalog.list().first(where: { $0.pid == child.processIdentifier }) else { throw PlanError.message("找不到集成测试靶窗口。") }
        return target
    }
    func point(_ name: String, target: WindowTarget, count: Int = 1, stateURL: URL = targetURL) throws -> ClickPoint {
        let data = json(stateURL)
        guard let row = (data["points"] as? [[String: Any]])?.first(where: { $0["control"] as? String == name }),
              let x = row["windowTopX"] as? Double, let y = row["windowTopY"] as? Double else { throw PlanError.message("缺少测试坐标。") }
        return ClickPoint(name: name, x: x, y: y, count: count, interval: 0.12)
    }
    var actions: [String] { (json(targetURL)["events"] as? [[String: Any]] ?? []).compactMap { $0["control"] as? String } }
    var drags: [[String: Any]] { json(targetURL)["drags"] as? [[String: Any]] ?? [] }
    var lastEventType: UInt? { (json(targetURL)["rawEvents"] as? [[String: Any]])?.last?["type"] as? UInt }

    func checkOwnerResolution(target: WindowTarget) throws {
        guard let start = target.processStart else { throw PlanError.message("无法读取测试进程的启动时间。") }
        let resolved = try WindowCatalog.resolve(target, runningApplication: { _ in nil })
        try require(resolved.isSameWindow(as: target), "AppKit 未返回应用时，仍能确认同一进程和原窗口")

        let stale = WindowTarget(id: target.id, pid: target.pid, owner: target.owner, title: target.title,
                                 bundleID: target.bundleID, launchDate: target.launchDate,
                                 processStart: ProcessStart(seconds: start.seconds - 1, microseconds: start.microseconds),
                                 frame: target.frame)
        let rejected: Bool
        do {
            _ = try WindowCatalog.resolve(stale)
            rejected = false
        } catch WindowLookupError.applicationChanged {
            rejected = true
        }
        try require(rejected && !stale.isSameWindow(as: target), "进程号和窗口号相同但进程启动时间不同，拒绝原任务")
    }

    func checkWindowAvailability(target: WindowTarget) async throws {
        var plan = ClickPlan()
        plan.windowCoordinates = true
        plan.mode = .background
        plan.startMode = .immediate
        var step = try point("standardButton", target: target, count: 3)
        step.interval = 0.18
        plan.points = [step]

        let before = actions.count
        let firstEnd = endings.count
        engine.start(plan: plan, target: target)
        try await wait { engine.sent == 1 }
        save(["action": "brieflyOffscreen"], to: commandURL)
        try await wait { !engine.state.busy }
        let state = json(targetURL)
        let received = Array((state["events"] as? [[String: Any]] ?? []).dropFirst(before))
        let hidden = state["offScreenAt"] as? Double ?? 0
        let restored = state["restoredAt"] as? Double ?? 0
        let times = received.compactMap { $0["time"] as? Double }
        try require(engine.state == .finished && engine.sent == 3 && times.count == 3 && restored > hidden &&
                    times.allSatisfy { $0 < hidden || $0 >= restored } &&
                    engine.logs.contains { $0.message.contains("已再次确认原目标窗口") },
                    "暂时离屏时不发送，原窗口恢复后继续，三次操作不重发")
        try require(Array(endings.dropFirst(firstEnd)) == [RunEnd(title: "任务已完成", sent: 3)],
                    "正常完成只报告一次结束通知，包含发送次数")

        let beforeStop = actions.count
        engine.start(plan: plan, target: target)
        try await wait { engine.sent == 1 }
        save(["action": "offscreen"], to: commandURL)
        try await wait { engine.detail.contains("正在复查") }
        engine.stop()
        try await wait { !engine.state.busy }
        save(["action": "restore"], to: commandURL)
        try await wait { (try? WindowCatalog.resolve(target))?.frame.size == target.frame.size }
        try require(engine.state == .stopped && engine.sent == 1 && actions.count == beforeStop + 1,
                    "复查期间停止后，原窗口恢复也不会继续发送")
        try require(Array(endings.dropFirst(firstEnd + 1)) == [RunEnd(title: "任务已停止", sent: 1, reason: "停止来源：停止按钮")],
                    "手动停止只报告一次结束通知，包含停止来源")

        let beforeMissing = actions.count
        engine.start(plan: plan, target: target)
        try await wait { engine.sent == 1 }
        save(["action": "offscreen"], to: commandURL)
        try await wait { !engine.state.busy }
        let newLogs = engine.logs.prefix(3)
        try require(engine.state == .failed && engine.sent == 1 && actions.count == beforeMissing + 1 &&
                    ["当前屏幕", "找不到原目标窗口", "原尺寸"].contains(where: { engine.detail.contains($0) }) &&
                    newLogs.contains { $0.message.contains("正在复查") },
                    "持续离屏超过复查时限才停止，记录具体的窗口状态")
        try require(Array(endings.dropFirst(firstEnd + 2)) == [RunEnd(title: "任务已中止", sent: 1, reason: engine.detail)],
                    "异常中止只报告一次结束通知，包含具体原因")
        save(["action": "restore"], to: commandURL)
        try await wait { (try? WindowCatalog.resolve(target))?.frame.size == target.frame.size }
    }

    func checkLoopGroups(target: WindowTarget) async throws {
        var plan = ClickPlan()
        plan.windowCoordinates = true
        plan.mode = .commandBackground
        plan.startMode = .immediate
        plan.rounds = 2
        let entry = try point("standardButton", target: target)
        let groupFirst = try point("acceptingView", target: target)
        let groupLast = try point("defaultView", target: target)
        var disabled = try point("acceptingView", target: target)
        disabled.enabled = false
        let exit = try point("standardButton", target: target)
        plan.points = [entry, groupFirst, disabled, groupLast, exit]
        try plan.createGroup(start: groupFirst.id, end: groupLast.id, name: "组内循环", rounds: 2)
        let firstAction = actions.count
        engine.start(plan: plan, target: target)
        try await wait { !engine.state.busy }
        let round = ["standardButton", "acceptingView", "defaultView", "acceptingView", "defaultView", "standardButton"]
        try require(engine.state == .finished && engine.sent == 12 && engine.total == 12 &&
                    Array(actions.dropFirst(firstAction)) == round + round,
                    "外层两轮和组内两次循环按顺序执行，跳过禁用项，进度正确")
    }

    func checkDrags(target: WindowTarget) async throws {
        var plan = ClickPlan()
        plan.windowCoordinates = true
        plan.startMode = .immediate
        let click = try point("standardButton", target: target)
        var drag = try point("acceptingView", target: target, count: 2)
        let end = CGPoint(x: drag.x + 90, y: drag.y - 20)
        drag.drag = DragMotion(end: end, duration: 0.4)
        plan.points = [click, drag, ClickPoint(name: "最后点击", x: click.x, y: click.y, interval: click.interval)]

        for mode in [ClickMode.background, .commandBackground] {
            plan.mode = mode
            let startIndex = actions.count
            let firstDrag = drags.count
            engine.start(plan: plan, target: target)
            try await wait { !engine.state.busy }
            try require(engine.state == .finished && engine.sent == 4 &&
                        Array(actions.dropFirst(startIndex)) == ["standardButton", "acceptingView", "acceptingView", "standardButton"],
                        "\(mode.title(includesDrag: true))按顺序完成点击、拖动两次、再点击")
            let received = Array(drags.dropFirst(firstDrag))
            let expectedCommand = mode == .commandBackground
            let correct = received.count == 2 && received.allSatisfy { row in
                guard let start = row["start"] as? [Double], let finish = row["end"] as? [Double],
                      let last = row["last"] as? [Double], let moves = row["moves"] as? Int,
                      let flags = row["flags"] as? UInt, let duration = row["duration"] as? Double,
                      start.count == 2, finish.count == 2 else { return false }
                return abs(finish[0] - start[0] - 90) < 1 && abs(finish[1] - start[1] - 20) < 1 &&
                    finish == last && moves >= 2 && duration >= 0.3 &&
                    NSEvent.ModifierFlags(rawValue: flags).contains(.command) == expectedCommand
            }
            try require(correct, "\(mode.title(includesDrag: true))的轨迹、终点和修饰键匹配")
        }

        plan.mode = .background
        drag.drag?.duration = 2
        plan.points = [drag]
        let firstDrag = drags.count
        engine.start(plan: plan, target: target)
        try await wait { self.lastEventType == NSEvent.EventType.leftMouseDragged.rawValue }
        engine.stop()
        try await wait { !engine.state.busy && self.drags.count == firstDrag + 1 }
        try require(engine.state == .stopped && engine.sent == 0 &&
                    lastEventType == NSEvent.EventType.leftMouseUp.rawValue,
                    "拖动中停止会松开鼠标，部分拖动不计为已完成")

        var invalid = drag
        invalid.drag?.endX = target.frame.width
        plan.points = [invalid]
        let before = actions.count
        engine.start(plan: plan, target: target)
        try require(engine.state == .failed && actions.count == before, "终点超出窗口时在按下前阻止运行")
    }

    func run() async {
        do {
            try require(AXIsProcessTrusted() && CGPreflightPostEventAccess(), "验证工具权限已就绪")
            var target = try await spawn()
            try checkOwnerResolution(target: target)
            let beforeCursor = CGEvent(source: nil)?.location
            let beforeFront = NSWorkspace.shared.frontmostApplication?.processIdentifier
            var plan = ClickPlan(); plan.windowCoordinates = true; plan.mode = .background; plan.startDelay = 0; plan.rounds = 2
            plan.points = [try point("standardButton", target: target, count: 2), try point("acceptingView", target: target)]
            var disabled = try point("defaultView", target: target); disabled.enabled = false; plan.points.append(disabled)
            engine.start(plan: plan, target: target)
            try await wait { !engine.state.busy }
            try require(engine.state == .finished && engine.sent == 6, "两轮计划精确发送六次")
            try require(actions == ["standardButton", "standardButton", "acceptingView", "standardButton", "standardButton", "acceptingView"], "真实控件收到正确顺序和次数，跳过禁用点")
            observations["cursorSnapshotUnchanged"] = CGEvent(source: nil)?.location == beforeCursor
            observations["foregroundSnapshotUnchanged"] = NSWorkspace.shared.frontmostApplication?.processIdentifier == beforeFront
            observations["note"] = "Snapshots are observations only; concurrent user activity can change pointer or foreground."

            let previousActions = actions.count
            var commandPlan = plan
            commandPlan.rounds = 1; commandPlan.mode = .commandBackground
            commandPlan.points = [try point("defaultView", target: target, count: 2)]
            engine.start(plan: commandPlan, target: target)
            try await wait { !engine.state.busy }
            try require(engine.state == .finished && engine.sent == 2 && Array(actions.dropFirst(previousActions)) == ["defaultView", "defaultView"], "显式 Command 模式收到两次特殊点击")

            try await checkDrags(target: target)
            try await checkLoopGroups(target: target)
            try await checkWindowAvailability(target: target)

            let secondaryURL = resultDir.appendingPathComponent("secondary-target.json")
            try? FileManager.default.removeItem(at: secondaryURL)
            let child = Process()
            child.executableURL = root.appendingPathComponent("Validation/build/ProbeTarget.app/Contents/MacOS/ProbeTarget")
            child.arguments = ["--target", "--secondary", "--state", secondaryURL.path]
            try child.run(); secondProcess = child
            try await wait { json(secondaryURL)["pid"] as? Int == Int(child.processIdentifier) && json(secondaryURL)["selfCheckPassed"] as? Bool == true }
            var secondWindow: WindowTarget?
            try await wait {
                secondWindow = WindowCatalog.list().first(where: { $0.pid == child.processIdentifier })
                return secondWindow != nil
            }
            guard let otherTarget = secondWindow else { throw PlanError.message("缺少第二个靶窗口") }
            var parallel = plan; parallel.rounds = 1; parallel.repeatForever = true
            parallel.points = [try point("standardButton", target: target)]
            var otherPlan = parallel
            otherPlan.points = [try point("standardButton", target: otherTarget, stateURL: secondaryURL)]
            let firstActions = actions.count
            engine.start(plan: parallel, target: target)
            secondEngine.start(plan: otherPlan, target: otherTarget)
            try await wait {
                engine.sent >= 3 && secondEngine.sent >= 3 && actions.count >= firstActions + 3 &&
                    (json(secondaryURL)["events"] as? [[String: Any]] ?? []).count >= 3
            }
            try require(engine.state.busy && secondEngine.state.busy && actions.count >= firstActions + 3 && (json(secondaryURL)["events"] as? [[String: Any]] ?? []).count >= 3, "两个真实窗口同时收到各自后台点击")
            engine.togglePause()
            try await Task.sleep(nanoseconds: 80_000_000)
            let firstPaused = engine.sent, secondBefore = secondEngine.sent
            try await wait { secondEngine.sent >= secondBefore + 2 }
            try require(engine.sent == firstPaused && engine.state == .paused, "暂停一个窗口不影响另一个窗口")
            engine.togglePause(); secondEngine.togglePause()
            engine.togglePause() // Both are now paused, as with the workspace's all-pause action.
            try await Task.sleep(nanoseconds: 100_000_000)
            let firstAllPaused = engine.sent, secondAllPaused = secondEngine.sent
            try await Task.sleep(nanoseconds: 250_000_000)
            try require(engine.sent == firstAllPaused && secondEngine.sent == secondAllPaused, "多任务暂停后均不再点击")
            engine.stop(); secondEngine.stop()
            try await wait { !engine.state.busy && !secondEngine.state.busy }
            try require(engine.state == .stopped && secondEngine.state == .stopped, "多个运行器可同时停止并释放按键")
            secondProcess?.terminate(); secondProcess = nil

            plan.rounds = 1; plan.repeatForever = true; plan.points = [try point("standardButton", target: target)]
            engine.start(plan: plan, target: target)
            try await wait { engine.sent >= 1 }
            engine.togglePause(); try await Task.sleep(nanoseconds: 80_000_000)
            let pausedSent = engine.sent, pausedActions = actions.count
            try await Task.sleep(nanoseconds: 300_000_000)
            try require(engine.state == .paused && engine.sent == pausedSent && actions.count == pausedActions, "暂停后不继续发送或触发点击")
            engine.togglePause(); try await wait { engine.sent > pausedSent }
            engine.stop(); try await wait { !engine.state.busy }
            let stoppedActions = actions.count
            try await Task.sleep(nanoseconds: 250_000_000)
            try require(engine.state == .stopped && actions.count == stoppedActions, "继续后可停止，停止后不再点击")

            target = try await spawn()
            plan.repeatForever = false; plan.points = [try point("standardButton", target: target, count: 4)]
            engine.start(plan: plan, target: target)
            try await wait { engine.sent >= 1 }
            save(["action": "move", "x": 240, "y": 240], to: commandURL)
            try await wait { !engine.state.busy }
            try require(engine.state == .finished && engine.sent == 4 && actions.count == 4, "窗口移动后仍点中原控件")

            plan.repeatForever = true; plan.points = [try point("standardButton", target: target)]
            engine.start(plan: plan, target: target)
            try await wait { engine.sent >= 1 }
            save(["action": "resize"], to: commandURL)
            try await wait { !engine.state.busy }
            try require(engine.state == .failed && engine.sent == 1 && engine.detail.contains("大小"), "窗口尺寸持续改变会停止，变化后不发送")

            target = try await spawn()
            plan.points = [try point("standardButton", target: target)]
            engine.start(plan: plan, target: target)
            try await wait { engine.sent >= 1 }
            save(["action": "close"], to: commandURL)
            try await wait { !engine.state.busy }
            // macOS can shrink a closing window before removing it from the list;
            // stopping on that size change is also the required safe outcome.
            try require(engine.state == .failed && engine.sent == 1 &&
                        ["关闭", "大小", "当前屏幕"].contains(where: { engine.detail.contains($0) }), "窗口关闭或进入关闭动画后停止")

            target = try await spawn()
            var finalPoint = try point("standardButton", target: target)
            finalPoint.interval = 0.4
            plan.points = [finalPoint]
            engine.start(plan: plan, target: target)
            try await wait { engine.sent == 1 }
            process?.terminate()
            try await wait { !engine.state.busy }
            try require(engine.state == .failed && engine.sent == 1 && engine.detail.contains("进程已结束"),
                        "窗口所属进程真正结束时停止，且不多发送一次")

            save(["status": "passed", "checks": checks, "observations": observations], to: reportURL)
            label.stringValue = "正式版核心集成测试全部通过。\n结果：Validation/results/production-integration.json"
        } catch {
            engine.shutdown(); secondEngine.shutdown()
            save(["status": "failed", "error": error.localizedDescription, "checks": checks, "observations": observations, "engine": engine.detail], to: reportURL)
            label.stringValue = "测试中止：" + error.localizedDescription
        }
        process?.terminate(); process = nil; secondProcess?.terminate(); secondProcess = nil
    }
    func applicationWillTerminate(_ notification: Notification) { engine.shutdown(); secondEngine.shutdown(); process?.terminate(); secondProcess?.terminate() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct ProductionIntegration {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let controller = IntegrationController(); app.delegate = controller
        app.run(); withExtendedLifetime(controller) {}
    }
}
