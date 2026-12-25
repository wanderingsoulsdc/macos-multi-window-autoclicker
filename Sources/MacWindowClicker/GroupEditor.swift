import SwiftUI
import ClickerCore

enum GroupEditorRequest: Identifiable {
    case create(ExecutionBlock, ends: [ExecutionBlock], conditional: Bool = false)
    case insertCondition(UUID, after: UUID?)
    case edit(LoopGroup)

    var id: UUID {
        switch self {
        case .create(let start, _, _): return start.id
        case .insertCondition(let id, _): return id
        case .edit(let group): return group.id
        }
    }
    var isConditional: Bool {
        switch self {
        case .create(_, _, let conditional): return conditional
        case .insertCondition: return true
        case .edit(let group): return group.condition != nil
        }
    }

}

struct GroupEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var model: WorkspaceModel
    let request: GroupEditorRequest
    @State private var name: String
    @State private var rounds: String
    @State private var roundInterval: RoundInterval?
    @State private var end: UUID?
    @State private var kind: ConditionKind
    @State private var width: String
    @State private var height: String
    @State private var conditionWait = 0
    @State private var conditionRound = 1
    @State private var hasOtherwise = false
    @State private var sample: ImageClick?
    @State private var imageTarget: WindowTarget?

    @State private var error: String?

    private enum ConditionKind: String, CaseIterable {
        case windowSize = "窗口尺寸"
        case image = "找到图片"
        case specificRound = "指定轮次"
        case repeatingRound = "每隔几轮"

        var icon: String {
            switch self {
            case .windowSize: return "macwindow"
            case .image: return "viewfinder"
            case .specificRound: return "number"
            case .repeatingRound: return "repeat"
            }
        }

        var hint: String {
            switch self {
            case .windowSize: return "宽、高符合设定"
            case .image: return "窗口中出现样图"
            case .specificRound: return "只在第 N 轮执行"
            case .repeatingRound: return "第 N、2N、3N 轮执行"
            }
        }
    }

    private var palette: WorkbenchPalette { WorkbenchPalette(scheme: scheme) }

    private var availableKinds: [ConditionKind] {
        model.plan.windowCoordinates ? ConditionKind.allCases : [.specificRound, .repeatingRound]
    }

    init(model: WorkspaceModel, request: GroupEditorRequest) {
        self.model = model
        self.request = request
        _kind = State(initialValue: model.plan.windowCoordinates ? .windowSize : .specificRound)
        _width = State(initialValue: model.target.map { String(Int($0.frame.width.rounded())) } ?? "")
        _height = State(initialValue: model.target.map { String(Int($0.frame.height.rounded())) } ?? "")
        switch request {
        case .create(_, let ends, let conditional):
            let base = conditional ? "判断条件" : "循环组"
            _name = State(initialValue: "\(base) \((model.plan.groupSettings?.count ?? 0) + 1)")
            _rounds = State(initialValue: "2")
            _end = State(initialValue: ends.first?.id)
        case .insertCondition:
            _name = State(initialValue: "判断条件 \((model.plan.conditions.count) + 1)")
            _rounds = State(initialValue: "1")
        case .edit(let group):
            _hasOtherwise = State(initialValue: group.hasOtherwise == true)
            _name = State(initialValue: group.name)
            _rounds = State(initialValue: String(group.rounds))
            _roundInterval = State(initialValue: group.roundInterval)
            if let condition = group.condition {
                switch condition {
                case let .windowSize(width, height, timeout):
                    _kind = State(initialValue: .windowSize)
                    _width = State(initialValue: String(width))
                    _height = State(initialValue: String(height))
                    _conditionWait = State(initialValue: timeout)
                case .imageFound(let image):
                    _kind = State(initialValue: .image)
                    _sample = State(initialValue: image)
                case .taskRound(let round), .everyTaskRounds(let round):
                    if case .taskRound = condition { _kind = State(initialValue: .specificRound) }
                    else { _kind = State(initialValue: .repeatingRound) }
                    _conditionRound = State(initialValue: round)
                }
            }
        }
    }

    var body: some View {
        Group {
            if request.isConditional {
                conditionEditor
            } else {
                loopEditor
            }
        }
        .sheet(item: $imageTarget) { target in
            ImageClickEditor(target: target, initialPreview: nil, existing: sample, forCondition: true) {
                sample = $0
                error = nil
            }
        }
    }

    private var loopEditor: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(title).font(.headline)
            Form {
                rangeFields
                TextField("组名称", text: $name)
                TextField("每轮循环次数", text: $rounds)
            }.textFieldStyle(.roundedBorder)
            Divider()
            RoundIntervalSettings(interval: $roundInterval, totalRounds: cycleCount)
                .textFieldStyle(.roundedBorder)
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            Text("每轮按组内顺序执行，循环结束后继续下一步。")
                .font(.caption).foregroundStyle(.secondary)
            footer
        }.padding(22).frame(width: 365)
    }

    private var conditionEditor: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(title).font(.title3.weight(.semibold))
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) {
                ForEach(availableKinds, id: \.self) { option in
                    conditionChoice(option)
                }
            }
            VStack(alignment: .leading, spacing: 11) {
                conditionFields
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.lifted, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(palette.line).allowsHitTesting(false))

            VStack(alignment: .leading, spacing: 8) {
                Form {
                    TextField("区块名称", text: $name)
                    rangeFields
                }
                Divider()
                Toggle("启用否则分支", isOn: $hasOtherwise)
            }
            if let error { Text(error).font(.caption).foregroundStyle(palette.danger) }
            footer
        }
        .padding(22)
        .frame(width: 500)
        .background(palette.paper)
        .textFieldStyle(.roundedBorder)
        .tint(palette.accent)
    }

    @ViewBuilder private var rangeFields: some View {
        if case .create(let start, let ends, _) = request {
            LabeledContent("起始项", value: title(for: start))
            Picker("结束项", selection: $end) {
                ForEach(ends) { block in
                    Text(title(for: block)).tag(Optional(block.id))
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            Spacer()
            Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            Button(saveTitle, action: save).keyboardShortcut(.defaultAction).disabled(!model.canEdit)
        }
    }

    private func conditionChoice(_ option: ConditionKind) -> some View {
        let selected = kind == option
        return Button {
            kind = option
            error = nil
        } label: {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: option.icon)
                    .foregroundStyle(selected ? palette.accent : palette.muted)
                    .frame(width: 17)
                VStack(alignment: .leading, spacing: 4) {
                    Text(option.rawValue).font(.callout.weight(.semibold))
                    Text(option.hint).font(.caption).foregroundStyle(palette.muted)
                }
                Spacer(minLength: 2)
                if selected {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(palette.accent)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .background(selected ? palette.selected : palette.lifted, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(selected ? palette.accent : palette.line).allowsHitTesting(false))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(option.rawValue)
        .accessibilityHint(option.hint)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var title: String {
        let name = request.isConditional ? "判断条件" : "循环组"
        return saveTitle + name
    }

    private var saveTitle: String {
        switch request {
        case .create, .insertCondition: return "创建"
        case .edit: return "保存"
        }
    }

    private var cycleCount: Int? { Int(rounds.trimmingCharacters(in: .whitespacesAndNewlines)) }

    private func title(for block: ExecutionBlock) -> String {
        if let group = block.group { return group.condition == nil ? "\(group.title) ×\(group.rounds)" : group.title }
        let index = block.indices.lowerBound
        guard model.plan.points.indices.contains(index) else { return "步骤" }
        return "第 \(index + 1) 步 · \(model.plan.points[index].displayName(at: index))"
    }

    @ViewBuilder private var conditionFields: some View {
        switch kind {
        case .windowSize:
            HStack(alignment: .lastTextBaseline, spacing: 8) {
                TextField("宽度", text: $width, prompt: Text("宽度"))
                    .labelsHidden().frame(width: 78)
                Text("×").foregroundStyle(palette.muted)
                TextField("高度", text: $height, prompt: Text("高度"))
                    .labelsHidden().frame(width: 78)
                Text("点").foregroundStyle(palette.muted)
                Spacer()
                if model.target != nil {
                    Button("读取当前尺寸", systemImage: "arrow.clockwise") { readWindowSize() }
                        .controlSize(.small)
                }
            }
            if model.target == nil {
                Text("尚未绑定目标窗口。可手动填写宽高，或绑定后读取。")
                    .font(.caption).foregroundStyle(palette.muted)
            }
            HStack(spacing: 8) {
                Text("最多等待")
                TextField("最多等待秒数", value: $conditionWait, format: .number.grouping(.never))
                    .labelsHidden().frame(width: 52)
                Text("秒")
                Spacer()
                Text("0 秒表示立即判断").font(.caption).foregroundStyle(palette.muted)
            }
        case .image:
            HStack {
                Text(sample == nil ? "未设置样图" : "已设置样图")
                Spacer()
                Button(sample == nil ? "选择样图…" : "编辑样图…", systemImage: "viewfinder") { imageTarget = model.target }
                    .disabled(model.target == nil)
            }
            if model.target == nil {
                Text("绑定目标窗口后，可截取画面选择样图。")
                    .font(.caption).foregroundStyle(palette.muted)
            }
        case .specificRound, .repeatingRound:
            HStack(spacing: 8) {
                Text(kind == .specificRound ? "在第" : "每隔")
                TextField("任务轮次", value: $conditionRound, format: .number.grouping(.never))
                    .labelsHidden().frame(width: 80)
                Text("轮执行")
            }
        }
    }

    private func readWindowSize() {
        guard let target = model.target else { return }
        do {
            let current = try WindowCatalog.resolve(target)
            width = String(Int(current.frame.width.rounded()))
            height = String(Int(current.frame.height.rounded()))
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func makeCondition() throws -> ExecutionCondition {
        switch kind {
        case .windowSize:
            guard let w = Int(width.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let h = Int(height.trimmingCharacters(in: .whitespacesAndNewlines)),
                  ExecutionCondition.sizeRange.contains(w), ExecutionCondition.sizeRange.contains(h) else {
                throw PlanError.message("请填写有效的宽度和高度，每项为 1～8000 点。")
            }
            return .windowSize(width: w, height: h, timeout: conditionWait)
        case .image:
            guard let sample else { throw PlanError.message("请先选择判断条件的样图。") }
            return .imageFound(sample)
        case .specificRound: return .taskRound(conditionRound)
        case .repeatingRound: return .everyTaskRounds(conditionRound)
        }
    }

    private func save() {
        do {
            let condition = request.isConditional ? try makeCondition() : nil
            guard let count = condition == nil ? cycleCount : 1 else {
                throw PlanError.message("请输入整数循环次数。")
            }
            let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
            switch request {
            case .create(let start, _, _):
                guard let end else { throw PlanError.message("请选择结束项。") }
                try model.createGroup(start: start.id, end: end, name: title, rounds: count,
                                      roundInterval: condition == nil ? roundInterval : nil, condition: condition,
                                      hasOtherwise: hasOtherwise)
            case .insertCondition(_, let sibling):
                guard let condition else { return }
                try model.addCondition(after: sibling, name: title, condition: condition, hasOtherwise: hasOtherwise)
            case .edit(let group):
                if let condition {
                    try model.editCondition(group.id, name: title, condition: condition, hasOtherwise: hasOtherwise)
                } else {
                    try model.editGroup(group.id, name: title, rounds: count, roundInterval: roundInterval)
                }
            }
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
