//
//  BannerQueueTests.swift
//  BabyMonitorTests
//
//  Slice 11a. The contract is the ordering: which of several simultaneous notices a
//  half-asleep parent sees. Asserting it here rather than eyeballing it, because the
//  interesting cases need four things wrong at once.
//

import XCTest
@testable import BabyMonitor

final class BannerQueueTests: XCTestCase {
    func testEmptyResolvesToNothing() {
        XCTAssertEqual(BannerQueue.resolve([]), .none)
    }

    func testShowsAtMostTwoAndCountsTheRest() {
        let result = BannerQueue.resolve([
            .streamMuted, .batteryLow, .micDenied, .volumeTooLow, .callInterrupted
        ])
        XCTAssertEqual(result.shown.count, 2)
        XCTAssertEqual(result.hiddenCount, 3)
    }

    /// Audio is the product: a parent who cannot hear the nursery has no monitor,
    /// whatever else is true at the same time.
    func testAudioFailuresOutrankEverythingExceptASoundingAlarm() {
        let result = BannerQueue.resolve([
            .streamMuted, .batteryCritical, .micFailedBaby, .volumeTooLow, .micFailedPlayback
        ])
        XCTAssertEqual(result.shown, [.micFailedPlayback, .micFailedBaby])
    }

    func testASoundingAlarmAlwaysTakesTheFirstSlot() {
        let result = BannerQueue.resolve([
            .micFailedPlayback, .alarmSounding, .callInterrupted
        ])
        XCTAssertEqual(result.shown.first, .alarmSounding)
    }

    /// The parent already knows they muted it. Anything they chose sorts last.
    func testParentChosenStatesSortBelowEverythingWrong() {
        let result = BannerQueue.resolve([.streamMuted, .batteryLow])
        XCTAssertEqual(result.shown, [.batteryLow, .streamMuted])
    }

    /// An ongoing outage with the alarm suppressed still has to say so — silencing the
    /// alarm must not silence the fact that the connection is gone.
    func testSilencedAlarmOutranksTheThingsThatExplainIt() {
        let result = BannerQueue.resolve([.callInterrupted, .volumeTooLow, .alarmSilenced])
        XCTAssertEqual(result.shown.first, .alarmSilenced)
    }

    func testDuplicatesAreCollapsedRatherThanFillingTheScreen() {
        let result = BannerQueue.resolve([.batteryLow, .batteryLow, .batteryLow])
        XCTAssertEqual(result.shown, [.batteryLow])
        XCTAssertEqual(result.hiddenCount, 0)
    }

    func testNothingIsDroppedSilently() {
        for count in 1 ... BannerKind.allCases.count {
            let candidates = Array(BannerKind.allCases.prefix(count))
            let result = BannerQueue.resolve(candidates)
            XCTAssertEqual(result.shown.count + result.hiddenCount, count,
                           "every candidate must be either shown or counted")
        }
    }

    func testPrioritiesAreUniqueSoOrderingIsDeterministic() {
        let priorities = BannerKind.allCases.map(\.priority)
        XCTAssertEqual(Set(priorities).count, priorities.count)
    }
}
