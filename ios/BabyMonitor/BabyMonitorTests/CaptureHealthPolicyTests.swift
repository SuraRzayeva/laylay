//
//  CaptureHealthPolicyTests.swift
//  BabyMonitorTests
//
//  The nursery device's own camera and mic: when silence counts as a failure,
//  how often it retries, and what withdraws the failure again. Tested because
//  the whole behaviour plays out over a minute or two on an unattended phone in
//  another room — the one place you cannot watch it happen.
//

import XCTest
@testable import BabyMonitor

final class CaptureHealthPolicyTests: XCTestCase {
    private var policy = CaptureHealthPolicy()
    private let t0 = Date(timeIntervalSinceReferenceDate: 10_000)

    override func setUp() {
        super.setUp()
        policy = CaptureHealthPolicy()
    }

    private func at(_ seconds: TimeInterval) -> Date {
        t0.addingTimeInterval(seconds)
    }

    /// Frames arriving: healthy, silent, nothing to do.
    private func flowing(_ seconds: TimeInterval = 0) -> CaptureSignals {
        CaptureSignals(isExpected: true, silence: seconds, canRetry: true)
    }

    private func silent(canRetry: Bool = true) -> CaptureSignals {
        CaptureSignals(isExpected: true, silence: nil, canRetry: canRetry)
    }

    // MARK: - Nothing is judged until capture is expected

    func testCaptureThatIsNotExpectedIsNeverFailed() {
        // The ladder paused video, or nobody is watching. Absence of frames
        // proves nothing at all here.
        for second in stride(from: 0.0, through: 60.0, by: 1) {
            let decision = policy.update(CaptureSignals(isExpected: false), at: at(second))
            XCTAssertEqual(decision.health, .ok)
            XCTAssertFalse(decision.shouldRetry)
        }
    }

    func testStartGraceKeepsAFreshCameraFromBeingCalledBroken() {
        // A camera takes a moment to open; declaring it dead at three seconds
        // would announce a broken nursery on every single Start.
        for second in stride(from: 0.0, to: CaptureHealthPolicy.Holds.startGrace, by: 0.5) {
            let decision = policy.update(silent(), at: at(second))
            XCTAssertEqual(decision.health, .ok, "failed \(second)s in, inside the grace")
            XCTAssertFalse(decision.shouldRetry)
        }
    }

    // MARK: - Failure and retries

    func testSilenceBeyondTheGraceFailsAndRetriesImmediately() {
        _ = policy.update(silent(), at: t0)
        let decision = policy.update(silent(), at: at(CaptureHealthPolicy.Holds.startGrace))

        XCTAssertEqual(decision.health, .failed)
        XCTAssertTrue(decision.shouldRetry, "the first retry goes out as the failure is declared")
        XCTAssertEqual(decision.attempt, 0)
    }

    func testRetriesFollowTheBackoffLadderAndEscalateTheAttempt() {
        _ = policy.update(silent(), at: t0)
        let first = policy.update(silent(), at: at(5))
        XCTAssertTrue(first.shouldRetry)
        XCTAssertEqual(first.attempt, 0)

        // Nothing in between: the ladder's first gap is two seconds.
        XCTAssertFalse(policy.update(silent(), at: at(6)).shouldRetry)
        XCTAssertFalse(policy.update(silent(), at: at(6.9)).shouldRetry)

        let second = policy.update(silent(), at: at(7))
        XCTAssertTrue(second.shouldRetry)
        XCTAssertEqual(second.attempt, 1, "the caller escalates on this — restart, then republish")

        // …then five seconds.
        XCTAssertFalse(policy.update(silent(), at: at(11)).shouldRetry)
        XCTAssertEqual(policy.update(silent(), at: at(12)).attempt, 2)
    }

    func testTheBackoffStopsGrowingAtItsCap() {
        _ = policy.update(silent(), at: t0)
        var now = CaptureHealthPolicy.Holds.startGrace
        var attempts = 0

        // Walk far past the end of the ladder; the gap must settle at 30s and
        // never grow into a nursery that stops trying.
        while now < 400 {
            let decision = policy.update(silent(), at: at(now))
            if decision.shouldRetry { attempts += 1 }
            now += 1
        }

        let capped = CaptureHealthPolicy.Holds.retryBackoff.last!
        XCTAssertEqual(capped, 30)
        XCTAssertGreaterThan(attempts, 10, "still retrying after six minutes of failure")
    }

    func testABackgroundedAppIsStillFailedButIsNotRetried() {
        _ = policy.update(silent(canRetry: false), at: t0)
        let decision = policy.update(silent(canRetry: false), at: at(10))

        // The parent is told either way — the picture really is gone. What
        // stops is the pointless asking: iOS gives a backgrounded app no camera.
        XCTAssertEqual(decision.health, .failed)
        XCTAssertFalse(decision.shouldRetry)
    }

    func testRetriesResumeWhenRetryingCanWorkAgain() {
        _ = policy.update(silent(canRetry: false), at: t0)
        _ = policy.update(silent(canRetry: false), at: at(10))

        let decision = policy.update(silent(canRetry: true), at: at(11))
        XCTAssertTrue(decision.shouldRetry)
        XCTAssertEqual(decision.attempt, 0, "no attempt was spent while it couldn't work")
    }

    // MARK: - Recovery

    func testAFrameArrivingIsTheRecovery() {
        _ = policy.update(silent(), at: t0)
        XCTAssertEqual(policy.update(silent(), at: at(6)).health, .failed)

        let decision = policy.update(flowing(0.2), at: at(7))
        XCTAssertEqual(decision.health, .ok, "evidence beats every clock")
        XCTAssertFalse(decision.shouldRetry)
    }

    func testRecoveryResetsTheBackoffSoTheNextOutageStartsFast() {
        _ = policy.update(silent(), at: t0)
        _ = policy.update(silent(), at: at(6))
        _ = policy.update(silent(), at: at(9))
        _ = policy.update(flowing(), at: at(10))

        // A second outage retries at once, from the fast end of the ladder —
        // it does not resume the twenty-second gaps the last one had reached.
        let decision = policy.update(silent(), at: at(11))
        XCTAssertTrue(decision.shouldRetry)
        XCTAssertEqual(decision.attempt, 0)
    }

    func testStaleFramesCountAsSilence() {
        // A clock that stopped three seconds ago is not evidence of a live
        // camera; 15fps means a frame every 67ms.
        _ = policy.update(flowing(0), at: t0)
        let decision = policy.update(
            flowing(CaptureHealthPolicy.Holds.failsAfterSilence),
            at: at(CaptureHealthPolicy.Holds.startGrace)
        )
        XCTAssertEqual(decision.health, .failed)
    }

    func testCaptureGoingAwayClearsTheFailure() {
        _ = policy.update(silent(), at: t0)
        XCTAssertEqual(policy.update(silent(), at: at(6)).health, .failed)

        // Stop monitoring, or the ladder pausing video: the camera is off on
        // purpose now, and the parent gets its CAMERA_RESTORED rather than a
        // card left over a session that ended.
        let decision = policy.update(CaptureSignals(isExpected: false), at: at(7))
        XCTAssertEqual(decision.health, .ok)

        // And the next session is judged from scratch, start grace and all.
        XCTAssertEqual(policy.update(silent(), at: at(8)).health, .ok)
        XCTAssertEqual(policy.update(silent(), at: at(10)).health, .ok)
        XCTAssertEqual(policy.update(silent(), at: at(14)).health, .failed)
    }
}
