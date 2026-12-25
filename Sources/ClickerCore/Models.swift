import Foundation
import CoreGraphics

public enum ClickMode: String, Codable, CaseIterable, Identifiable {
    case background, commandBackground, foreground
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .background: return "后台普通点击"
        case .commandBackground: return "后台 Command 点击"
        case .foreground: return "前台点击（占用鼠标）"
        }
    }

    public func title(includesDrag: Bool) -> String {
        guard includesDrag else { return title }
        switch self {
        case .background: return "后台普通模式"
        case .commandBackground: return "后台 Command 模式"
        case .foreground: return "前台模式（占用鼠标）"
        }
    }
}

public struct DragMotion: Codable, Equatable {
    public static let durationRange = 0.1...10.0
    public var endX: Double
    public var endY: Double
    public var duration: Double

    public init(end: CGPoint, duration: Double = 0.5) {
        endX = end.x
        endY = end.y
        self.duration = duration
    }

    public var end: CGPoint { CGPoint(x: endX, y: endY) }

    public static func position(from start: CGPoint, to end: CGPoint, fraction: Double) -> CGPoint {
        if fraction >= 1 { return end }
        return CGPoint(x: start.x + (end.x - start.x) * fraction,
                       y: start.y + (end.y - start.y) * fraction)
    }
}

public struct ClickPoint: Codable, Identifiable, Equatable {
    public var id: UUID
    public var name: String
    public var x: Double
    public var y: Double
    public var count: Int
    public var interval: Double
    public var enabled: Bool
    public var drag: DragMotion?
    public var imageClick: ImageClick?
    public var groupID: UUID?
    public var inOtherwise: Bool?
    public init(id: UUID = UUID(), name: String = "", x: Double = 0, y: Double = 0,
                count: Int = 1, interval: Double = 0.5, enabled: Bool = true, drag: DragMotion? = nil,
                imageClick: ImageClick? = nil) {
        self.id = id; self.name = name; self.x = x; self.y = y
        self.count = count; self.interval = interval; self.enabled = enabled
        self.drag = drag
        self.imageClick = imageClick
    }
    public var position: CGPoint { CGPoint(x: x, y: y) }
    public var kind: String {
        if imageClick != nil { return "找图并点击" }
        return drag == nil ? "点击点" : "拖动"
    }
    public func displayName(at index: Int) -> String { name.isEmpty ? "\(kind) \(index + 1)" : name }
}

public struct TargetHint: Codable, Equatable {
    public var owner: String
    public var title: String
    public var bundleID: String?
    public init(owner: String, title: String, bundleID: String?) {
        self.owner = owner; self.title = title; self.bundleID = bundleID
    }
}

public enum StartMode: String, Codable, CaseIterable, Identifiable {
    case immediate, countdown, scheduled

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .immediate: return "立即启动"
        case .countdown: return "倒计时启动"
        case .scheduled: return "指定时间启动"
        }
    }
}

public struct RoundInterval: Codable, Equatable {
    public static let secondsRange = 0.0...86_400.0
    public static let roundRange = 1...999_999
    public var minimum: Double
    public var maximum: Double?
    private var waitEveryRounds: Int?
    public var everyRounds: Int {
        get { waitEveryRounds ?? 1 }
        set { waitEveryRounds = newValue == 1 ? nil : newValue }
    }

    public init(minimum: Double, maximum: Double? = nil, everyRounds: Int = 1) {
        self.minimum = minimum
        self.maximum = maximum
        self.everyRounds = everyRounds
    }

    public func validate() throws {
        let upper = maximum ?? minimum
        guard Self.secondsRange.contains(minimum), Self.secondsRange.contains(upper), minimum <= upper else {
            throw PlanError.message("轮次间隔须在 0～86,400 秒内，最短时间不能大于最长时间。")
        }
        guard Self.roundRange.contains(everyRounds) else {
            throw PlanError.message("请输入 1～999,999，设定每几轮等待一次。")
        }
    }

    func delay(after round: Int) throws -> Double {
        try validate()
        guard round.isMultiple(of: everyRounds) else { return 0 }
        if let maximum { return Double.random(in: minimum...maximum) }
        return minimum
    }
}

public struct ClickPlan: Codable, Equatable {
    public static let maximumSteps = 500
    public var version = 1
    public var name = "我的点击方案"
    public var windowCoordinates = false
    public var targetHint: TargetHint?
    public var points: [ClickPoint] = [] {
        didSet {
            pruneEmptyGroups()
            updateExecutionOrder()
            updateFormatVersion()
        }
    }
    public internal(set) var groupSettings: [LoopGroup]?
    var executionOrder: [UUID]?
    public var mode: ClickMode = .foreground
    public var rounds = 1
    public var repeatForever = false
    public var startDelay: Double = 3
    // Optional so existing workspace and exported plans still decode.
    public var startModeOverride: StartMode?
    public var scheduledStart: Date?
    public static let defaultReconnectSeconds = 30
    public static let reconnectRange = 1...3600
    public var reconnectSeconds: Int?
    public static let reconnectDelayRange = 0...3600
    public var reconnectDelaySeconds: Int?
    public var roundInterval: RoundInterval? {
        didSet { updateFormatVersion() }
    }
    public init() {}
    public var startMode: StartMode {
        get { startModeOverride ?? (startDelay == 0 ? .immediate : .countdown) }
        set { startModeOverride = newValue }
    }
    public var activePoints: [ClickPoint] { points.filter(\.enabled) }
    public var includesDrag: Bool { points.contains { $0.drag != nil } }
    public var includesImageClick: Bool { points.contains { $0.imageClick != nil } }
    public var conditions: [ExecutionCondition] { (groupSettings ?? []).compactMap(\.condition) }
    public var imageSampleBytes: Int {
        let conditionBytes = conditions.reduce(0) { $0 + ($1.imageSample?.pixels.count ?? 0) }
        return points.reduce(conditionBytes) { $0 + ($1.imageClick?.pixels.count ?? 0) }
    }

    private var hasNestedGroups: Bool { groupSettings?.contains { $0.parentID != nil } == true }
    private var hasGroupIntervals: Bool { groupSettings?.contains { $0.roundInterval != nil } == true }

    mutating func updateFormatVersion() {
        guard (1...11).contains(version) else { return }
        if executionOrder != nil || groupSettings?.contains(where: { $0.hasOtherwise == true }) == true { version = 11 }
        else if !conditions.isEmpty { version = 10 }
        else if hasGroupIntervals { version = 8 }
        else if hasNestedGroups { version = 7 }
        else if let roundInterval { version = roundInterval.everyRounds == 1 ? 5 : 6 }
        else if includesImageClick { version = 4 }
        else { version = points.contains { $0.groupID != nil } ? 3 : (includesDrag ? 2 : 1) }
    }

    public enum DuplicatePlacement { case belowEach, bottom }
    public enum MovePlacement { case before, after, inside, otherwise }

    public mutating func keepOnlyStep(_ original: ClickPoint) {
        var point = original
        point.groupID = nil
        point.inOtherwise = nil
        groupSettings = nil
        executionOrder = nil
        points = [point]
    }

    /// Copy a snapshot of the requested steps in execution order.
    @discardableResult
    public mutating func duplicateSteps(_ ids: Set<UUID>, placement: DuplicatePlacement) -> UUID? {
        let originals = points.enumerated().filter { ids.contains($0.element.id) }
        guard !originals.isEmpty, points.count + originals.count <= Self.maximumSteps else { return nil }
        let copies = originals.map { index, original in
            var copy = original
            copy.id = UUID()
            copy.name = original.displayName(at: index) + " 副本"
            if placement == .bottom { copy.groupID = nil; copy.inOtherwise = nil }
            return copy
        }
        switch placement {
        case .belowEach:
            let insertions = Dictionary(uniqueKeysWithValues: zip(originals.map { $0.element.id }, copies))
            executionOrder = executionOrder?.flatMap { id in
                if let copy = insertions[id] { return [id, copy.id] }
                return [id]
            }
            points = points.flatMap { original in
                if let copy = insertions[original.id] { return [original, copy] }
                return [original]
            }
        case .bottom:
            points.append(contentsOf: copies)
        }
        return copies.first?.id
    }

    public var clicksPerRound: Int {
        executionBlocks.reduce(0) { count, block in
            let sum = count.addingReportingOverflow(block.countOperations(in: points))
            return sum.overflow ? Int.max : sum.partialValue
        }
    }
    public var totalClicks: Int? {
        guard !repeatForever, conditions.isEmpty else { return nil }
        let product = clicksPerRound.multipliedReportingOverflow(by: max(0, rounds))
        return product.overflow ? Int.max : product.partialValue
    }

    public func validate() throws {
        let hasGroups = points.contains { $0.groupID != nil } || !(groupSettings ?? []).isEmpty
        let hasBranches = executionOrder != nil || groupSettings?.contains(where: { $0.hasOtherwise == true || $0.inOtherwise == true }) == true
            || points.contains(where: { $0.inOtherwise == true })
        guard (1...11).contains(version), version >= 11 || !hasBranches, version >= 10 || conditions.isEmpty, version >= 8 || !hasGroupIntervals, version >= 7 || !hasNestedGroups,
              version >= 2 || !includesDrag, version >= 3 || !hasGroups,
              version >= 4 || !includesImageClick, version >= 5 || roundInterval == nil,
              version >= 6 || (roundInterval?.everyRounds ?? 1) == 1 else {
            throw PlanError.message("这个方案的文件版本暂不支持。")
        }
        guard points.count <= Self.maximumSteps else { throw PlanError.message("一个方案最多包含 \(Self.maximumSteps) 个步骤。") }
        guard imageSampleBytes <= ImageClick.planByteLimit else {
            throw PlanError.message("此方案的样图总量已达上限，请减少样图数量或缩小框选范围。")
        }
        guard Set(points.map(\.id)).count == points.count else { throw PlanError.message("方案中有重复的步骤标识。") }
        guard windowCoordinates || !conditions.contains(where: \.requiresWindow) else {
            throw PlanError.message("窗口尺寸和图片条件需要绑定窗口。")
        }
        try validateGroups()
        try roundInterval?.validate()
        if let reconnectDelaySeconds, !Self.reconnectDelayRange.contains(reconnectDelaySeconds) {
            throw PlanError.message("重连后等待时间应为 0～3600 秒。")
        }
        if let reconnectSeconds {
            guard windowCoordinates, Self.reconnectRange.contains(reconnectSeconds) else {
                throw PlanError.message("自动重连需要绑定窗口，等待时间应为 1～3600 秒。")
            }
        }
        guard (1...999_999).contains(rounds), startDelay.isFinite, (0...86_400).contains(startDelay) else {
            throw PlanError.message("轮数应为 1～999999，倒计时应为 0～86400 秒。")
        }
        for (index, point) in points.enumerated() {
            guard Self.validPosition(point.position) else {
                throw PlanError.message("第 \(index + 1) 步的坐标无效。")
            }
            guard (1...999_999).contains(point.count), point.interval.isFinite, (0.05...3600).contains(point.interval) else {
                throw PlanError.message("第 \(index + 1) 步的次数应为 1～999999，等待时间应为 0.05～3600 秒。")
            }
            if let imageClick = point.imageClick {
                guard windowCoordinates, point.drag == nil else {
                    throw PlanError.message("找图并点击需要绑定窗口，且不能与拖动共用一个步骤。")
                }
                try imageClick.validate()
            }
            if let drag = point.drag {
                guard Self.validPosition(drag.end), drag.end != point.position else {
                    throw PlanError.message("第 \(index + 1) 步的拖动终点无效，起点和终点须分开。")
                }
                guard DragMotion.durationRange.contains(drag.duration) else {
                    throw PlanError.message("第 \(index + 1) 步的单次拖动耗时应为 0.1～10 秒。")
                }
            }
        }
        guard windowCoordinates || mode == .foreground else {
            throw PlanError.message("屏幕模式需要选择前台点击。后台点击需要指定窗口。")
        }
    }

    private static func validPosition(_ point: CGPoint) -> Bool {
        abs(point.x) <= 1_000_000 && abs(point.y) <= 1_000_000
    }

    public func validateForRun() throws {
        try validate()
        guard !runnableBlocks.isEmpty else { throw PlanError.message("请先添加并启用至少一个步骤。") }
    }

    public func delayAfterRound(_ round: Int) throws -> Double {
        guard round >= 1, repeatForever || round < rounds, let roundInterval else { return 0 }
        return try roundInterval.delay(after: round)
    }

    public func launchTiming(now: Date = .now) throws -> LaunchTiming {
        switch startMode {
        case .immediate:
            return .after(0)
        case .countdown:
            return .after(startDelay)
        case .scheduled:
            guard let scheduledStart, scheduledStart.timeIntervalSinceReferenceDate.isFinite, scheduledStart > now else {
                throw PlanError.message("请选择一个还没到的启动时间。")
            }
            return .at(scheduledStart)
        }
    }
}

public enum LaunchTiming: Equatable {
    case after(TimeInterval)
    case at(Date)
}

public enum PlanError: LocalizedError {
    case message(String)
    public var errorDescription: String? { if case let .message(text) = self { return text }; return nil }
}

public struct WindowSizeChanged: LocalizedError {
    let initial: CGSize
    let current: CGSize

    public var errorDescription: String? {
        "macOS 报告的窗口大小与原尺寸不一致（\(Int(initial.width))×\(Int(initial.height)) → \(Int(current.width))×\(Int(current.height))）。请刷新窗口列表并检查点击点。"
    }
}

public enum Coordinates {
    public static func quartzPoint(fromAppKit point: CGPoint, mainDisplayHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: mainDisplayHeight - point.y)
    }
    public static func contains(_ point: CGPoint, size: CGSize) -> Bool {
        point.x.isFinite && point.y.isFinite && point.x >= 0 && point.y >= 0 && point.x < size.width && point.y < size.height
    }
    public static func windowPoint(_ local: CGPoint, frame: CGRect, initialSize: CGSize) throws -> CGPoint {
        guard abs(frame.width - initialSize.width) < 1, abs(frame.height - initialSize.height) < 1 else {
            throw WindowSizeChanged(initial: initialSize, current: frame.size)
        }
        guard contains(local, size: frame.size) else { throw PlanError.message("点击点已超出目标窗口，已停止。") }
        return CGPoint(x: frame.minX + local.x, y: frame.minY + local.y)
    }
    public static func isOnDisplay(_ point: CGPoint, displays: [CGRect]) -> Bool {
        displays.contains { $0.contains(point) }
    }

    public static func dragIsOnDisplays(from start: CGPoint, to end: CGPoint, displays: [CGRect]) -> Bool {
        guard isOnDisplay(start, displays: displays), isOnDisplay(end, displays: displays) else { return false }

        // Each rectangle covers an interval of the straight path. Adjacent displays
        // may share an edge, but a gap between their intervals interrupts the path.
        let intervals: [(lower: CGFloat, upper: CGFloat)] = displays.compactMap { rect in
            var lower: CGFloat = 0
            var upper: CGFloat = 1
            for (origin, destination, minimum, maximum) in [
                (start.x, end.x, rect.minX, rect.maxX), (start.y, end.y, rect.minY, rect.maxY)
            ] {
                let delta = destination - origin
                if delta == 0 {
                    guard origin >= minimum && origin < maximum else { return nil }
                    continue
                }
                let entry = (minimum - origin) / delta
                let exit = (maximum - origin) / delta
                lower = max(lower, min(entry, exit))
                upper = min(upper, max(entry, exit))
            }
            return lower <= upper ? (lower, upper) : nil
        }.sorted { $0.lower < $1.lower }
        var covered: CGFloat = 0
        for interval in intervals {
            guard interval.lower <= covered else { return false }
            covered = max(covered, interval.upper)
            if covered >= 1 { return true }
        }
        return false
    }
}
