import Foundation

public struct LoopGroup: Codable, Identifiable, Equatable {
    public static let roundRange = 1...999_999
    public static let nestingDepthRange = 1...8
    public static let defaultNestingDepth = 3
    public let id: UUID
    public var name: String
    public var rounds: Int
    public var parentID: UUID?
    public var roundInterval: RoundInterval?
    public var condition: ExecutionCondition?
    public var hasOtherwise: Bool?
    public var inOtherwise: Bool?

    public init(id: UUID = UUID(), name: String = "循环组", rounds: Int = 2, parentID: UUID? = nil,
                roundInterval: RoundInterval? = nil, condition: ExecutionCondition? = nil) {
        self.id = id
        self.name = name
        self.rounds = rounds
        self.parentID = parentID
        self.roundInterval = roundInterval
        self.condition = condition
    }

    public var title: String { name.isEmpty ? (condition == nil ? "循环组" : "判断条件") : name }

    public func delayAfterRound(_ round: Int) throws -> Double {
        guard round >= 1, round < rounds, let roundInterval else { return 0 }
        return try roundInterval.delay(after: round)
    }

    fileprivate func validateSettings() throws {
        guard Self.roundRange.contains(rounds) else { throw PlanError.message("循环次数应为 1～999999。") }
        try roundInterval?.validate()
        if let condition {
            guard rounds == 1, roundInterval == nil else { throw PlanError.message("判断条件区块只执行一次。") }
            try condition.validate()
        }
    }
}

public struct ExecutionBlock: Identifiable {
    public let id: UUID
    public let group: LoopGroup?
    public let indices: Range<Int>
    public let children: [ExecutionBlock]
    public internal(set) var otherwiseChildren: [ExecutionBlock] = []

    fileprivate var orderedIDs: [UUID] { [id] + children.flatMap(\.orderedIDs) + otherwiseChildren.flatMap(\.orderedIDs) }

    public var containsImageCondition: Bool {
        group?.condition?.imageSample != nil || (children + otherwiseChildren).contains(where: \.containsImageCondition)
    }

    var nestingDepth: Int {
        group == nil ? 0 : 1 + ((children + otherwiseChildren).map(\.nestingDepth).max() ?? 0)
    }

    public func enabledBlocks(in points: [ClickPoint]) -> ExecutionBlock? {
        if group == nil { return points[indices.lowerBound].enabled ? self : nil }
        let enabledChildren = children.compactMap { $0.enabledBlocks(in: points) }
        let enabledOtherwise = group?.hasOtherwise == true ? otherwiseChildren.compactMap { $0.enabledBlocks(in: points) } : []
        guard !enabledChildren.isEmpty || !enabledOtherwise.isEmpty else { return nil }
        return ExecutionBlock(id: id, group: group, indices: indices, children: enabledChildren, otherwiseChildren: enabledOtherwise)
    }

    func countOperations(in points: [ClickPoint]) -> Int {
        guard let group else {
            let point = points[indices.lowerBound]
            return point.enabled ? max(0, point.count) : 0
        }
        let once = children.reduce(0) { count, child in
            let sum = count.addingReportingOverflow(child.countOperations(in: points))
            return sum.overflow ? Int.max : sum.partialValue
        }
        let repeated = once.multipliedReportingOverflow(by: max(0, group.rounds))
        return repeated.overflow ? Int.max : repeated.partialValue
    }
}

extension ClickPlan {
    private var groupsByID: [UUID: LoopGroup] {
        (groupSettings ?? []).reduce(into: [:]) { $0[$1.id] = $1 }
    }

    private func groupPath(from id: UUID?, in groups: [UUID: LoopGroup]) -> [LoopGroup]? {
        var path: [LoopGroup] = []
        var next = id
        while let current = next {
            guard path.count < LoopGroup.nestingDepthRange.upperBound, let group = groups[current] else { return nil }
            path.append(group)
            next = group.parentID
        }
        return path.reversed()
    }

    public var executionBlocks: [ExecutionBlock] {
        if let executionOrder { return orderedBlocks(executionOrder) }
        let groups = groupsByID
        let paths = points.map { groupPath(from: $0.groupID, in: groups) ?? [] }
        func blocks(in range: Range<Int>, depth: Int) -> [ExecutionBlock] {
            var result: [ExecutionBlock] = []
            var start = range.lowerBound
            while start < range.upperBound {
                var end = start + 1
                if paths[start].indices.contains(depth) {
                    let group = paths[start][depth]
                    while end < range.upperBound, paths[end].indices.contains(depth), paths[end][depth].id == group.id {
                        end += 1
                    }
                    let indices = start..<end
                    result.append(ExecutionBlock(id: group.id, group: group, indices: indices,
                                                 children: blocks(in: indices, depth: depth + 1)))
                } else {
                    result.append(ExecutionBlock(id: points[start].id, group: nil, indices: start..<end, children: []))
                }
                start = end
            }
            return result
        }
        return blocks(in: points.indices, depth: 0)
    }

    public var runnableBlocks: [ExecutionBlock] {
        executionBlocks.compactMap { $0.enabledBlocks(in: points) }
    }

    public var runnablePoints: [ClickPoint] {
        let runnableIDs = Set(runnableBlocks.flatMap(\.orderedIDs))
        return points.filter { runnableIDs.contains($0.id) }
    }

    private func siblingBlocks(for id: UUID, among blocks: [ExecutionBlock]) -> [ExecutionBlock] {
        if blocks.contains(where: { $0.id == id }) { return blocks }
        for block in blocks {
            let siblings = siblingBlocks(for: id, among: block.children)
            if !siblings.isEmpty { return siblings }
            let otherwiseSiblings = siblingBlocks(for: id, among: block.otherwiseChildren)
            if !otherwiseSiblings.isEmpty { return otherwiseSiblings }
        }
        return []
    }

    public func siblingIDs(for id: UUID) -> [UUID] {
        siblingBlocks(for: id, among: executionBlocks).map(\.id)
    }

    public func executionBlock(for id: UUID) -> ExecutionBlock? {
        siblingBlocks(for: id, among: executionBlocks).first { $0.id == id }
    }

    public func groupEndChoices(startingAt id: UUID, maximumDepth: Int,
                                in siblings: [ExecutionBlock]? = nil, allowSingle: Bool = false) -> [ExecutionBlock] {
        let blocks = siblings ?? siblingBlocks(for: id, among: executionBlocks)
        guard let start = blocks.firstIndex(where: { $0.id == id }),
              let parentDepth = groupPath(from: parent(of: blocks[start]), in: groupsByID)?.count else { return [] }
        let availableDepth = max(0, min(maximumDepth, LoopGroup.nestingDepthRange.upperBound)) - parentDepth - 1
        guard availableDepth >= blocks[start].nestingDepth else { return [] }
        return Array(blocks.dropFirst(start + (allowSingle ? 0 : 1)).prefix { $0.nestingDepth <= availableDepth })
    }

    @discardableResult
    public mutating func createGroup(start: UUID, end: UUID, name: String,
                                     rounds: Int, maximumDepth: Int = 1, roundInterval: RoundInterval? = nil,
                                     condition: ExecutionCondition? = nil, hasOtherwise: Bool = false) throws -> UUID {
        let siblings = siblingBlocks(for: start, among: executionBlocks)
        guard let first = siblings.firstIndex(where: { $0.id == start }),
              let last = siblings.firstIndex(where: { $0.id == end }),
              groupEndChoices(startingAt: start, maximumDepth: maximumDepth, in: siblings, allowSingle: condition != nil).contains(where: { $0.id == end }) else {
            let message = condition == nil ? "请选择至少两个连续的同层项目，并检查最大嵌套层数。"
                                           : "请选择同层的起止项目，并检查最大嵌套层数。"
            throw PlanError.message(message)
        }
        guard windowCoordinates || condition?.requiresWindow != true else {
            throw PlanError.message("请先绑定窗口，以使用此条件。")
        }
        var group = LoopGroup(name: name, rounds: rounds, parentID: parent(of: siblings[first]), roundInterval: roundInterval, condition: condition)
        group.inOtherwise = scope(of: siblings[first]).otherwise ? true : nil
        group.hasOtherwise = hasOtherwise && condition != nil ? true : nil
        try group.validateSettings()
        if executionOrder != nil || group.hasOtherwise == true {
            var order = executionOrder ?? executionBlocks.flatMap(\.orderedIDs)
            if let index = order.firstIndex(of: start) { order.insert(group.id, at: index) }
            executionOrder = order
        }
        let children = siblings[first...last]
        let groupIDs = Set(children.compactMap { $0.group?.id })
        groupSettings = (groupSettings ?? []).map { original in
            var child = original
            if groupIDs.contains(child.id) { child.parentID = group.id; child.inOtherwise = nil }
            return child
        } + [group]
        var updated = points
        for block in children where block.group == nil {
            updated[block.indices.lowerBound].groupID = group.id
            updated[block.indices.lowerBound].inOtherwise = nil
        }
        points = updated
        return group.id
    }

    public mutating func editGroup(_ id: UUID, name: String, rounds: Int) throws {
        let interval = groupSettings?.first(where: { $0.id == id })?.roundInterval
        try editGroup(id, name: name, rounds: rounds, roundInterval: interval)
    }

    public mutating func editGroup(_ id: UUID, name: String, rounds: Int, roundInterval: RoundInterval?) throws {
        guard let index = groupSettings?.firstIndex(where: { $0.id == id }),
              var group = groupSettings?[index] else { return }
        group.name = name
        group.rounds = rounds
        group.roundInterval = roundInterval
        try group.validateSettings()
        groupSettings?[index] = group
        updateFormatVersion()
    }

    public mutating func editCondition(_ id: UUID, name: String, condition: ExecutionCondition, hasOtherwise: Bool = false) throws {
        guard let index = groupSettings?.firstIndex(where: { $0.id == id }),
              var group = groupSettings?[index], group.condition != nil else { return }
        guard windowCoordinates || !condition.requiresWindow else { throw PlanError.message("请先绑定窗口，以使用此条件。") }
        group.name = name
        group.condition = condition
        group.hasOtherwise = hasOtherwise ? true : nil
        try group.validateSettings()
        if hasOtherwise && executionOrder == nil { executionOrder = executionBlocks.flatMap(\.orderedIDs) }
        groupSettings?[index] = group
        updateFormatVersion()
    }

    public mutating func ungroup(_ id: UUID) {
        guard let group = groupSettings?.first(where: { $0.id == id }) else { return }
        groupSettings = groupSettings?.filter { $0.id != id }.map { original in
            var child = original
            if child.parentID == id { child.parentID = group.parentID; child.inOtherwise = group.inOtherwise }
            return child
        }
        points = points.map { original in
            var point = original
            if point.groupID == id { point.groupID = group.parentID; point.inOtherwise = group.inOtherwise }
            return point
        }
    }

    mutating func pruneEmptyGroups() {
        guard let groupSettings else { return }
        let groups = groupsByID
        var used: Set<UUID> = []
        let conditions = executionOrder == nil ? [] : groupSettings.filter { $0.condition != nil }.map { Optional($0.id) }
        for root in points.map(\.groupID) + conditions {
            var next = root
            while let id = next, used.insert(id).inserted { next = groups[id]?.parentID }
        }
        let remaining = groupSettings.filter { used.contains($0.id) }
        self.groupSettings = remaining.isEmpty ? nil : remaining
    }

    private func parent(of block: ExecutionBlock) -> UUID? {
        if let group = block.group { return group.parentID }
        return points[block.indices.lowerBound].groupID
    }

    @discardableResult
    public mutating func moveStep(_ id: UUID, relativeTo otherID: UUID, placement: MovePlacement,
                                   maximumDepth: Int = 1) -> Bool {
        let blocks = executionBlocks
        guard id != otherID,
              let source = siblingBlocks(for: id, among: blocks).first(where: { $0.id == id }),
              let target = siblingBlocks(for: otherID, among: blocks).first(where: { $0.id == otherID }) else { return false }
        if executionOrder != nil || placement == .otherwise {
            return moveInOrder(source, relativeTo: target, placement: placement, maximumDepth: maximumDepth)
        }
        let newParent: UUID?
        if placement == .inside {
            guard target.group != nil else { return false }
            newParent = target.id
        } else {
            newParent = parent(of: target)
        }
        let oldParent = parent(of: source)
        let groups = groupsByID
        guard let destinationPath = groupPath(from: newParent, in: groups),
              !destinationPath.contains(where: { $0.id == id }),
              let sourcePath = groupPath(from: oldParent, in: groups) else { return false }
        let originalDepth = sourcePath.count + source.nestingDepth
        let newDepth = destinationPath.count + source.nestingDepth
        guard newDepth <= LoopGroup.nestingDepthRange.upperBound,
              newDepth <= max(originalDepth, maximumDepth) else { return false }

        let boundary = placement == .before ? target.indices.lowerBound : target.indices.upperBound
        // Move the original contiguous range as a unit, adjusting for its removal.
        guard boundary <= source.indices.lowerBound || boundary >= source.indices.upperBound else { return false }
        let destination = boundary - (source.indices.lowerBound < boundary ? source.indices.count : 0)
        guard source.indices.lowerBound != destination || oldParent != newParent else { return false }

        var reordered = points
        var steps = Array(reordered[source.indices])
        if source.group == nil {
            steps[0].groupID = newParent
        } else if let index = groupSettings?.firstIndex(where: { $0.id == id }) {
            groupSettings?[index].parentID = newParent
        }
        reordered.removeSubrange(source.indices)
        reordered.insert(contentsOf: steps, at: destination)
        points = reordered
        return true
    }

    func validateGroups() throws {
        let groups = groupSettings ?? []
        let declared = Set(groups.map(\.id))
        let lookup = groupsByID
        func groupIDs(in blocks: [ExecutionBlock]) -> [UUID] {
            blocks.flatMap { block in block.group == nil ? [] : [block.id] + groupIDs(in: block.children + block.otherwiseChildren) }
        }
        let used = groupIDs(in: executionBlocks)
        guard declared.count == groups.count, declared == Set(used), groups.count == used.count,
              declared.isDisjoint(with: points.map(\.id)),
              points.allSatisfy({ groupPath(from: $0.groupID, in: lookup) != nil }),
              groups.allSatisfy({ groupPath(from: $0.id, in: lookup) != nil }) else {
            throw PlanError.message("循环组的数据无效，请检查组内步骤是否连续以及嵌套关系。")
        }
        if let executionOrder {
            let known = declared.union(points.map(\.id))
            let ids = executionBlocks.flatMap(\.orderedIDs)
            guard Set(executionOrder) == known, executionOrder.count == known.count,
                  Set(ids) == known, ids.count == known.count,
                  ids.filter({ !declared.contains($0) }) == points.map(\.id),
                  groups.allSatisfy({ $0.inOtherwise != true || $0.parentID.flatMap({ lookup[$0]?.condition }) != nil }),
                  points.allSatisfy({ $0.inOtherwise != true || $0.groupID.flatMap({ lookup[$0]?.condition }) != nil }) else {
                throw PlanError.message("判断条件分支或执行顺序无效。")
            }
        } else if groups.contains(where: { $0.inOtherwise == true || $0.hasOtherwise == true }) ||
                    points.contains(where: { $0.inOtherwise == true }) {
            throw PlanError.message("判断条件分支缺少执行顺序。")
        }
        for group in groups {
            guard group.hasOtherwise != true || group.condition != nil else { throw PlanError.message("仅判断条件可启用否则分支。") }
            try group.validateSettings()
        }
    }
}

extension ClickPlan {
    private struct Scope: Hashable {
        var parent: UUID?
        var otherwise = false
    }

    private func scope(of block: ExecutionBlock) -> Scope {
        if let group = block.group { return Scope(parent: group.parentID, otherwise: group.inOtherwise == true) }
        let point = points[block.indices.lowerBound]
        return Scope(parent: point.groupID, otherwise: point.inOtherwise == true)
    }

    private func orderedBlocks(_ order: [UUID]) -> [ExecutionBlock] {
        let groups = groupsByID
        let stepIndices = points.enumerated().reduce(into: [UUID: Int]()) { $0[$1.element.id] = $1.offset }
        var scopes: [Scope: [UUID]] = [:]
        var seen: Set<UUID> = []
        for id in order where seen.insert(id).inserted {
            if let group = groups[id] {
                scopes[Scope(parent: group.parentID, otherwise: group.inOtherwise == true), default: []].append(id)
            } else if let index = stepIndices[id] {
                let step = points[index]
                scopes[Scope(parent: step.groupID, otherwise: step.inOtherwise == true), default: []].append(id)
            }
        }
        var position = 0
        func children(at scope: Scope, depth: Int) -> [ExecutionBlock] {
            guard depth <= LoopGroup.nestingDepthRange.upperBound else { return [] }
            return (scopes[scope] ?? []).compactMap { id in
                if let group = groups[id] {
                    let start = position
                    let matching = children(at: Scope(parent: id), depth: depth + 1)
                    let otherwise = children(at: Scope(parent: id, otherwise: true), depth: depth + 1)
                    return ExecutionBlock(id: id, group: group, indices: start..<position, children: matching, otherwiseChildren: otherwise)
                }
                guard let index = stepIndices[id] else { return nil }
                position += 1
                return ExecutionBlock(id: id, group: nil, indices: index..<(index + 1), children: [])
            }
        }
        return children(at: Scope(), depth: 0)
    }

    mutating func updateExecutionOrder() {
        guard let executionOrder else { return }
        guard !(groupSettings ?? []).isEmpty else { self.executionOrder = nil; return }
        let valid = Set(points.map(\.id) + (groupSettings ?? []).map(\.id))
        var order = executionOrder.filter { valid.contains($0) }
        var seen = Set(order)
        for point in points where seen.insert(point.id).inserted { order.append(point.id) }
        self.executionOrder = order
    }

    @discardableResult
    public mutating func addCondition(after sibling: UUID?, name: String, condition: ExecutionCondition,
                                      hasOtherwise: Bool, maximumDepth: Int) throws -> UUID {
        var order = executionOrder ?? executionBlocks.flatMap(\.orderedIDs)
        var destination = Scope()
        var index = order.endIndex
        if let sibling {
            guard let block = executionBlock(for: sibling),
                  let last = block.orderedIDs.last, let offset = order.firstIndex(of: last) else {
                throw PlanError.message("插入条件的位置已变更。")
            }
            destination = scope(of: block)
            index = offset + 1
        }
        guard windowCoordinates || !condition.requiresWindow else { throw PlanError.message("请先绑定窗口，以使用此条件。") }
        guard let path = groupPath(from: destination.parent, in: groupsByID),
              path.count < min(maximumDepth, LoopGroup.nestingDepthRange.upperBound),
              (groupSettings?.count ?? 0) < Self.maximumSteps else {
            throw PlanError.message("已达到嵌套层数或区块数量上限。")
        }
        var block = LoopGroup(name: name, rounds: 1, parentID: destination.parent, condition: condition)
        block.inOtherwise = destination.otherwise ? true : nil
        block.hasOtherwise = hasOtherwise ? true : nil
        try block.validateSettings()
        order.insert(block.id, at: index)
        executionOrder = order
        groupSettings = (groupSettings ?? []) + [block]
        updateFormatVersion()
        return block.id
    }

    public mutating func appendStep(_ step: ClickPoint, in conditionID: UUID, otherwise: Bool) throws {
        guard points.count < Self.maximumSteps else { throw PlanError.message("已达到步骤数量上限。") }
        guard let block = executionBlock(for: conditionID), let group = block.group, group.condition != nil,
              !otherwise || group.hasOtherwise == true else { throw PlanError.message("这个条件分支当前不可用。") }
        var order = executionOrder ?? executionBlocks.flatMap(\.orderedIDs)
        let after = branchTail(in: block, otherwise: otherwise, excluding: [])
        guard let index = order.firstIndex(of: after) else { throw PlanError.message("未找到条件分支。") }
        var point = step
        point.groupID = conditionID
        point.inOtherwise = otherwise ? true : nil
        order.insert(point.id, at: index + 1)
        var updated = points
        updated.insert(point, at: otherwise ? block.indices.upperBound : (block.otherwiseChildren.first?.indices.lowerBound ?? block.indices.upperBound))
        executionOrder = order
        points = updated
    }

    private func branchTail(in block: ExecutionBlock, otherwise: Bool, excluding removed: Set<UUID>) -> UUID {
        let siblings = otherwise ? block.children + block.otherwiseChildren : block.children
        return siblings.flatMap(\.orderedIDs).last(where: { !removed.contains($0) }) ?? block.id
    }

    private mutating func moveInOrder(_ source: ExecutionBlock, relativeTo target: ExecutionBlock,
                                      placement: MovePlacement, maximumDepth: Int) -> Bool {
        let destination: Scope
        switch placement {
        case .inside, .otherwise:
            guard let group = target.group, placement != .otherwise || group.hasOtherwise == true else { return false }
            destination = Scope(parent: target.id, otherwise: placement == .otherwise)
        case .before, .after:
            destination = scope(of: target)
        }
        let oldScope = scope(of: source)
        let groups = groupsByID
        guard let targetPath = groupPath(from: destination.parent, in: groups),
              let sourcePath = groupPath(from: oldScope.parent, in: groups),
              !targetPath.contains(where: { $0.id == source.id }),
              targetPath.count + source.nestingDepth <= LoopGroup.nestingDepthRange.upperBound,
              targetPath.count <= max(maximumDepth - source.nestingDepth, sourcePath.count) else { return false }

        let currentOrder = executionOrder ?? executionBlocks.flatMap(\.orderedIDs)
        let moving = source.orderedIDs
        let removed = Set(moving)
        guard !removed.contains(target.id) else { return false }
        var order = currentOrder.filter { !removed.contains($0) }
        let marker: UUID
        switch placement {
        case .inside, .otherwise: marker = branchTail(in: target, otherwise: destination.otherwise, excluding: removed)
        case .before: marker = target.id
        case .after: marker = target.orderedIDs.last(where: { !removed.contains($0) }) ?? target.id
        }
        guard let offset = order.firstIndex(of: marker) else { return false }
        order.insert(contentsOf: moving, at: offset + (placement == .before ? 0 : 1))
        guard order != currentOrder || destination != oldScope else { return false }

        var updated = self
        updated.executionOrder = order
        if source.group == nil {
            var point = updated.points[source.indices.lowerBound]
            point.groupID = destination.parent
            point.inOtherwise = destination.otherwise ? true : nil
            updated.points[source.indices.lowerBound] = point
        } else if let index = updated.groupSettings?.firstIndex(where: { $0.id == source.id }) {
            updated.groupSettings?[index].parentID = destination.parent
            updated.groupSettings?[index].inOtherwise = destination.otherwise ? true : nil
        }
        let steps = Dictionary(uniqueKeysWithValues: updated.points.map { ($0.id, $0) })
        updated.points = updated.executionBlocks.flatMap(\.orderedIDs).compactMap { steps[$0] }
        self = updated
        return true
    }
}
