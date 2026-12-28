//
//  ConnectionStateMachineTests.swift
//  BabyMonitorTests
//
//  SPEC's states table is the contract; these tests assert its numbers — every
//  hold (3s/10s/15s), the precedence rule, the DTX-floor reading of "flowing",
//  and the one silence clock that survives relabels (slice 5 depends on it).
//
//  Time is driven synthetically at the adapter's half-second cadence. A hold
//  passes exactly at its boundary, so each test checks just-under, then at.
//

import XCTest
@testable import BabyMonitor

final class ConnectionStateMachineTests: XCTestCase {
    private var machine = ConnectionStateMachine()
    private let t0 = Date(timeIntervalSinceReferenceDate: 1_000)

    /// Everything fine: in the room, baby present, media arriving.
    private let healthy = ConnectionSignals(
        quality: .excellent,
        isRoomConnected: true,
        isSDKReconnecting: false,
        isBabyPresent: true,
        isAudioFlowing: true,
        hasOwnNetworkPath: true,
        isMicFailed: false
    )

    override func setUp() {
        super.setUp()
        machine = ConnectionStateMachine()
        machine.begin(at: t0)
    }

    // MARK: - Helpers

    private func at(_ seconds: TimeInterval) -> Date {
        t0.addingTimeInterval(seconds)
    }

    /// Feeds the same signals every half-second from `from` through `to`
    /// inclusive, returning the distinct states seen in order.
    @discardableResult
    private func drive(_ signals: ConnectionSignals,
                       from: TimeInterval,
                       to: TimeInterval) -> [ParentConnectionState]
    {
        var seen: [ParentConnectionState] = []
        var time = from
        while time <= to + 0.001 {
            let state = machine.update(signals, at: at(time))
            if seen.last != state { seen.append(state) }
            time += 0.5
        }
        return seen
    }

    /// Connected at 0, poor from 0.5, Degraded by 3.5. Returns the last update time.
    private func enterDegraded() -> TimeInterval {
        machine.update(healthy, at: at(0))
        var poor = healthy
        poor.quality = .poor
        drive(poor, from: 0.5, to: 3.5)
        XCTAssertEqual(machine.state, .degraded)
        return 3.5
    }

    // MARK: - Connecting

    func testStartsInConnecting() {
        XCTAssertEqual(machine.state, .connecting)
    }

    func testFirstMediaBytesConnectImmediately() {
        XCTAssertEqual(machine.update(healthy, at: at(0.5)), .connected)
    }

    func testConnectsBeforeQualityIsKnown() {
        var signals = ConnectionSignals()
        signals.isRoomConnected = true
        signals.isBabyPresent = true
        signals.isAudioFlowing = true
        XCTAssertEqual(machine.update(signals, at: at(0.5)), .connected)
    }

    func testConnectingBecomesBabyOfflineAfterTenSecondsAbsence() {
        var absent = healthy
        absent.isBabyPresent = false
        absent.isAudioFlowing = false
        XCTAssertEqual(drive(absent, from: 0, to: 9.5), [.connecting])
        XCTAssertEqual(machine.update(absent, at: at(10)), .babyOffline)
    }

    func testOwnPathLossIsImmediate() {
        var offline = healthy
        offline.hasOwnNetworkPath = false
        offline.isAudioFlowing = false
        XCTAssertEqual(machine.update(offline, at: at(0.5)), .parentOffline)
    }

    // MARK: - Service unreachable

    func testServiceUnreachableAfterFifteenSecondsWithoutRoom() {
        // Token fetch worked; the room never connects. Baby absence is unknowable
        // from outside the room, so this must not read as Baby offline.
        let noRoom = ConnectionSignals()
        XCTAssertEqual(drive(noRoom, from: 0, to: 14.5), [.connecting])
        XCTAssertEqual(machine.update(noRoom, at: at(15)), .serviceUnreachable)

        var roomBack = noRoom
        roomBack.isRoomConnected = true
        XCTAssertEqual(machine.update(roomBack, at: at(15.5)), .connecting)
    }

    func testMidSessionRoomLossIsInterruptedNotServiceUnreachable() {
        machine.update(healthy, at: at(0))
        var dead = healthy
        dead.isRoomConnected = false
        dead.isBabyPresent = false
        dead.isAudioFlowing = false
        let states = drive(dead, from: 0.5, to: 20)
        XCTAssertFalse(states.contains(.serviceUnreachable),
                       "Service unreachable is only reachable from Connecting")
        XCTAssertEqual(machine.state, .interrupted)
    }

    // MARK: - Quality ladder

    func testDegradedAfterThreeSecondsPoor() {
        machine.update(healthy, at: at(0))
        var poor = healthy
        poor.quality = .poor
        XCTAssertEqual(drive(poor, from: 0.5, to: 3.0), [.connected])
        XCTAssertEqual(machine.update(poor, at: at(3.5)), .degraded)
    }

    func testDegradedRecoversAfterTenSecondsGood() {
        let t = enterDegraded()
        drive(healthy, from: t + 0.5, to: t + 10)
        XCTAssertEqual(machine.state, .degraded)
        XCTAssertEqual(machine.update(healthy, at: at(t + 10.5)), .connected)
    }

    func testCriticalAfterFurtherTenSecondsPoor() {
        let t = enterDegraded()
        var poor = healthy
        poor.quality = .poor
        drive(poor, from: t + 0.5, to: t + 9.5)
        XCTAssertEqual(machine.state, .degraded)
        XCTAssertEqual(machine.update(poor, at: at(t + 10)), .critical)
    }

    func testCriticalRecoversAfterTenSecondsGood() {
        let t = enterDegraded()
        var poor = healthy
        poor.quality = .poor
        drive(poor, from: t + 0.5, to: t + 10)
        XCTAssertEqual(machine.state, .critical)

        let critical = t + 10
        drive(healthy, from: critical + 0.5, to: critical + 10)
        XCTAssertEqual(machine.state, .critical)
        XCTAssertEqual(machine.update(healthy, at: at(critical + 10.5)), .connected)
    }

    func testUnknownQualityNeverResetsRecoveryClocks() {
        // The SDK's score reads .unknown around reconnects and refreshes
        // sparsely; evidence must persist until contradicted or the 10s
        // recovery hold can never complete (seen on device).
        let t = enterDegraded()
        var unknown = healthy
        unknown.quality = .unknown
        drive(healthy, from: t + 0.5, to: t + 2)      // good since t + 0.5
        drive(unknown, from: t + 2.5, to: t + 6)      // gap must not reset it
        drive(healthy, from: t + 6.5, to: t + 10)
        XCTAssertEqual(machine.state, .degraded)
        XCTAssertEqual(machine.update(healthy, at: at(t + 10.5)), .connected)
    }

    func testQualityBlipDoesNotFlicker() {
        machine.update(healthy, at: at(0))
        var poor = healthy
        poor.quality = .poor
        XCTAssertEqual(drive(poor, from: 0.5, to: 2.5), [.connected])
        XCTAssertEqual(drive(healthy, from: 3, to: 8), [.connected])
    }

    // MARK: - Reconnecting

    func testReconnectingReturnsToPriorState() {
        let t = enterDegraded()
        var reconnecting = healthy
        reconnecting.quality = .poor
        reconnecting.isSDKReconnecting = true
        XCTAssertEqual(machine.update(reconnecting, at: at(t + 0.5)), .reconnecting)

        var back = reconnecting
        back.isSDKReconnecting = false
        XCTAssertEqual(machine.update(back, at: at(t + 1)), .degraded)
    }

    func testReconnectingFallsToInterruptedAfterThreeSecondsSilence() {
        machine.update(healthy, at: at(0))
        var reconnecting = healthy
        reconnecting.isSDKReconnecting = true
        reconnecting.isAudioFlowing = false
        XCTAssertEqual(machine.update(reconnecting, at: at(0.5)), .reconnecting)
        drive(reconnecting, from: 1.0, to: 3.0)
        XCTAssertEqual(machine.state, .reconnecting)
        XCTAssertEqual(machine.update(reconnecting, at: at(3.5)), .interrupted)
    }

    // MARK: - Interrupted

    func testInterruptedAfterThreeSecondsSilence() {
        machine.update(healthy, at: at(0))
        var silent = healthy
        silent.isAudioFlowing = false
        XCTAssertEqual(drive(silent, from: 0.5, to: 3.0), [.connected])
        XCTAssertEqual(machine.update(silent, at: at(3.5)), .interrupted)
    }

    func testInterruptedRecoversAfterTenSecondsFlowing() {
        machine.update(healthy, at: at(0))
        var silent = healthy
        silent.isAudioFlowing = false
        drive(silent, from: 0.5, to: 3.5)
        XCTAssertEqual(machine.state, .interrupted)
        XCTAssertFalse(machine.isRecovering)

        // Media back: still Interrupted through the hold, but flagged as
        // recovering — the view shows live video, never "lost" over a moving
        // picture (on-device amendment 2026-08-01).
        drive(healthy, from: 4, to: 13.5)
        XCTAssertEqual(machine.state, .interrupted)
        XCTAssertTrue(machine.isRecovering)
        XCTAssertEqual(machine.update(healthy, at: at(14)), .connected)
        XCTAssertFalse(machine.isRecovering)
    }

    func testSilenceClockIsBackdatedByTheTransportsMeasurement() {
        // The stats cadence sees the freeze late; the transport's own clock says
        // how late. Interrupted must land 3s after the real freeze, not 3s
        // after the machine noticed.
        machine.update(healthy, at: at(0))
        var silent = healthy
        silent.isAudioFlowing = false
        silent.audioSilence = 1.0 // froze a second before the machine saw it
        XCTAssertEqual(machine.update(silent, at: at(1.5)), .connected)
        XCTAssertEqual(machine.silenceStartedAt, at(0.5))
        silent.audioSilence = 3.0
        XCTAssertEqual(machine.update(silent, at: at(3.5)), .interrupted)
    }

    func testShortSilenceBlipNeverResetsRecovery() {
        // Amended on device 2026-08-01: a gap shorter than an interruption is
        // sampling jitter — the 10s recovery hold keeps counting through it and
        // the recovering treatment must not flicker back to the dark screen.
        machine.update(healthy, at: at(0))
        var silent = healthy
        silent.isAudioFlowing = false
        drive(silent, from: 0.5, to: 3.5)
        XCTAssertEqual(machine.state, .interrupted)

        drive(healthy, from: 4, to: 8)            // flowing since 4
        drive(silent, from: 8.5, to: 9.5)         // sub-3s blip
        XCTAssertTrue(machine.isRecovering)
        drive(healthy, from: 10, to: 13.5)
        XCTAssertEqual(machine.state, .interrupted)
        XCTAssertEqual(machine.update(healthy, at: at(14)), .connected)
    }

    func testQuietRoomWithKeepalivesNeverInterrupts() {
        // Opus DTX comfort noise keeps bytes increasing, so the adapter reports
        // flowing — a silent nursery is not an outage.
        XCTAssertEqual(drive(healthy, from: 0, to: 30), [.connected])
    }

    // MARK: - Precedence (Mic failed > Parent offline > Baby offline > Interrupted)

    func testPrecedenceMostSpecificCauseWins() {
        machine.update(healthy, at: at(0))
        var bad = healthy
        bad.isAudioFlowing = false
        bad.isBabyPresent = false
        bad.hasOwnNetworkPath = false
        bad.isMicFailed = true
        drive(bad, from: 0.5, to: 11)
        XCTAssertEqual(machine.state, .micFailed)

        bad.isMicFailed = false
        XCTAssertEqual(machine.update(bad, at: at(11.5)), .parentOffline)

        bad.hasOwnNetworkPath = true
        XCTAssertEqual(machine.update(bad, at: at(12)), .babyOffline)
    }

    // MARK: - The one silence clock

    func testRelabelNeverResetsTheSilenceClock() {
        machine.update(healthy, at: at(0))
        var silent = healthy
        silent.isAudioFlowing = false
        drive(silent, from: 0.5, to: 3.5)
        XCTAssertEqual(machine.state, .interrupted)
        XCTAssertEqual(machine.silenceStartedAt, at(0.5))

        // The baby drops off the participant list; the label changes, the clock
        // must not — SPEC's alarm runs one clock from first media loss.
        var absent = silent
        absent.isBabyPresent = false
        drive(absent, from: 4, to: 14.5)
        XCTAssertEqual(machine.state, .babyOffline)
        XCTAssertEqual(machine.silenceStartedAt, at(0.5))
    }

    func testBabyReturningRestartsFromConnecting() {
        machine.update(healthy, at: at(0))
        var absent = healthy
        absent.isAudioFlowing = false
        absent.isBabyPresent = false
        drive(absent, from: 0.5, to: 14)
        XCTAssertEqual(machine.state, .babyOffline)

        // Back in the room: a fresh Connecting waiting on first bytes — the old
        // silence is not evidence against a connection that hasn't started.
        var back = healthy
        back.isAudioFlowing = false
        XCTAssertEqual(machine.update(back, at: at(14.5)), .connecting)
        XCTAssertEqual(drive(back, from: 15, to: 19), [.connecting])
        XCTAssertEqual(machine.update(healthy, at: at(19.5)), .connected)
    }

    // MARK: - Mic failed

    func testMicFailedIsImmediateAndReturnsToPriorOnRestore() {
        machine.update(healthy, at: at(0))
        var mic = healthy
        mic.isAudioFlowing = false
        mic.isMicFailed = true
        XCTAssertEqual(machine.update(mic, at: at(0.5)), .micFailed)

        var restored = healthy
        restored.isMicFailed = false
        XCTAssertEqual(machine.update(restored, at: at(1)), .connected)
    }

    func testMicFailedYieldsWhenAudioProvesItselfForTenSeconds() {
        machine.update(healthy, at: at(0))
        var mic = healthy
        mic.isMicFailed = true // latch stuck, but audio demonstrably flows
        drive(mic, from: 0.5, to: 9.5)
        XCTAssertEqual(machine.state, .micFailed)
        XCTAssertEqual(machine.update(mic, at: at(10)), .connected)
    }

    // MARK: - Parent offline recovery

    func testParentOfflineRecoveryNeedsTenSecondsOfMedia() {
        machine.update(healthy, at: at(0))
        var offline = healthy
        offline.hasOwnNetworkPath = false
        offline.isAudioFlowing = false
        XCTAssertEqual(machine.update(offline, at: at(0.5)), .parentOffline)
        drive(offline, from: 1, to: 4) // a real outage: silence past the 3s gap

        // Path restored is not recovery; media flowing for 10s is.
        drive(healthy, from: 4.5, to: 14)
        XCTAssertEqual(machine.state, .parentOffline)
        XCTAssertEqual(machine.update(healthy, at: at(14.5)), .connected)
    }

    // MARK: - Lifecycle

    func testSuspensionGapRestartsFromConnecting() {
        machine.update(healthy, at: at(0))
        XCTAssertEqual(machine.state, .connected)

        // The app was suspended for a minute; "silence held" across the gap is
        // stale evidence and must not fire Interrupted the moment it wakes.
        var silent = healthy
        silent.isAudioFlowing = false
        XCTAssertEqual(machine.update(silent, at: at(60)), .connecting)
    }

    func testBeginForgetsEverything() {
        machine.update(healthy, at: at(0))
        var silent = healthy
        silent.isAudioFlowing = false
        drive(silent, from: 0.5, to: 3.5)
        XCTAssertEqual(machine.state, .interrupted)

        machine.begin(at: at(4))
        XCTAssertEqual(machine.state, .connecting)
        XCTAssertNil(machine.silenceStartedAt)
        XCTAssertFalse(machine.hasMediaFlowed)
    }
}
