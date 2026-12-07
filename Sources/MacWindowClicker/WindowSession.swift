import Combine
import ClickerCore
import Foundation

@MainActor
final class WindowSession: ObservableObject, Identifiable {
    static let historyDirectory = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?
        .appendingPathComponent("Logs/MacWindowClicker", isDirectory: true)

    let id: UUID
    @Published var plan: ClickPlan
    @Published var target: WindowTarget?
    @Published var selectedPoint: UUID?
    @Published var preview: WindowPreview?
    @Published var capturing = false
    let engine: RunEngine
    init(saved: SavedSession) {
        id = saved.id; plan = saved.plan; selectedPoint = saved.plan.points.first?.id
        let logURL = Self.historyDirectory?.appendingPathComponent(saved.id.uuidString + ".jsonl")
        engine = RunEngine(history: logURL.map(RunHistory.init(url:)))
        engine.onEnd = { [weak self] end in
            guard let self else { return }
            RunNotifications.shared.post(end, targetName: self.label, sessionID: self.id)
        }
    }
    var label: String {
        guard plan.windowCoordinates else { return "整个屏幕" }
        if let target { return target.label }
        return plan.targetHint?.title.isEmpty == false ? plan.targetHint!.title : "待绑定窗口"
    }
    var subtitle: String {
        if let date = engine.scheduledDate, engine.state == .scheduled {
            return "预约 · \(date.formatted(date: .omitted, time: .standard))"
        }
        if engine.state.busy { return "\(engine.state.title) · \(engine.sent)\(engine.total.map { "/\($0)" } ?? "")" }
        if plan.windowCoordinates && target == nil { return "请选择窗口重新绑定" }
        return engine.state == .idle ? "\(plan.points.count) 步" : "\(engine.state.title) · \(engine.sent) 次"
    }
}
