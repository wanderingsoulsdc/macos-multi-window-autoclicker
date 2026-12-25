import Foundation

public enum ExecutionCondition: Codable, Equatable {
    case windowSize(width: Int, height: Int, timeout: Int)
    case imageFound(ImageClick)
    case taskRound(Int)
    case everyTaskRounds(Int)

    public static let sizeRange = 1...8000
    public static let waitRange = 0...60

    public var title: String {
        switch self {
        case let .windowSize(width, height, _): return "窗口为 \(width) × \(height) 点"
        case .imageFound: return "找到指定图片"
        case .taskRound(let round): return "任务第 \(round) 轮"
        case .everyTaskRounds(let rounds): return "任务每 \(rounds) 轮"
        }
    }

    public var requiresWindow: Bool {
        switch self {
        case .windowSize, .imageFound: return true
        case .taskRound, .everyTaskRounds: return false
        }
    }

    public var imageSample: ImageClick? {
        if case .imageFound(let sample) = self { return sample }
        return nil
    }

    public func matchesWindowSize(_ size: CGSize) -> Bool {
        guard case let .windowSize(width, height, _) = self else { return false }
        return abs(size.width - CGFloat(width)) < 1 && abs(size.height - CGFloat(height)) < 1
    }

    public func matchesTaskRound(_ round: Int) -> Bool {
        guard round > 0 else { return false }
        switch self {
        case .taskRound(let expected): return round == expected
        case .everyTaskRounds(let spacing): return spacing > 0 && round.isMultiple(of: spacing)
        default: return false
        }
    }

    func validate() throws {
        switch self {
        case let .windowSize(width, height, timeout):
            guard Self.sizeRange.contains(width), Self.sizeRange.contains(height), Self.waitRange.contains(timeout) else {
                throw PlanError.message("窗口宽高应为 1～8000 点，等待时间应为 0～60 秒。")
            }
        case .imageFound(let sample):
            _ = try ImageMatcher(sample)
        case .taskRound(let round), .everyTaskRounds(let round):
            guard RoundInterval.roundRange.contains(round) else {
                throw PlanError.message("条件轮次应为 1～999999。")
            }
        }
    }
}
