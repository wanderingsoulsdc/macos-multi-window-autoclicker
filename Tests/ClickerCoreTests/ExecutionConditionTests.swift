import XCTest
@testable import ClickerCore

final class ExecutionConditionTests: XCTestCase {
    func testEmptyConditionPersistsAndOtherwiseCanBeToggledWithoutLosingSteps() throws {
        var plan = ClickPlan()
        let round = ExecutionCondition.taskRound(2)
        let id = try plan.addCondition(after: nil, name: "条件", condition: round, hasOtherwise: false, maximumDepth: 3)
        XCTAssertEqual(plan.executionBlocks.map(\.id), [id])
        XCTAssertTrue(plan.points.isEmpty)
        XCTAssertThrowsError(try plan.validateForRun())
        try plan.validate()

        let yes = ClickPoint(name: "成立"), no = ClickPoint(name: "否则")
        try plan.appendStep(yes, in: id, otherwise: false)
        try plan.editCondition(id, name: "条件", condition: round, hasOtherwise: true)
        try plan.appendStep(no, in: id, otherwise: true)
        XCTAssertEqual(plan.points.map(\.id), [yes.id, no.id])
        XCTAssertEqual(plan.executionBlocks.first?.children.map(\.id), [yes.id])
        XCTAssertEqual(plan.executionBlocks.first?.otherwiseChildren.map(\.id), [no.id])
        XCTAssertEqual(plan.version, 11)
        try plan.validateForRun()
        let saved = try JSONDecoder().decode(ClickPlan.self, from: JSONEncoder().encode(plan))
        XCTAssertEqual(plan, saved)

        try plan.editCondition(id, name: "条件", condition: round, hasOtherwise: false)
        XCTAssertEqual(plan.runnablePoints.map(\.id), [yes.id])
        XCTAssertEqual(plan.executionBlocks.first?.otherwiseChildren.map(\.id), [no.id])
        try plan.editCondition(id, name: "条件", condition: round, hasOtherwise: true)
        XCTAssertEqual(plan.runnablePoints.map(\.id), [yes.id, no.id])

        var testPlan = plan
        try testPlan.keepOnlyStep(XCTUnwrap(plan.points.first { $0.id == no.id }))
        XCTAssertEqual(testPlan.runnablePoints.map(\.id), [no.id])
        XCTAssertTrue(testPlan.conditions.isEmpty)
        XCTAssertEqual(testPlan.version, 1)
        try testPlan.validateForRun()
    }

    func testMoveLoopIntoOtherwiseAndBackToMatchingBranch() throws {
        var plan = ClickPlan()
        let first = ClickPoint(name: "一"), second = ClickPoint(name: "二"), last = ClickPoint(name: "尾")
        plan.points = [first, second, last]
        let loop = try plan.createGroup(start: first.id, end: second.id, name: "循环组", rounds: 3)
        let node = try plan.addCondition(after: loop, name: "判断", condition: .taskRound(1), hasOtherwise: true, maximumDepth: 3)
        XCTAssertEqual(plan.executionBlocks.map(\.id), [loop, node, last.id])
        XCTAssertTrue(plan.moveStep(loop, relativeTo: node, placement: .otherwise, maximumDepth: 3))
        XCTAssertEqual(plan.executionBlocks.map(\.id), [node, last.id])
        XCTAssertEqual(plan.executionBlocks.first?.otherwiseChildren.first?.id, loop)
        XCTAssertFalse(plan.moveStep(node, relativeTo: loop, placement: .inside, maximumDepth: 8))
        try plan.validateForRun()
        XCTAssertTrue(plan.moveStep(loop, relativeTo: node, placement: .inside, maximumDepth: 3))
        XCTAssertEqual(plan.executionBlocks.first?.children.first?.id, loop)
        XCTAssertTrue(plan.executionBlocks.first?.otherwiseChildren.isEmpty == true)
        try plan.validateForRun()
        XCTAssertTrue(plan.moveStep(last.id, relativeTo: node, placement: .before, maximumDepth: 3))
        XCTAssertEqual(plan.points.map(\.id), [last.id, first.id, second.id])
        try plan.validateForRun()
    }

    func testCanWrapOneStepAndSaveInNestedGroup() throws {
        var plan = ClickPlan()
        plan.windowCoordinates = true
        let first = ClickPoint(), second = ClickPoint()
        plan.points = [first, second]
        try plan.createGroup(start: first.id, end: second.id, name: "循环", rounds: 3)
        let condition = ExecutionCondition.windowSize(width: 843, height: 805, timeout: 3)
        let id = try plan.createGroup(start: first.id, end: first.id, name: "尺寸判断",
                                      rounds: 1, maximumDepth: 2, condition: condition)
        XCTAssertEqual(plan.executionBlocks.first?.children.first?.group?.condition, condition)
        XCTAssertEqual(plan.version, 10)
        XCTAssertNil(plan.totalClicks)
        let data = try JSONEncoder().encode(plan)
        let restored = try JSONDecoder().decode(ClickPlan.self, from: data)
        try restored.validateForRun()
        XCTAssertEqual(restored, plan)
        XCTAssertTrue(condition.matchesWindowSize(CGSize(width: 843, height: 805)))
        XCTAssertFalse(condition.matchesWindowSize(CGSize(width: 429, height: 805)))
        plan.ungroup(id)
        XCTAssertEqual(plan.version, 3)
        XCTAssertEqual(plan.totalClicks, 6)
    }

    func testTaskRoundConditionsAndInvalidConfiguration() throws {
        let specific = ExecutionCondition.taskRound(10)
        let periodic = ExecutionCondition.everyTaskRounds(10)
        XCTAssertEqual((1...21).filter(specific.matchesTaskRound), [10])
        XCTAssertEqual((1...21).filter(periodic.matchesTaskRound), [10, 20])
        var plan = ClickPlan()
        let point = ClickPoint()
        plan.points = [point]
        XCTAssertThrowsError(try plan.createGroup(start: point.id, end: point.id, name: "尺寸判断", rounds: 1,
                                                  condition: .windowSize(width: 429, height: 805, timeout: 0)))
        XCTAssertThrowsError(try plan.createGroup(start: point.id, end: point.id, name: "轮次判断", rounds: 1,
                                                  condition: .everyTaskRounds(0)))
        XCTAssertTrue(plan.conditions.isEmpty)
        XCTAssertEqual(plan.version, 1)
    }
}
