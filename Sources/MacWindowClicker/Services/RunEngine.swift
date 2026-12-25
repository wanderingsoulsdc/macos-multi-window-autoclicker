import AppKit
import Combine
import ApplicationServices
import ClickerCore

enum RunState: Equatable {
    case idle, scheduled, waiting, countdown, running, reconnecting, paused, stopping, finished, stopped, failed
    var busy: Bool { [.scheduled, .waiting, .countdown, .running, .reconnecting, .paused, .stopping].contains(self) }
    var title: String {
        switch self {
        case .idle: return "准备就绪"
        case .scheduled: return "等待定时启动"
        case .waiting: return "等待前台任务"
        case .countdown: return "即将开始"
        case .running: return "正在运行"
        case .reconnecting: return "等待窗口重连"
        case .paused: return "已暂停"
        case .stopping: return "正在停止"
        case .finished: return "发送已结束"
        case .stopped: return "已停止"
        case .failed: return "运行已中止"
        }
    }
}

struct RunEnd: Equatable {
    let title: String
    let sent: Int
    var reason: String? = nil
}

@MainActor
final class RunEngine: ObservableObject {
    @Published private(set) var state: RunState = .idle
    @Published private(set) var sent = 0
    @Published private(set) var total: Int?
    @Published private(set) var currentRound = 0
    @Published private(set) var currentPoint: UUID?
    @Published private(set) var detail = "添加步骤，然后开始。"
    @Published private(set) var countdown: Double = 0
    @Published private(set) var scheduledDate: Date?
    @Published private(set) var logs: [RunRecord] = []
    var onReconnect: ((WindowTarget) -> Bool)?
    var onEnd: ((RunEnd) -> Void)?
    private let history: RunHistory?
    private var task: Task<Void, Never>?
    private var closingRun = false
    private var lastStep: String?
    private var stopSource: String?
    private let emitter = ClickEmitter()
    private static var windowQueues: [pid_t: ForegroundQueue] = [:]
    @Published private var dragging = false
    private var resumeState: RunState = .running
    private var pauseSequence = 0
    var backgroundAvailable: Bool { emitter.backgroundAvailable }
    var statusTitle: String { state == .paused && dragging ? "本次拖动结束后暂停" : state.title }
    var countdownText: String? {
        guard state == .countdown || state == .reconnecting || (state == .paused && countdown > 0) else { return nil }
        let seconds = Int(ceil(countdown))
        if seconds < 60 { return "\(seconds) 秒" }
        return String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
    var sentSummary: String {
        let count = sent.formatted()
        if let total { return "已发送 \(count) / \(total.formatted()) 次" }
        return "已发送 \(count) 次"
    }

    init(history: RunHistory? = nil) {
        self.history = history
        logs = history?.recent() ?? []
        if let last = logs.first, !last.closesRun {
            note("上次任务没有留下结束记录，重新打开后需要手动启动。", closesRun: true)
        }
    }

    func note(_ message: String, closesRun: Bool = false) {
        let record = RunRecord(message: message, closesRun: closesRun)
        logs = [record] + logs.prefix(RunHistory.visibleLimit - 1)
        history?.append(record)
    }

    func start(plan: ClickPlan, target: WindowTarget?) {
        guard !state.busy else { return }
        let timing: LaunchTiming
        do {
            try plan.validateForRun()
            timing = try plan.launchTiming()
            guard plan.windowCoordinates == (target != nil) else { throw PlanError.message("请先选择目标窗口。") }
            if plan.reconnectSeconds != nil, let target,
               target.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw PlanError.message("无法读取窗口标题，请检查录屏权限或关闭自动重连。")
            }
            if plan.mode != .foreground && !emitter.backgroundAvailable { throw PlanError.message("本系统未提供后台窗口接口，请手动选择其他模式。") }
            guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else { throw PlanError.message("请先开启辅助功能权限；如果刚授权，请退出并重新打开本应用。") }
            let points = plan.runnablePoints
            if let target, plan.conditions.isEmpty, points.contains(where: { $0.imageClick == nil }) {
                _ = try WindowCatalog.resolve(target)
            }
            if plan.runnableBlocks.contains(where: \.containsImageCondition), !CGPreflightScreenCaptureAccess() {
                throw PlanError.message("图片判断条件需要屏幕录制权限，请在「设置」中检查权限。")
            }
            for point in points {
                if let config = point.imageClick {
                    guard CGPreflightScreenCaptureAccess() else { throw PlanError.message("找图需要屏幕录制权限，请在「设置」中检查权限。") }
                    _ = try ImageMatcher(config)
                } else if target == nil {
                    _ = try resolve(point: point, target: nil)
                }
            }
        } catch {
            state = .failed; detail = error.localizedDescription
            note("启动失败 · \(detail)", closesRun: true)
            onEnd?(RunEnd(title: "任务未启动", sent: 0, reason: detail))
            return
        }
        sent = 0; total = plan.totalClicks; currentRound = 0; currentPoint = nil
        lastStep = nil; closingRun = false; stopSource = nil
        note("任务已提交 · \(plan.startMode.title) · \(plan.mode.title(includesDrag: plan.includesDrag))")
        let delay: TimeInterval
        switch timing {
        case .after(let seconds):
            delay = seconds
            countdown = plan.mode == .foreground ? 0 : seconds
            state = plan.mode == .foreground ? .waiting : (seconds > 0 ? .countdown : .running)
            detail = seconds > 0 ? "请准备好目标窗口。" : "正在开始。"
        case .at(let date):
            delay = 0
            scheduledDate = date
            state = .scheduled
            detail = "预约开始时间：\(date.formatted(date: .abbreviated, time: .standard))"
            note(detail)
        }
        let initialWindows = plan.reconnectSeconds == nil ? [] : WindowCatalog.list(matchingApplication: target)
        task = Task { @MainActor [weak self] in
            guard let self = self else { return }
            do {
                try await self.checkpoint()
                if case .at(let date) = timing {
                    try await self.wait(until: date)
                    self.scheduledDate = nil
                }
                var activeTarget = target
                var restarting = false
                var existingWindows = initialWindows
                while true {
                    do {
                        if restarting, let seconds = plan.reconnectDelaySeconds, seconds > 0 {
                            self.countdown = Double(seconds)
                            self.state = .countdown
                            self.detail = "窗口已重连，等待 \(seconds) 秒后从第 1 轮开始。"
                            self.note(self.detail)
                            try await self.wait(Double(seconds), isCountdown: true, monitoring: activeTarget)
                            self.countdown = 0
                        }
                        try await self.runRounds(plan, target: activeTarget, delay: restarting ? 0 : delay)
                        break
                    } catch {
                        try Task.checkCancellation()
                        guard let lost = activeTarget, let seconds = plan.reconnectSeconds else { throw error }
                        activeTarget = try await self.reconnect(lost, seconds: seconds, excluding: existingWindows,
                                                                after: error)
                        existingWindows = WindowCatalog.list(matchingApplication: activeTarget)
                        restarting = true
                        self.note("窗口已重连 · 此前已发送 \(self.sent) 次，从第 1 轮开头重新执行。")
                        self.sent = 0
                        self.currentRound = 0
                        self.lastStep = nil
                    }
                }
                self.state = .finished
                self.detail = "已发送 \(self.sent) 次，请在目标软件中确认效果。"
                self.note(self.detail, closesRun: true)
                self.onEnd?(RunEnd(title: "任务已完成", sent: self.sent))
            } catch is CancellationError {
                self.state = .stopped
                let cancelledSchedule = self.scheduledDate != nil
                self.detail = cancelledSchedule ? "已取消预约。" : "已停止，已发送 \(self.sent) 次完整操作。"
                if !self.closingRun {
                    self.note(self.detail, closesRun: true)
                    self.onEnd?(RunEnd(title: cancelledSchedule ? "预约已取消" : "任务已停止", sent: self.sent,
                                       reason: self.stopSource.map { "停止来源：\($0)" }))
                }
            } catch {
                self.state = .failed; self.detail = error.localizedDescription
                let step = self.lastStep.map { "\($0) · " } ?? ""
                self.note("运行已中止 · 已发送 \(self.sent) 次 · \(step)\(self.detail)", closesRun: true)
                if !self.closingRun { self.onEnd?(RunEnd(title: "任务已中止", sent: self.sent, reason: self.detail)) }
            }
            self.currentPoint = nil
            self.countdown = 0
            self.scheduledDate = nil
            self.task = nil
        }
    }

    private func reconnect(_ target: WindowTarget, seconds: Int,
                           excluding existingWindows: [WindowTarget], after failure: Error) async throws -> WindowTarget {
        try await checkpoint()
        let clock = ContinuousClock()
        let timeout = Duration.seconds(seconds)
        var remaining = timeout
        state = .reconnecting
        currentPoint = nil
        var closed = false
        var previous: WindowTarget?
        while remaining > .zero {
            try await checkpoint()
            let start = clock.now
            let pause = pauseSequence
            let displaySeconds = Double(remaining.components.seconds) + (remaining.components.attoseconds > 0 ? 1 : 0)
            if countdown != displaySeconds { countdown = displaySeconds }
            // Closing animations can change screenshot geometry before the old ID disappears.
            if !closed {
                if WindowCatalog.isClosed(target) {
                    closed = true
                    detail = "等待「\(target.title)」重新打开，重连后从头执行。"
                    note("已确认原窗口关闭 · 等待重连（总限时 \(seconds) 秒）。")
                } else {
                    if remaining == timeout {
                        detail = "正在复查原窗口状态。"
                        note("\(detail) · \(failure.localizedDescription)")
                    }
                    // A healthy original window means this was an unrelated error.
                    if timeout - remaining >= .seconds(1),
                       (try? WindowCatalog.resolve(target)) != nil {
                        throw failure
                    }
                    try await clock.sleep(for: min(.milliseconds(100), remaining))
                    remaining -= start.duration(to: clock.now)
                    continue
                }
            }
            let windows = await Task.detached {
                WindowCatalog.list(includeTitles: true, matchingApplication: target)
            }.value
            try Task.checkCancellation()
            if pause != pauseSequence { previous = nil; continue }
            let candidate = WindowCatalog.replacement(for: target, in: windows, excluding: existingWindows)
            // Require two snapshots so the replacement has a chance to settle.
            if let candidate, previous?.isSameWindow(as: candidate) == true,
               previous?.frame.size == candidate.frame.size,
               let current = try? WindowCatalog.resolve(candidate),
               current.frame.size == candidate.frame.size,
               start.duration(to: clock.now) < remaining, onReconnect?(current) == true {
                countdown = 0
                state = .running
                return current
            }
            previous = candidate
            let elapsed = start.duration(to: clock.now)
            if elapsed >= remaining { break }
            try await clock.sleep(for: min(.milliseconds(250), remaining - elapsed))
            remaining -= start.duration(to: clock.now)
        }
        guard closed else { throw failure }
        throw PlanError.message("重连超时 · \(seconds) 秒内未找到同一应用中唯一可用的同名窗口。")
    }

    private func runRounds(_ plan: ClickPlan, target: WindowTarget?, delay: Double) async throws {
        let reservation = UUID()
        defer { if plan.mode == .foreground { ForegroundQueue.shared.release(reservation) } }
        if plan.startMode == .scheduled {
            if let target {
                _ = try WindowCatalog.resolve(target)
            } else {
                for point in plan.runnablePoints where point.imageClick == nil {
                    _ = try resolve(point: point, target: nil)
                }
            }
        }
        if plan.mode == .foreground {
            state = .waiting
            detail = "等待前台任务。"
            try await ForegroundQueue.shared.acquire(reservation)
            try await checkpoint()
            countdown = delay
            state = delay > 0 ? .countdown : .running
            detail = "已轮到此任务，请将目标窗口置于前台。"
        }
        let monitoredWindow = plan.reconnectSeconds == nil ? nil : target
        try await wait(delay, isCountdown: true, monitoring: monitoredWindow)
        countdown = 0
        state = .running
        note("开始：\(plan.mode.title(includesDrag: plan.includesDrag))，\(plan.repeatForever ? "持续循环" : "\(plan.rounds) 轮")。")
        let blocks = plan.runnableBlocks
        var round = 1
        while plan.repeatForever || round <= plan.rounds {
            currentRound = round
            try await executeBlocks(blocks, plan: plan, target: target, context: "第 \(round) 轮")
            try await waitBetweenRounds(try plan.delayAfterRound(round), context: "第 \(round) 轮",
                                        next: "下一轮", monitoring: monitoredWindow)
            round += 1
        }
    }

    private func executeBlocks(_ blocks: [ExecutionBlock], plan: ClickPlan, target: WindowTarget?,
                               context: String) async throws {
        for block in blocks {
            if let group = block.group {
                if let condition = group.condition {
                    currentPoint = nil
                    lastStep = context + " · " + group.title
                    detail = context + " · 正在判断「\(condition.title)」"
                    let matches = try await evaluate(condition, target: target)
                    let branch = matches ? block.children : block.otherwiseChildren
                    let branchName = matches ? "成立" : "否则"
                    let outcome = branch.isEmpty ? "分支为空，继续下一项。" : "执行「\(branchName)」分支。"
                    detail = context + " · 「\(condition.title)」" + (matches ? "成立，" : "未满足，") + outcome
                    if !matches || currentRound == 1 { note(detail) }
                    try await executeBlocks(branch, plan: plan, target: target,
                                            context: context + " · " + group.title + " · " + branchName)
                    continue
                }
                for cycle in 1...group.rounds {
                    let groupContext = context + " · \(group.title) \(cycle)/\(group.rounds)"
                    try await executeBlocks(block.children, plan: plan, target: target, context: groupContext)
                    try await waitBetweenRounds(try group.delayAfterRound(cycle), context: groupContext,
                                                next: "下一次组内循环", monitoring: plan.reconnectSeconds == nil ? nil : target)
                }
            } else {
                let index = block.indices.lowerBound
                let point = plan.points[index]
                try await executeStep(point, target: target, plan: plan,
                                      context: context + " · " + point.displayName(at: index))
            }
        }
    }

    private func evaluate(_ condition: ExecutionCondition, target: WindowTarget?) async throws -> Bool {
        try await checkpoint()
        let seconds: Double
        let matcher: ImageMatcher?
        switch condition {
        case .windowSize(_, _, let timeout):
            seconds = Double(timeout)
            matcher = nil
        case .imageFound(let sample):
            seconds = sample.timeout
            matcher = try ImageMatcher(sample)
        case .taskRound, .everyTaskRounds:
            return condition.matchesTaskRound(currentRound)
        }
        guard let target else { return false }
        let clock = ContinuousClock()
        var remaining = Duration.seconds(seconds)
        repeat {
            try await checkpoint()
            let started = clock.now
            let pause = pauseSequence
            if let matcher {
                do {
                    let preview = try await ImageRecognition.capture(target)
                    let match = try await ImageRecognition.match(matcher, in: preview)
                    try Task.checkCancellation()
                    if pause != pauseSequence { continue }
                    if case .found = match, try WindowCatalog.resolve(target).frame.size == preview.logicalSize { return true }
                } catch is CaptureSizeChanged {
                    // A frame captured during a resize cannot establish an image match.
                }
            } else if condition.matchesWindowSize(try WindowCatalog.resolve(target).frame.size) {
                return true
            }
            if pause != pauseSequence { continue }
            remaining -= started.duration(to: clock.now)
            guard remaining > .zero else { return false }
            let beforeSleep = clock.now
            try await clock.sleep(for: min(remaining, .milliseconds(200)))
            if pause == pauseSequence { remaining -= beforeSleep.duration(to: clock.now) }
        } while remaining > .zero
        return false
    }

    private func waitBetweenRounds(_ interval: Double, context: String, next: String,
                                   monitoring target: WindowTarget?) async throws {
        guard interval > 0 else { return }
        let seconds = interval.formatted(.number.precision(.fractionLength(0...2)))
        currentPoint = nil
        detail = "\(context) 完成 · 等待 \(seconds) 秒后开始\(next)。"
        note(detail)
        try await wait(interval, monitoring: target)
    }

    private func executeStep(_ point: ClickPoint, target: WindowTarget?, plan: ClickPlan, context: String) async throws {
        let mode = plan.mode
        let matcher = try point.imageClick.map(ImageMatcher.init)
        for repetition in 1...point.count {
            let stepDetail = "\(context) · \(repetition)/\(point.count)"
            lastStep = stepDetail
            do {
                if let matcher, let config = point.imageClick, let target {
                    guard try await executeImage(point, matcher: matcher, config: config, target: target,
                                                 mode: mode, stepDetail: stepDetail) else { break }
                } else {
                    try await execute(point, target: target, mode: mode, stepDetail: stepDetail)
                }
            } catch is WindowPointOutOfBounds {
                detail = stepDetail + " · 操作点超出当前窗口，已跳过此步骤。"
                note(detail)
                break
            } catch is DragSizeChanged {
                detail = stepDetail + " · 窗口在拖动中改变大小，已松开鼠标并跳过此步骤。"
                note(detail)
                break
            }
            if sent < Int.max { sent += 1 }
            if repetition == point.count || repetition.isMultiple(of: 50) { note(stepDetail + "，已发送。") }
            try await wait(point.interval, monitoring: plan.reconnectSeconds == nil ? nil : target)
        }
    }

    func togglePause() {
        if state == .paused { state = resumeState; note("继续运行。") }
        else if state == .running || state == .countdown || state == .waiting || state == .scheduled || state == .reconnecting {
            pauseSequence &+= 1
            resumeState = state
            state = .paused
            note(dragging ? "当前拖动结束后暂停。" : "已暂停。")
        }
    }
    func stop(source: String = "停止按钮") {
        guard state.busy, state != .stopping else { return }
        stopSource = source
        note("收到停止指令 · \(source)")
        state = .stopping
        task?.cancel()
    }
    func shutdown(reason: String = "退出程序", reportEnd: Bool = false) {
        if state.busy, !closingRun {
            closingRun = true
            note("\(reason)，任务结束 · 已发送 \(sent) 次完整操作。", closesRun: true)
            if reportEnd { onEnd?(RunEnd(title: "任务已停止", sent: sent, reason: reason)) }
            state = .stopping
            task?.cancel()
        }
        emitter.releasePendingButton()
    }
    private func checkpoint() async throws {
        try Task.checkCancellation()
        while state == .paused { try await Task.sleep(nanoseconds: 50_000_000) }
        try Task.checkCancellation()
    }
    private func wait(until date: Date) async throws {
        while true {
            try await checkpoint()
            let remaining = date.timeIntervalSinceNow
            if remaining <= 0 { return }
            try await Task.sleep(for: .seconds(min(1, remaining)))
        }
    }
    private func wait(_ seconds: Double, isCountdown: Bool = false, monitoring target: WindowTarget? = nil) async throws {
        var nextCheck = ContinuousClock.now.advanced(by: .milliseconds(500))
        var remaining = seconds
        while remaining > 0 {
            try await checkpoint()
            let start = ProcessInfo.processInfo.systemUptime
            try await Task.sleep(nanoseconds: UInt64(min(0.05, remaining) * 1_000_000_000))
            if state != .paused { remaining -= ProcessInfo.processInfo.systemUptime - start }
            if let target, state != .paused, ContinuousClock.now >= nextCheck {
                if WindowCatalog.isClosed(target) { throw WindowLookupError.missing(target.id) }
                nextCheck = ContinuousClock.now.advanced(by: .milliseconds(500))
            }
            if isCountdown && ceil(countdown) != ceil(remaining) { countdown = max(0, remaining) }
        }
        try await checkpoint()
    }

    private func executeImage(_ point: ClickPoint, matcher: ImageMatcher, config: ImageClick,
                              target: WindowTarget, mode: ClickMode, stepDetail: String) async throws -> Bool {
        let clock = ContinuousClock()
        var remaining = Duration.seconds(config.timeout)
        currentPoint = point.id
        detail = stepDetail + " · 正在找图"
        var reason = "未找到可用的匹配位置。"
        var resizing = false
        repeat {
            try await checkpoint()
            let pause = pauseSequence
            let started = clock.now
            do {
                let preview = try await ImageRecognition.capture(target)
                let match = try await ImageRecognition.match(matcher, in: preview)
                try Task.checkCancellation()
                if pause != pauseSequence { continue }
                resizing = false
                switch match {
                case .ambiguous:
                    reason = "找到多个相似位置，请缩小搜索范围。"
                case .missing:
                    reason = "未找到可用的匹配位置。"
                case .found(let rect):
                    var matchedPoint = point
                    matchedPoint.x = rect.midX
                    matchedPoint.y = rect.midY
                    if try await sendImageMatch(matchedPoint, target: target, size: preview.logicalSize, mode: mode,
                                                stepDetail: stepDetail, pause: pause) { return true }
                    if pause != pauseSequence { continue }
                    reason = "匹配位置需要重新确认。"
                }
            } catch is CaptureSizeChanged {
                _ = try WindowCatalog.resolve(target)
                resizing = true
                reason = "窗口尺寸仍在变化，截图需要重新确认。"
            }
            remaining -= started.duration(to: clock.now)
            if remaining <= .zero { break }
            let delay = min(remaining, .milliseconds(300))
            let delayStart = clock.now
            try await clock.sleep(for: delay)
            if pause == pauseSequence { remaining -= delayStart.duration(to: clock.now) }
        } while remaining > .zero
        try await checkpoint()
        let failure = "找图超时 · " + reason
        if !resizing && config.onTimeout == .stop { throw PlanError.message(failure) }
        detail = stepDetail + " · " + failure + " 已跳过此步骤。"
        note(detail)
        return false
    }

    private func sendImageMatch(_ point: ClickPoint, target: WindowTarget, size: CGSize, mode: ClickMode,
                                stepDetail: String, pause: Int) async throws -> Bool {
        let queue = Self.windowQueue(for: target)
        let reservation = UUID()
        let queuedAt = ContinuousClock.now
        try await queue.acquire(reservation)
        defer { releaseWindowQueue(queue, reservation: reservation, target: target) }
        try Task.checkCancellation()
        guard pause == pauseSequence, queuedAt.duration(to: .now) < .milliseconds(500) else { return false }
        let resolved = try resolve(point: point, target: target, snapshotSize: size)
        detail = stepDetail
        try await send(point, resolved: resolved, mode: mode)
        return true
    }

    private static func windowQueue(for target: WindowTarget) -> ForegroundQueue {
        if let queue = windowQueues[target.pid] { return queue }
        let queue = ForegroundQueue()
        windowQueues[target.pid] = queue
        return queue
    }

    private func releaseWindowQueue(_ queue: ForegroundQueue, reservation: UUID, target: WindowTarget) {
        queue.release(reservation)
        if !queue.isOccupied { Self.windowQueues[target.pid] = nil }
    }

    private func execute(_ point: ClickPoint, target: WindowTarget?, mode: ClickMode, stepDetail: String) async throws {
        let clock = ContinuousClock()
        var retryUntil: ContinuousClock.Instant?
        while true {
            try await checkpoint()
            do {
                // Complete each mouse gesture before sending another one to this app.
                let reservation = UUID()
                let queue = target.map(Self.windowQueue)
                try await queue?.acquire(reservation)
                defer {
                    if let target, let queue {
                        releaseWindowQueue(queue, reservation: reservation, target: target)
                    }
                }
                if state == .paused { continue }
                try Task.checkCancellation()

                let resolved = try resolve(point: point, target: target)
                if retryUntil != nil { note("已再次确认原目标窗口，继续当前步骤。") }
                currentPoint = point.id
                detail = stepDetail
                try await send(point, resolved: resolved, mode: mode)
                return
            } catch where mode != .foreground && (error as? WindowLookupError)?.canRetry == true {
                // Only a preflight lookup can reach this catch. No mouse event has been posted.
                let now = clock.now
                if retryUntil == nil {
                    retryUntil = now.advanced(by: .milliseconds(500))
                    detail = "暂时无法确认目标窗口，正在复查。"
                    note(detail)
                }
                guard let deadline = retryUntil, now < deadline else { throw error }
                try await clock.sleep(until: min(deadline, now.advanced(by: .milliseconds(50))))
            }
        }
    }

    private typealias ResolvedAction = (position: CGPoint, end: CGPoint?, window: WindowTarget?)

    private func send(_ point: ClickPoint, resolved: ResolvedAction, mode: ClickMode) async throws {
        if mode == .foreground, let window = resolved.window {
            try requireForeground(window, at: resolved.position)
        }
        guard let drag = point.drag, let end = resolved.end else {
            try await emitter.send(at: resolved.position, window: resolved.window, mode: mode)
            return
        }
        if mode == .foreground, let window = resolved.window { try requireForeground(window, at: end) }
        dragging = true
        defer { dragging = false }
        try await emitter.drag(from: resolved.position, to: end, duration: drag.duration,
                               window: resolved.window, mode: mode) { position in
            if let window = resolved.window {
                try WindowCatalog.requireUnchangedDuringDrag(window)
                if mode == .foreground { try self.requireForeground(window, at: position) }
            } else if !Coordinates.isOnDisplay(position, displays: WindowCatalog.displayFrames) {
                throw PlanError.message("拖动路径超出屏幕，已停止。")
            }
        }
    }

    private func requireForeground(_ window: WindowTarget, at position: CGPoint) throws {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid,
              WindowCatalog.isUnobstructed(window, at: position) else {
            throw PlanError.message("前台模式下，目标窗口须在前台且操作位置无遮挡。请调整后重试。")
        }
    }

    private struct WindowPointOutOfBounds: Error {}

    private func resolve(point: ClickPoint, target: WindowTarget?, snapshotSize: CGSize? = nil) throws -> ResolvedAction {
        if let target {
            let current = try WindowCatalog.resolve(target)
            if let snapshotSize, current.frame.size != snapshotSize { throw CaptureSizeChanged() }
            func global(_ local: CGPoint) throws -> CGPoint {
                guard Coordinates.contains(local, size: current.frame.size) else { throw WindowPointOutOfBounds() }
                return CGPoint(x: current.frame.minX + local.x, y: current.frame.minY + local.y)
            }
            return (try global(point.position), try point.drag.map { try global($0.end) }, current)
        }
        let displays = WindowCatalog.displayFrames
        guard Coordinates.isOnDisplay(point.position, displays: displays) else {
            throw PlanError.message("点击点不在任何已连接屏幕内，请检查坐标。")
        }
        if let drag = point.drag, !Coordinates.dragIsOnDisplays(from: point.position, to: drag.end, displays: displays) {
            throw PlanError.message("拖动路径超出屏幕，请检查起点和终点。")
        }
        return (point.position, point.drag?.end, nil)
    }
}
