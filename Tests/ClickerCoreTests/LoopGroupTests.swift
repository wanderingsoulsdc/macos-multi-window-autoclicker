import XCTest
@testable import ClickerCore

final class LoopGroupTests: XCTestCase {
    func testGroupIntervalRoundTripAndLastCycle() throws {
        var plan = ClickPlan()
        plan.points = [ClickPoint(), ClickPoint()]
        let id = try plan.createGroup(start: plan.points[0].id, end: plan.points[1].id, name: "循环组", rounds: 4)
        XCTAssertNil(plan.groupSettings?.first?.roundInterval)
        let interval = RoundInterval(minimum: 1, everyRounds: 2)
        try plan.editGroup(id, name: "循环组", rounds: 4, roundInterval: interval)
        XCTAssertEqual(plan.version, 8)
        let restored = try JSONDecoder().decode(ClickPlan.self, from: JSONEncoder().encode(plan))
        try restored.validateForRun()
        let group = try XCTUnwrap(restored.groupSettings?.first)
        XCTAssertEqual(group.roundInterval, interval)
        XCTAssertEqual(try (1...4).map { try group.delayAfterRound($0) }, [0, 1, 0, 0])
        XCTAssertThrowsError(try plan.editGroup(id, name: "循环组", rounds: 4, roundInterval: RoundInterval(minimum: -1)))
        XCTAssertEqual(plan, restored)
        try plan.editGroup(id, name: "循环组", rounds: 4, roundInterval: nil)
        XCTAssertEqual(plan.version, 3)
    }

    func testNestedCountsAndCompatibility() throws {
        var plan = ClickPlan()
        plan.points = [ClickPoint(name: "A"), ClickPoint(name: "B", count: 2),
                       ClickPoint(name: "跳过", count: 50, enabled: false),
                       ClickPoint(name: "C"), ClickPoint(name: "D")]
        let outer = try plan.createGroup(start: plan.points[0].id, end: plan.points[3].id, name: "外层", rounds: 10)
        let inner = try plan.createGroup(start: plan.points[1].id, end: plan.points[2].id, name: "内层",
                                         rounds: 3, maximumDepth: 2)
        XCTAssertEqual(plan.version, 7)
        XCTAssertEqual(plan.executionBlocks.first?.children[1].group?.id, inner)
        XCTAssertEqual(plan.executionBlocks.first?.children[1].group?.parentID, outer)
        XCTAssertEqual(plan.clicksPerRound, 81)
        XCTAssertThrowsError(try plan.createGroup(start: plan.points[1].id, end: plan.points[2].id,
                                                  name: "超限", rounds: 2, maximumDepth: 2))
        plan.roundInterval = RoundInterval(minimum: 2, everyRounds: 3)
        let restored = try JSONDecoder().decode(ClickPlan.self, from: JSONEncoder().encode(plan))
        try restored.validateForRun()
        XCTAssertEqual(restored, plan)

        plan.ungroup(outer)
        XCTAssertEqual(plan.points.map(\.groupID), [nil, inner, inner, nil, nil])
        XCTAssertNil(plan.groupSettings?.first?.parentID)
        XCTAssertEqual(plan.version, 6)
        try plan.validate()
    }

    func testMoveGroupIntoGroupAndPruneEmptyAncestors() throws {
        var plan = ClickPlan()
        let a = ClickPoint(), b = ClickPoint(), c = ClickPoint(), d = ClickPoint()
        plan.points = [a, b, c, d]
        let inner = try plan.createGroup(start: a.id, end: b.id, name: "内层", rounds: 3)
        let outer = try plan.createGroup(start: c.id, end: d.id, name: "外层", rounds: 2)
        XCTAssertTrue(plan.moveStep(inner, relativeTo: outer, placement: .inside, maximumDepth: 2))
        XCTAssertEqual(plan.executionBlocks.first?.children.map(\.id), [c.id, d.id, inner])
        XCTAssertFalse(plan.moveStep(outer, relativeTo: inner, placement: .inside, maximumDepth: 8))
        XCTAssertEqual(plan.clicksPerRound, 16)
        plan.points.removeAll { $0.id == c.id || $0.id == d.id }
        XCTAssertEqual(plan.executionBlocks.first?.id, outer)
        XCTAssertEqual(plan.executionBlocks.first?.children.first?.id, inner)
        XCTAssertEqual(plan.clicksPerRound, 12)
        try plan.validate()
        plan.points = []
        XCTAssertNil(plan.groupSettings)
    }

    func testCanWrapAnExistingGroupWithFollowingStep() throws {
        var plan = ClickPlan()
        let a = ClickPoint(), b = ClickPoint(), c = ClickPoint()
        plan.points = [a, b, c]
        let inner = try plan.createGroup(start: a.id, end: b.id, name: "内层", rounds: 10)
        let outer = try plan.createGroup(start: inner, end: c.id, name: "外层", rounds: 2, maximumDepth: 2)
        XCTAssertEqual(plan.executionBlocks.map(\.id), [outer])
        XCTAssertEqual(plan.executionBlocks[0].children.map(\.id), [inner, c.id])
        XCTAssertEqual(plan.clicksPerRound, 42)
        try plan.validate()
        plan.groupSettings?[0].parentID = inner
        XCTAssertThrowsError(try plan.validate())
    }

    func testCountsAndRoundTripWithDisabledGroupMember() throws {
        var plan = ClickPlan()
        let before = ClickPoint(name: "入口"), first = ClickPoint(name: "组A", count: 2)
        let disabled = ClickPoint(name: "跳过", count: 50, enabled: false)
        let last = ClickPoint(name: "组B"), after = ClickPoint(name: "返回")
        plan.points = [before, first, disabled, last, after]
        let id = try plan.createGroup(start: first.id, end: last.id, name: "小循环", rounds: 3)
        plan.rounds = 2
        XCTAssertEqual(plan.version, 3)
        XCTAssertEqual(plan.executionBlocks.map(\.indices), [0..<1, 1..<4, 4..<5])
        XCTAssertEqual(plan.executionBlocks[1].group?.id, id)
        XCTAssertEqual(plan.clicksPerRound, 11)
        XCTAssertEqual(plan.totalClicks, 22)
        let restored = try JSONDecoder().decode(ClickPlan.self, from: JSONEncoder().encode(plan))
        try restored.validateForRun()
        XCTAssertEqual(restored, plan)
    }

    func testGroupMovesAsUnitAndCanBeUngrouped() throws {
        var plan = ClickPlan()
        let first = ClickPoint(name: "A"), second = ClickPoint(name: "B"), third = ClickPoint(name: "C"), fourth = ClickPoint(name: "D")
        plan.points = [first, second, third, fourth]
        let id = try plan.createGroup(start: second.id, end: third.id, name: "组", rounds: 2)
        XCTAssertTrue(plan.moveStep(third.id, relativeTo: second.id, placement: .before))
        XCTAssertTrue(plan.moveStep(id, relativeTo: fourth.id, placement: .after))
        XCTAssertEqual(plan.points.map(\.name), ["A", "D", "C", "B"])
        plan.ungroup(id)
        XCTAssertEqual(plan.points.map(\.name), ["A", "D", "C", "B"])
        XCTAssertEqual(plan.version, 1)
        XCTAssertTrue((plan.groupSettings ?? []).isEmpty)
        try plan.validate()
    }

    func testDroppingAtGroupBoundaryChangesMembershipEvenWithoutReordering() throws {
        var plan = ClickPlan()
        let extra = ClickPoint(name: "新增", count: 2)
        let first = ClickPoint(name: "组首"), last = ClickPoint(name: "组尾")
        plan.points = [extra, first, last]
        let group = try plan.createGroup(start: first.id, end: last.id, name: "循环", rounds: 3)

        XCTAssertTrue(plan.moveStep(extra.id, relativeTo: first.id, placement: .before))
        XCTAssertEqual(plan.points.map(\.id), [extra.id, first.id, last.id])
        XCTAssertEqual(plan.points.map(\.groupID), [group, group, group])
        XCTAssertEqual(plan.clicksPerRound, 12)
        try plan.validate()

        XCTAssertTrue(plan.moveStep(extra.id, relativeTo: group, placement: .before))
        XCTAssertEqual(plan.points.map(\.id), [extra.id, first.id, last.id])
        XCTAssertEqual(plan.points.map(\.groupID), [nil, group, group])
        XCTAssertEqual(plan.clicksPerRound, 8)
        try plan.validate()
    }

    func testDroppingOnGroupHeaderAppendsAndCleansUpAnEmptySourceGroup() throws {
        var plan = ClickPlan()
        let first = ClickPoint(), second = ClickPoint(), third = ClickPoint(), fourth = ClickPoint()
        plan.points = [first, second, third, fourth]
        let source = try plan.createGroup(start: first.id, end: second.id, name: "组一", rounds: 2)
        let target = try plan.createGroup(start: third.id, end: fourth.id, name: "组二", rounds: 5)

        XCTAssertFalse(plan.moveStep(source, relativeTo: target, placement: .inside))
        XCTAssertFalse(plan.moveStep(source, relativeTo: third.id, placement: .after))
        XCTAssertTrue(plan.moveStep(first.id, relativeTo: target, placement: .inside))
        XCTAssertTrue(plan.moveStep(second.id, relativeTo: first.id, placement: .before))
        XCTAssertEqual(plan.points.map(\.id), [third.id, fourth.id, second.id, first.id])
        XCTAssertEqual(plan.groupSettings?.map(\.id), [target])
        XCTAssertEqual(plan.totalClicks, 20)

        let restored = try JSONDecoder().decode(ClickPlan.self, from: JSONEncoder().encode(plan))
        XCTAssertEqual(restored, plan)
        try restored.validate()
    }

    func testCopyAndDeletionPreserveGroupMembership() throws {
        var plan = ClickPlan()
        let first = ClickPoint(name: "组首"), last = ClickPoint(name: "组尾"), extra = ClickPoint(name: "普通步骤")
        plan.points = [first, last, extra]
        let id = try plan.createGroup(start: first.id, end: last.id, name: "循环", rounds: 2)
        let inside = try XCTUnwrap(plan.duplicateSteps([last.id], placement: .belowEach))
        let outside = try XCTUnwrap(plan.duplicateSteps([first.id], placement: .bottom))
        XCTAssertEqual(plan.points.map(\.groupID), [id, id, id, nil, nil])
        XCTAssertEqual(plan.points.last?.id, outside)
        plan.points.removeAll { [first.id, last.id, inside].contains($0.id) }
        XCTAssertNil(plan.groupSettings)
        try plan.validate()
    }

    func testRejectsNestedOrBrokenGroupsAndInvalidRounds() throws {
        var plan = ClickPlan()
        let first = ClickPoint(), second = ClickPoint(), third = ClickPoint(), fourth = ClickPoint()
        plan.points = [first, second, third, fourth]
        XCTAssertThrowsError(try plan.createGroup(start: first.id, end: second.id, name: "", rounds: 0))
        let id = try plan.createGroup(start: second.id, end: third.id, name: "", rounds: 1)
        XCTAssertThrowsError(try plan.createGroup(start: first.id, end: fourth.id, name: "", rounds: 2))
        XCTAssertThrowsError(try plan.editGroup(id, name: "", rounds: 1_000_000))
        plan.points.swapAt(2, 3)
        XCTAssertThrowsError(try plan.validate())
    }
}
