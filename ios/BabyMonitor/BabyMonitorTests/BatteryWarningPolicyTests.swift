//
//  BatteryWarningPolicyTests.swift
//  BabyMonitorTests
//
//  The baby device's battery warning: 20% is a reminder, under 7% is urgent,
//  and a charger means neither. Pure like the ladder and the alarm machine, and
//  tested for the same reason — the interesting behaviour happens over twenty
//  minutes on a phone in another room, where you cannot see it.
//
//  The flapping test is the one that earned this file: on device, a level whose
//  exit threshold sat below its entry pinged once a second, forever.
//

import XCTest
@testable import BabyMonitor

final class BatteryWarningPolicyTests: XCTestCase {
    private var policy = BatteryWarningPolicy()
    private let t0 = Date(timeIntervalSinceReferenceDate: 5_000)

    override func setUp() {
        super.setUp()
        policy = BatteryWarningPolicy()
    }

    private func discharging(_ percent: Int) -> BatteryReading {
        BatteryReading(percent: percent, isCharging: false)
    }

    // MARK: - Thresholds

    func testHealthyBatterySaysNothing() {
        let decision = policy.update(discharging(80), at: t0)
        XCTAssertEqual(decision.level, .none)
        XCTAssertFalse(decision.shouldPing)
    }

    func testTwentyPercentEntersLowAndPingsOnce() {
        let entering = policy.update(discharging(20), at: t0)
        XCTAssertEqual(entering.level, .low)
        XCTAssertTrue(entering.shouldPing)

        // Every tick for the next quarter of an hour: still low, still silent.
        for second in stride(from: 1, through: 900, by: 1) {
            let next = policy.update(discharging(20), at: t0.addingTimeInterval(Double(second)))
            XCTAssertEqual(next.level, .low)
            XCTAssertFalse(next.shouldPing, "unexpected ping at \(second)s")
        }
    }

    func testLowRepeatsEveryTwentyMinutes() {
        XCTAssertTrue(policy.update(discharging(18), at: t0).shouldPing)
        let repeatAt = BatteryWarningPolicy.lowRepeat

        XCTAssertFalse(policy.update(discharging(18), at: t0.addingTimeInterval(repeatAt - 1)).shouldPing)
        XCTAssertTrue(policy.update(discharging(18), at: t0.addingTimeInterval(repeatAt)).shouldPing)
    }

    func testUnderSevenIsCriticalAndRepeatsEveryFiveMinutes() {
        let entering = policy.update(discharging(6), at: t0)
        XCTAssertEqual(entering.level, .critical)
        XCTAssertTrue(entering.shouldPing)

        let repeatAt = BatteryWarningPolicy.criticalRepeat
        XCTAssertFalse(policy.update(discharging(6), at: t0.addingTimeInterval(repeatAt - 1)).shouldPing)
        XCTAssertTrue(policy.update(discharging(6), at: t0.addingTimeInterval(repeatAt)).shouldPing)
    }

    func testFallingFromLowToCriticalPings() {
        XCTAssertTrue(policy.update(discharging(15), at: t0).shouldPing)
        // Far enough later that the one-a-minute floor is not what is being
        // measured here.
        let escalation = policy.update(discharging(5), at: t0.addingTimeInterval(120))
        XCTAssertEqual(escalation.level, .critical)
        XCTAssertTrue(escalation.shouldPing)
    }

    // MARK: - Hysteresis (the bug this file exists for)

    /// A reading parked exactly on the entry threshold must settle, not flap.
    /// It pinged once a second on device when the exit sat below the entry.
    func testReadingOnTheThresholdPingsOnlyOnce() {
        var pings = 0
        for second in 0 ... 300 {
            let decision = policy.update(
                discharging(BatteryWarningPolicy.lowEnters),
                at: t0.addingTimeInterval(Double(second))
            )
            XCTAssertEqual(decision.level, .low)
            if decision.shouldPing { pings += 1 }
        }
        XCTAssertEqual(pings, 1, "the level flapped and re-pinged")
    }

    func testExitsSitAboveTheirEntries() {
        XCTAssertGreaterThan(BatteryWarningPolicy.lowLeaves, BatteryWarningPolicy.lowEnters)
        XCTAssertGreaterThan(BatteryWarningPolicy.criticalLeaves, BatteryWarningPolicy.criticalEnters)
        // Critical has to be reachable from low, or the escalation is dead code.
        XCTAssertLessThan(BatteryWarningPolicy.criticalEnters, BatteryWarningPolicy.lowEnters)
    }

    func testChargingBackUpLeavesLowOnlyAboveTheExit() {
        XCTAssertTrue(policy.update(discharging(20), at: t0).shouldPing)

        // Still below the exit: a charge that hasn't cleared hysteresis yet.
        XCTAssertEqual(policy.update(discharging(24), at: t0.addingTimeInterval(60)).level, .low)
        XCTAssertEqual(policy.update(discharging(25), at: t0.addingTimeInterval(120)).level, .none)
    }

    func testRecoveringFromCriticalToLowIsSilent() {
        XCTAssertTrue(policy.update(discharging(5), at: t0).shouldPing)
        let easing = policy.update(discharging(11), at: t0.addingTimeInterval(120))
        XCTAssertEqual(easing.level, .low)
        XCTAssertFalse(easing.shouldPing)
    }

    // MARK: - The floor

    func testNeverTwoPingsWithinAMinute() {
        XCTAssertTrue(policy.update(discharging(15), at: t0).shouldPing)
        // An escalation arriving seconds later — impossible in a real battery,
        // and the floor is what makes it harmless if it ever isn't.
        XCTAssertFalse(policy.update(discharging(3), at: t0.addingTimeInterval(5)).shouldPing)
    }

    // MARK: - Charging and absence

    func testChargingSuppressesEverything() {
        XCTAssertTrue(policy.update(discharging(5), at: t0).shouldPing)

        let charging = policy.update(
            BatteryReading(percent: 5, isCharging: true),
            at: t0.addingTimeInterval(60)
        )
        XCTAssertEqual(charging.level, .none)
        XCTAssertFalse(charging.shouldPing)
    }

    /// Unplugging after a charge starts the warning over — the parent was told
    /// it was fine, and it is now not fine again.
    func testUnpluggingWarnsAgain() {
        _ = policy.update(BatteryReading(percent: 5, isCharging: true), at: t0)
        let unplugged = policy.update(discharging(5), at: t0.addingTimeInterval(60))
        XCTAssertEqual(unplugged.level, .critical)
        XCTAssertTrue(unplugged.shouldPing)
    }

    func testNoReadingYetSaysNothing() {
        let decision = policy.update(nil, at: t0)
        XCTAssertEqual(decision.level, .none)
        XCTAssertFalse(decision.shouldPing)
    }
}
