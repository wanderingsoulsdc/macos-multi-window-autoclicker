import SwiftUI
import ClickerCore

struct StepListDrag {
    let stepID: UUID
    let location: CGPoint
}

private enum StepListRowID: Hashable {
    case item(UUID)
    case branch(UUID, otherwise: Bool)

    var blockID: UUID {
        switch self {
        case .item(let id), .branch(let id, _): return id
        }
    }
}

struct StepList: View {
    @ObservedObject var model: WorkspaceModel
    @ObservedObject var engine: RunEngine
    @State private var drag: StepListDrag?
    @State private var frames: [StepListRowID: CGRect] = [:]
    @State private var collapsed: Set<UUID> = []
    @Binding var groupEditor: GroupEditorRequest?
    @Environment(\.colorScheme) private var scheme
    static let coordinateSpace = "execution-list"

    private struct Row: Identifiable {
        let block: ExecutionBlock
        let depth: Int
        let siblings: [ExecutionBlock]
        var branch: Bool? = nil
        var id: StepListRowID {
            branch.map { .branch(block.id, otherwise: $0) } ?? .item(block.id)
        }
    }

    var body: some View {
        GeometryReader { viewport in
            let rows = visibleRows(model.plan.executionBlocks)
            let drop = drag.flatMap { destination(from: $0.stepID, at: $0.location, in: viewport.size, rows: rows) }
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(rows) { row in
                            tracked(row.id, drop: drop) {
                                if let otherwise = row.branch {
                                    branchHeader(row.block.id, otherwise: otherwise)
                                } else {
                                    let ends = model.plan.groupEndChoices(startingAt: row.block.id, maximumDepth: model.maximumLoopDepth,
                                                                          in: row.siblings)
                                    let conditionEnds = model.plan.groupEndChoices(
                                        startingAt: row.block.id, maximumDepth: model.maximumLoopDepth, in: row.siblings, allowSingle: true)
                                    if let group = row.block.group {
                                        groupHeader(group, row: row, ends: ends, conditionEnds: conditionEnds, size: viewport.size)
                                    } else {
                                        stepRow(row, ends: ends, conditionEnds: conditionEnds, size: viewport.size)
                                    }
                                }
                            }
                            .padding(.leading, CGFloat(row.depth) * 12)
                            .id(row.id)
                        }
                    }.padding(5)
                }
                .coordinateSpace(name: Self.coordinateSpace)
                .onPreferenceChange(StepFrames.self) { frames = $0 }
                .task(id: scrollDirection(in: viewport.size)) {
                    await scrollWhileDragging(in: viewport.size, with: scroll)
                }
            }
        }
        .sheet(item: $groupEditor) { GroupEditor(model: model, request: $0) }
    }

    private func visibleRows(_ blocks: [ExecutionBlock], depth: Int = 0) -> [Row] {
        blocks.flatMap { block in
            let row = Row(block: block, depth: depth, siblings: blocks)
            guard !collapsed.contains(block.id) else { return [row] }
            if let group = block.group, group.condition != nil {
                var result = [row, Row(block: block, depth: depth + 1, siblings: [], branch: false)]
                result += visibleRows(block.children, depth: depth + 2)
                if group.hasOtherwise == true {
                    result.append(Row(block: block, depth: depth + 1, siblings: [], branch: true))
                    result += visibleRows(block.otherwiseChildren, depth: depth + 2)
                }
                return result
            }
            return [row] + visibleRows(block.children, depth: depth + 1)
        }
    }

    private func stepRow(_ row: Row, ends: [ExecutionBlock], conditionEnds: [ExecutionBlock], size: CGSize) -> some View {
        let index = row.block.indices.lowerBound
        let point = model.plan.points[index]
        let create: (() -> Void)? = ends.isEmpty ? nil : { groupEditor = .create(row.block, ends: ends) }
        let addCondition: (() -> Void)? = conditionEnds.isEmpty ? nil : {
            groupEditor = .create(row.block, ends: conditionEnds, conditional: true)
        }
        return PointRow(model: model, engine: engine, point: point, index: index, drag: $drag,
                        canReorder: model.canEdit && (model.plan.points.count > 1 || model.plan.groupSettings?.isEmpty == false), createGroup: create, createCondition: addCondition) { location in
            finishDrag(from: point.id, at: location, in: size)
        }
    }

    private func branchHeader(_ id: UUID, otherwise: Bool) -> some View {
        HStack {
            Text(otherwise ? "否则" : "成立").font(.caption.weight(.semibold))
            Spacer()
            Button("添加点击点", systemImage: "plus") { model.addPoint(in: id, otherwise: otherwise) }
                .controlSize(.small)
                .disabled(!model.canEdit || model.plan.points.count >= ClickPlan.maximumSteps)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 5))
        .help("可把步骤或循环组拖到这个分支。")
    }

    private func groupHeader(_ group: LoopGroup, row: Row, ends: [ExecutionBlock],
                             conditionEnds: [ExecutionBlock], size: CGSize) -> some View {
        let expanded = !collapsed.contains(group.id)
        let active = model.plan.points[row.block.indices].contains { $0.id == engine.currentPoint }
        return HStack(spacing: 6) {
            StepSortHandle(model: model, id: group.id, label: "拖拽排序\(group.title)",
                           enabled: model.canEdit, drag: $drag,
                           endDrag: { finishDrag(from: group.id, at: $0, in: size) }) {
                EmptyView()
            }
            if let condition = group.condition {
                Button {
                    if expanded { collapsed.insert(group.id) } else { collapsed.remove(group.id) }
                } label: {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .semibold))
                        .frame(width: 18, height: 21).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(expanded ? "折叠条件分支" : "展开条件分支")
                Button {
                    groupEditor = .edit(group)
                } label: {
                    HStack {
                        Text(group.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        Spacer(minLength: 0)
                        Label(condition.title, systemImage: "arrow.triangle.branch").lineLimit(1)
                            .font(.caption).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .help("点击设置判断条件")
                    .accessibilityLabel("设置判断条件，\(group.title)，\(condition.title)")
                    .disabled(!model.canEdit)
            } else {
                Button {
                    if expanded { collapsed.insert(group.id) } else { collapsed.remove(group.id) }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .semibold))
                        Text(group.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        Spacer(minLength: 0)
                        Text("×\(group.rounds)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel("\(expanded ? "折叠" : "展开")\(group.title)，循环 \(group.rounds) 次")
            }
            Menu {
                Button(group.condition == nil ? "编辑循环组…" : "编辑判断条件…") { groupEditor = .edit(group) }
                if !ends.isEmpty {
                    Button("创建外层循环组…") { groupEditor = .create(row.block, ends: ends) }
                }
                if !conditionEnds.isEmpty {
                    Button("添加外层判断条件…") { groupEditor = .create(row.block, ends: conditionEnds, conditional: true) }
                }
                Button(group.condition == nil ? "解散循环组" : "移除判断条件") { model.ungroup(group.id) }
            } label: { Image(systemName: "ellipsis").frame(width: 20, height: 20) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("\(group.title)操作").disabled(!model.canEdit)
        }
        .padding(.horizontal, 8).padding(.vertical, 8)
        .background(active ? WorkbenchPalette(scheme: scheme).selected : .primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
    }

    private func tracked<V: View>(_ id: StepListRowID, drop: (id: StepListRowID, placement: ClickPlan.MovePlacement)?, @ViewBuilder content: () -> V) -> some View {
        content().modifier(StepFrame(id: id, marked: drop?.id == id && drag?.stepID != id.blockID, placement: drop?.placement))
    }

    private func finishDrag(from id: UUID, at location: CGPoint, in size: CGSize) {
        drag = nil
        let rows = visibleRows(model.plan.executionBlocks)
        guard let target = destination(from: id, at: location, in: size, rows: rows) else { return }
        model.movePoint(id, relativeTo: target.id.blockID, placement: target.placement)
    }

    private func destination(from id: UUID, at location: CGPoint, in size: CGSize,
                             rows: [Row]) -> (id: StepListRowID, placement: ClickPlan.MovePlacement)? {
        let viewport = CGRect(origin: .zero, size: size)
        guard model.canEdit, viewport.contains(location) else { return nil }
        let candidates = rows.compactMap { row -> (Row, CGRect)? in
            guard let frame = frames[row.id], frame.intersects(viewport) else { return nil }
            return (row, frame)
        }
        if let (row, frame) = candidates.first(where: { $0.1.minY <= location.y && location.y < $0.1.maxY }) {
            guard row.block.id != id else { return nil }
            if let otherwise = row.branch { return (row.id, otherwise ? .otherwise : .inside) }
            if row.block.group != nil {
                if location.y < frame.minY + 6 { return (row.id, .before) }
                if location.y >= frame.maxY - 6 { return (row.id, .after) }
                return (row.id, .inside)
            }
            return (row.id, location.y < frame.midY ? .before : .after)
        }
        let boundaries = candidates.flatMap { row, frame -> [(StepListRowID, ClickPlan.MovePlacement, CGFloat)] in
            if let otherwise = row.branch { return [(row.id, otherwise ? .otherwise : .inside, frame.midY)] }
            return [(row.id, .before, frame.minY), (row.id, .after, frame.maxY)]
        }
        return boundaries.min { abs($0.2 - location.y) < abs($1.2 - location.y) }.map { ($0.0, $0.1) }
    }

    private func scrollDirection(in size: CGSize) -> Int {
        guard model.canEdit, let location = drag?.location,
              CGRect(origin: .zero, size: size).contains(location) else { return 0 }
        if location.y < 22 { return -1 }
        if location.y > size.height - 22 { return 1 }
        return 0
    }

    private func scrollWhileDragging(in size: CGSize, with scroll: ScrollViewProxy) async {
        let direction = scrollDirection(in: size)
        guard direction != 0 else { return }
        let viewport = CGRect(origin: .zero, size: size)
        while !Task.isCancelled && scrollDirection(in: size) == direction {
            let ids = visibleRows(model.plan.executionBlocks).map(\.id)
            let visible = ids.indices.filter { frames[ids[$0]]?.intersects(viewport) == true }
            guard let edge = direction < 0 ? visible.first : visible.last,
                  ids.indices.contains(edge + direction) else { return }
            scroll.scrollTo(ids[edge + direction], anchor: direction < 0 ? .top : .bottom)
            do { try await Task.sleep(for: .milliseconds(125)) }
            catch { return }
        }
    }
}

struct StepSortHandle<Content: View>: View {
    @ObservedObject var model: WorkspaceModel
    let id: UUID
    let label: String
    let enabled: Bool
    @Binding var drag: StepListDrag?
    let endDrag: (CGPoint) -> Void
    @ViewBuilder var content: () -> Content
    @GestureState private var dragging = false

    var body: some View {
        let handle = HStack(spacing: 3) {
            Image(systemName: "line.3.horizontal").font(.system(size: 9, weight: .medium))
                .foregroundStyle(.secondary).frame(minWidth: 14, minHeight: 23)
            content()
        }.fixedSize().contentShape(Rectangle())
        if enabled {
            handle.gesture(DragGesture(minimumDistance: 5, coordinateSpace: .named(StepList.coordinateSpace))
                .updating($dragging) { _, active, _ in active = true }
                .onChanged { drag = StepListDrag(stepID: id, location: $0.location) }
                .onEnded { endDrag($0.location) })
                .onChange(of: dragging) { _, active in
                    if !active, drag?.stepID == id { drag = nil }
                }
                .help("拖动手柄调整顺序。将步骤或循环组拖到另一个组的标题中间，可加入组尾。")
                .accessibilityElement(children: .ignore).accessibilityLabel(label)
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: model.movePoint(id, by: 1)
                    case .decrement: model.movePoint(id, by: -1)
                    @unknown default: break
                    }
                }
        } else { handle }
    }
}

private struct StepFrame: ViewModifier {
    let id: StepListRowID
    let marked: Bool
    let placement: ClickPlan.MovePlacement?
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let accent = WorkbenchPalette(scheme: scheme).accent
        content.background {
            GeometryReader { row in
                Color.clear.preference(key: StepFrames.self, value: [id: row.frame(in: .named(StepList.coordinateSpace))])
            }
        }.overlay(alignment: placement == .after ? .bottom : .top) {
            if marked {
                if placement == .inside || placement == .otherwise {
                    RoundedRectangle(cornerRadius: 7).fill(accent.opacity(0.12))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(accent, lineWidth: 2))
                        .allowsHitTesting(false).accessibilityHidden(true)
                } else {
                    Capsule().fill(accent).frame(height: 2).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
        }
    }
}

private struct StepFrames: PreferenceKey {
    static let defaultValue: [StepListRowID: CGRect] = [:]
    static func reduce(value: inout [StepListRowID: CGRect], nextValue: () -> [StepListRowID: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}
