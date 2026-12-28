//
//  LoudnessWatchTests.swift
//  BabyMonitorTests
//
//  Slice 11a. The readout that can lie by omission, so it is the readout that gets
//  tested. Every case here is a way the screen could claim a quiet nursery it has no
//  evidence for.
//

import XCTest
@testable import BabyMonitor

final class LoudnessWatchTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    private let quiet: Float = 0.01
    private var loud: Float { LoudnessWatch.loudThreshold + 0.05 }

    private func advance(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    // MARK: - The ordinary case

    func testAccumulatesQuietWhileNothingCrossesTheThreshold() {
        var watch = LoudnessWatch()
        watch.begin(at: t0)
        watch.update(level: quiet, isMetering: true, at: advance(600))

        XCTAssertEqual(watch.quietFor(now: advance(600)) ?? 0, 600, accuracy: 0.001)
    }

    func testALoudSoundResetsTheClock() {
        var watch = LoudnessWatch()
        watch.begin(at: t0)
        watch.update(level: quiet, isMetering: true, at: advance(300))
        watch.update(level: loud, isMetering: true, at: advance(400))

        XCTAssertEqual(watch.quietFor(now: advance(1000)) ?? 0, 600, accuracy: 0.001)
    }

    func testExactlyAtTheThresholdCountsAsLoud() {
        var watch = LoudnessWatch()
        watch.begin(at: t0)
        watch.update(level: LoudnessWatch.loudThreshold, isMetering: true, at: advance(120))

        XCTAssertEqual(watch.quietFor(now: advance(300)) ?? 0, 180, accuracy: 0.001)
    }

    // MARK: - Refusing to claim what it doesn't know

    func testSaysNothingBelowTheReportableMinimum() {
        var watch = LoudnessWatch()
        watch.begin(at: t0)
        watch.update(level: quiet, isMetering: true, at: advance(30))

        XCTAssertNil(watch.quietFor(now: advance(30)))
    }

    /// The trap this type exists for: a muted stream meters zero, and zero is not
    /// evidence of a quiet nursery.
    func testGoesBlindWhileNotMeteringRatherThanCountingSilenceAsQuiet() {
        var watch = LoudnessWatch()
        watch.begin(at: t0)
        watch.update(level: quiet, isMetering: true, at: advance(300))
        watch.update(level: 0, isMetering: false, at: advance(400))

        XCTAssertNil(watch.quietFor(now: advance(4000)),
                     "a muted or interrupted stream must not accumulate quiet")
    }

    /// What happened while muted is unknowable, so the clock cannot resume where it
    /// left off — it starts again from the moment listening resumed.
    func testTheClockRestartsAfterABlindWindowRatherThanResuming() {
        var watch = LoudnessWatch()
        watch.begin(at: t0)
        watch.update(level: quiet, isMetering: true, at: advance(600))
        watch.update(level: 0, isMetering: false, at: advance(700))
        watch.update(level: quiet, isMetering: true, at: advance(3600))

        XCTAssertNil(watch.quietFor(now: advance(3630)),
                     "30s after resuming, it is below the reportable minimum again")
        XCTAssertEqual(watch.quietFor(now: advance(3700)) ?? 0, 100, accuracy: 0.001,
                       "counts from the resume, not from before the blind window")
    }

    func testStartsBlindBeforeASessionBegins() {
        let watch = LoudnessWatch()
        XCTAssertNil(watch.quietFor(now: advance(10_000)))
    }

    func testResetGoesBlindAgain() {
        var watch = LoudnessWatch()
        watch.begin(at: t0)
        watch.update(level: quiet, isMetering: true, at: advance(600))
        watch.reset()

        XCTAssertNil(watch.quietFor(now: advance(600)))
    }

    // MARK: - The threshold's failure direction

    /// Stated as a test so it can't drift: reporting a whimper as noise is merely
    /// unhelpful, reporting a cry as quiet is the lie. The threshold stays low.
    func testThresholdIsLowEnoughToUnderClaimQuiet() {
        XCTAssertLessThanOrEqual(LoudnessWatch.loudThreshold, 0.15)
    }
}
