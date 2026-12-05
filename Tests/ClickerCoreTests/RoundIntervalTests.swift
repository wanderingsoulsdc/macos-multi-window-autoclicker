import XCTest
@testable import ClickerCore

final class RoundIntervalTests: XCTestCase {
    func testFixedIntervalOnlyAppliesBeforeAnotherRound() throws {
        var plan = ClickPlan()
        plan.rounds = 2
        plan.roundInterval = RoundInterval(minimum: 2.5)

        XCTAssertEqual(try plan.delayAfterRound(0), 0)
        XCTAssertEqual(try plan.delayAfterRound(1), 2.5)
        XCTAssertEqual(try plan.delayAfterRound(2), 0)
        plan.repeatForever = true
        XCTAssertEqual(try plan.delayAfterRound(2), 2.5)
    }

    func testRandomIntervalStaysWithinBounds() throws {
        var plan = ClickPlan()
        plan.repeatForever = true
        plan.roundInterval = RoundInterval(minimum: 3, maximum: 7, everyRounds: 5)
        for round in 1...100 {
            let delay = try plan.delayAfterRound(round)
            if round.isMultiple(of: 5) {
                XCTAssertTrue((3...7).contains(delay))
            } else {
                XCTAssertEqual(delay, 0)
            }
        }
        plan.roundInterval = RoundInterval(minimum: 0, maximum: 0)
        XCTAssertEqual(try plan.delayAfterRound(1), 0)
    }

    func testFixedIntervalSkipsLastRoundAtTheConfiguredBoundary() throws {
        var plan = ClickPlan()
        plan.rounds = 6
        plan.roundInterval = RoundInterval(minimum: 2.5, everyRounds: 3)
        XCTAssertEqual(try (1...6).map { try plan.delayAfterRound($0) }, [0, 0, 2.5, 0, 0, 0])
        plan.repeatForever = true
        XCTAssertEqual(try plan.delayAfterRound(6), 2.5)
    }

    func testIntervalValidationAndPlanCompatibility() throws {
        var plan = ClickPlan()
        plan.points = [ClickPoint()]
        let oldData = try JSONEncoder().encode(plan)
        let oldPlan = try JSONDecoder().decode(ClickPlan.self, from: oldData)
        XCTAssertNil(oldPlan.roundInterval)
        XCTAssertEqual(try oldPlan.delayAfterRound(1), 0)

        plan.roundInterval = RoundInterval(minimum: 5, maximum: 2)
        XCTAssertThrowsError(try plan.validate())
        plan.roundInterval = RoundInterval(minimum: -1)
        XCTAssertThrowsError(try plan.validate())
        plan.roundInterval = RoundInterval(minimum: 0, maximum: .infinity)
        XCTAssertThrowsError(try plan.validate())
        plan.roundInterval = RoundInterval(minimum: 2, maximum: 5)
        XCTAssertEqual(plan.version, 5)
        XCTAssertNoThrow(try plan.validateForRun())
        let restored = try JSONDecoder().decode(ClickPlan.self, from: JSONEncoder().encode(plan))
        XCTAssertEqual(restored, plan)
        XCTAssertEqual(restored.roundInterval?.everyRounds, 1)

        plan.roundInterval?.everyRounds = 3
        XCTAssertEqual(plan.version, 6)
        let spaced = try JSONDecoder().decode(ClickPlan.self, from: JSONEncoder().encode(plan))
        XCTAssertEqual(spaced, plan)
        XCTAssertNoThrow(try spaced.validate())
        plan.roundInterval?.everyRounds = 0
        XCTAssertThrowsError(try plan.validate())
        plan.roundInterval?.everyRounds = 1
        XCTAssertEqual(plan.version, 5)
        plan.roundInterval = nil
        XCTAssertEqual(plan.version, 1)
    }
}
