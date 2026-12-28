//
//  DegradationPolicyTests.swift
//  BabyMonitorTests
//
//  SPEC's degradation ladder is the contract; these tests assert its numbers —
//  poor 3s → Reduced, a further 10s → Audio-only, good 10s → recover — plus the
//  rules borrowed from the state machine with their reasoning: quality evidence
//  persists through .unknown gaps, short flow gaps don't reset recovery, and
//  a stall before media ever flowed is a session starting, not an outage.
//
//  Time is driven synthetically at the adapters' cadence. A hold passes exactly
//  at its boundary, so each test checks just-under, then at.
//

import XCTest
@testable import BabyMonitor

final class DegradationPolicyTests: XCTestCase {
    private var policy = DegradationPolicy()
    private let t0 = Date(timeIntervalSinceReferenceDate: 2_000)

    private let healthy = DegradationSignals(quality: .excellent, isFlowing: true)
    private let poor = DegradationSignals(quality: .poor, isFlowing: true)
    private let good = DegradationSignals(quality: .good, isFlowing: true)
    /// Around reconnects the SDK's score reads .unknown — evidence, not absence.
    private let unknownQuality = DegradationSignals(quality: .unknown, isFlowing: true)
    private let stalled = DegradationSignals(quality: .unknown, isFlowing: false)

    override func setUp() {
        super.setUp()
        policy = DegradationPolicy()
        policy.begin(at: t0)
    }

    // MARK: - Helpers

    private func at(_ seconds: TimeInterval) -> Date {
        t0.addingTimeInterval(seconds)
    }

    /// Feeds the same signals every half-second from `from` through `to`
    /// inclusive, returning the distinct rungs seen in order.
    @discardableResult
    private func drive(_ signals: DegradationSignals,
                       from: TimeInterval,
                       to: TimeInterval) -> [DegradationRung]
    {
        var seen: [DegradationRung] = []
        var time = from
        while time <= to + 0.001 {
            let rung = policy.update(signals, at: at(time))
            if seen.last != rung { seen.append(rung) }
            time += 0.5
        }
        return seen
    }

    // MARK: - Descent

    func testStaysHealthyWhileQualityIsGood() {
        XCTAssertEqual(drive(healthy, from: 0, to: 30), [.healthy])
    }

    func testPoorHeldThreeSecondsReduces() {
        drive(poor, from: 0, to: 2.5)
        XCTAssertEqual(policy.rung, .healthy, "just under the 3s hold")
        XCTAssertEqual(policy.update(poor, at: at(3)), .reduced, "at the hold")
    }

    func testPoorHeldTenMoreSecondsGoesAudioOnly() {
        drive(poor, from: 0, to: 12.5)
        XCTAssertEqual(policy.rung, .reduced, "just under 3s + 10s")
        XCTAssertEqual(policy.update(poor, at: at(13)), .audioOnly, "at the hold")
    }

    func testLadderIsWalkedRungByRung() {
        // Never healthy → audioOnly in one step, whatever the elapsed time says.
        XCTAssertEqual(drive(poor, from: 0, to: 20), [.healthy, .reduced, .audioOnly])
    }

    func testQualityGapsDoNotResetTheLadder() {
        // Poor, then .unknown while the SDK's score goes quiet, then poor again.
        // Evidence persists until contradicted: the 13s clock runs through the gap.
        drive(poor, from: 0, to: 3)
        XCTAssertEqual(policy.rung, .reduced)
        drive(unknownQuality, from: 3.5, to: 8)
        XCTAssertEqual(policy.rung, .reduced, "an unknown gap is not recovery")
        drive(poor, from: 8.5, to: 12.5)
        XCTAssertEqual(policy.rung, .reduced)
        XCTAssertEqual(policy.update(poor, at: at(13)), .audioOnly,
                       "poor-since survives the gap; the hold completes on the original clock")
    }

    // MARK: - Recovery

    func testGoodHeldTenSecondsRecoversFromReduced() {
        drive(poor, from: 0, to: 3)
        XCTAssertEqual(policy.rung, .reduced)
        drive(good, from: 3.5, to: 12.5)
        XCTAssertEqual(policy.rung, .reduced, "just under the 10s recovery hold")
        XCTAssertEqual(policy.update(good, at: at(13.5)), .healthy, "at the hold")
    }

    func testGoodHeldTenSecondsRecoversFromAudioOnlyStraightToHealthy() {
        drive(poor, from: 0, to: 13)
        XCTAssertEqual(policy.rung, .audioOnly)
        let seen = drive(good, from: 13.5, to: 23.5)
        XCTAssertEqual(seen, [.audioOnly, .healthy],
                       "no descent through Reduced on the way up — video just returns")
    }

    func testGoodBlipDoesNotRecover() {
        drive(poor, from: 0, to: 13)
        XCTAssertEqual(policy.rung, .audioOnly)
        drive(good, from: 13.5, to: 22)
        // One poor sample inside the recovery hold: the 10s must restart.
        policy.update(poor, at: at(22.5))
        drive(good, from: 23, to: 32.5)
        XCTAssertEqual(policy.rung, .audioOnly, "9.5s of good after the blip is not 10")
        XCTAssertEqual(policy.update(good, at: at(33)), .healthy, "a fresh 10 from the blip")
    }

    // MARK: - Interrupted

    func testStallHeldThreeSecondsInterrupts() {
        drive(healthy, from: 0, to: 5)
        drive(stalled, from: 5.5, to: 7.5)
        XCTAssertEqual(policy.rung, .healthy, "just under the 3s stall hold")
        XCTAssertEqual(policy.update(stalled, at: at(8.5)), .interrupted, "at the hold")
    }

    func testNoInterruptBeforeMediaEverFlowed() {
        // A parent's session starts with nothing arriving yet — that is a session
        // starting, not an outage.
        XCTAssertEqual(drive(stalled, from: 0, to: 30), [.healthy])
    }

    func testInterruptedRecoversAfterFlowingTenSeconds() {
        drive(healthy, from: 0, to: 5)
        drive(stalled, from: 5.5, to: 10)
        XCTAssertEqual(policy.rung, .interrupted)
        drive(healthy, from: 10.5, to: 20)
        XCTAssertEqual(policy.rung, .interrupted, "just under the 10s recovery hold")
        XCTAssertEqual(policy.update(healthy, at: at(20.5)), .healthy, "at the hold")
    }

    func testShortFlowGapDoesNotResetRecovery() {
        drive(healthy, from: 0, to: 5)
        drive(stalled, from: 5.5, to: 10)
        XCTAssertEqual(policy.rung, .interrupted)
        // Flowing again, with a single half-second gap in the middle — sampling
        // jitter, not a fresh outage; the recovery hold keeps its clock.
        drive(healthy, from: 10.5, to: 15)
        policy.update(stalled, at: at(15.5))
        drive(healthy, from: 16, to: 20.5)
        XCTAssertEqual(policy.rung, .healthy, "recovery completed on the original clock")
    }

    func testInterruptClearsStaleQualityEvidence() {
        // Down the whole ladder, through an outage, out the other side: the
        // link that comes back re-earns every hold from a clean slate.
        drive(poor, from: 0, to: 13)
        XCTAssertEqual(policy.rung, .audioOnly)
        drive(stalled, from: 13.5, to: 17)
        XCTAssertEqual(policy.rung, .interrupted)
        drive(healthy, from: 17.5, to: 27.5)
        XCTAssertEqual(policy.rung, .healthy, "recovery is direct — never back into audioOnly")
        drive(poor, from: 28, to: 30.5)
        XCTAssertEqual(policy.rung, .healthy, "old poor evidence is gone; the 3s starts fresh")
        XCTAssertEqual(policy.update(poor, at: at(31)), .reduced)
    }
}
