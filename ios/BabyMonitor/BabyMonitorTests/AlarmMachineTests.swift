//
//  AlarmMachineTests.swift
//  BabyMonitorTests
//
//  SPEC "The alarm" is the contract; these tests assert its numbers — escalating
//  chimes at 30/45/55s, siren 60s, tap-silence 5 min, the one clock relabels
//  never reset, never at session start, and the siren opt-out's repeating chime.
//
//  Time is driven synthetically at the controller's half-second cadence, same as
//  the state machine tests.
//

import XCTest
@testable import BabyMonitor

final class AlarmMachineTests: XCTestCase {
    private var machine = AlarmMachine()
    private let t0 = Date(timeIntervalSinceReferenceDate: 1_000)

    override func setUp() {
        super.setUp()
        machine = AlarmMachine()
    }

    // MARK: - Helpers

    private func at(_ seconds: TimeInterval) -> Date {
        t0.addingTimeInterval(seconds)
    }

    /// Feeds the same state every half-second from `from` through `to` inclusive,
    /// returning each update's time and decision.
    @discardableResult
    private func drive(_ state: ParentConnectionState,
                       from: TimeInterval,
                       to: TimeInterval,
                       hasMediaFlowed: Bool = true,
                       hint: TimeInterval? = nil,
                       escalates: Bool = true) -> [(time: TimeInterval, decision: AlarmMachine.Decision)]
    {
        var seen: [(TimeInterval, AlarmMachine.Decision)] = []
        var time = from
        while time <= to + 0.001 {
            let decision = machine.update(
                state: state,
                hasMediaFlowed: hasMediaFlowed,
                outageHint: hint.map { at($0) },
                escalatesToSiren: escalates,
                now: at(time)
            )
            seen.append((time, decision))
            time += 0.5
        }
        return seen
    }

    private func chimeTimes(_ log: [(time: TimeInterval, decision: AlarmMachine.Decision)]) -> [TimeInterval] {
        log.filter(\.decision.playChime).map(\.time)
    }

    private func firstSirenTime(_ log: [(time: TimeInterval, decision: AlarmMachine.Decision)]) -> TimeInterval? {
        log.first(where: \.decision.sirenOn)?.time
    }

    // MARK: - Never at session start

    func testNoAlarmWhenMediaNeverFlowed() {
        // Starting against an absent baby: Baby offline with no media this
        // session shows the instruction, no alarm — however long it lasts.
        let log = drive(.babyOffline, from: 0, to: 180, hasMediaFlowed: false)
        XCTAssertTrue(log.allSatisfy { $0.decision == AlarmMachine.Decision() })
    }

    func testNoAlarmFromHealthyStates() {
        let log = drive(.connected, from: 0, to: 120)
        XCTAssertTrue(log.allSatisfy { $0.decision == AlarmMachine.Decision() })
    }

    // MARK: - The clock

    func testEscalatingChimesThenSirenAt60() {
        let log = drive(.interrupted, from: 0, to: 90)
        // Amended on device 2026-08-02: three chimes, the gaps shrinking, so
        // the cadence itself escalates before it gets loud.
        XCTAssertEqual(chimeTimes(log), [30, 45, 55])
        XCTAssertEqual(firstSirenTime(log), 60)
        // Before the first chime the phase is armed, after it sounding.
        XCTAssertEqual(log.first { $0.time == 29.5 }?.decision.phase, .armed)
        XCTAssertEqual(log.first { $0.time == 30 }?.decision.phase, .sounding)
    }

    func testClockBackdatesToFirstMediaLoss() {
        // The state was declared 3s after the real freeze (the machine's silence
        // hold); the hint backdates the clock, so the chimes land freeze-relative.
        let log = drive(.interrupted, from: 3, to: 60, hint: 0)
        XCTAssertEqual(chimeTimes(log), [30, 45, 55])
        XCTAssertEqual(firstSirenTime(log), 60)
    }

    func testRelabelNeverResetsClock() {
        // Interrupted at 0, relabelled Baby offline at 10 — one clock throughout.
        drive(.interrupted, from: 0, to: 9.5)
        let log = drive(.babyOffline, from: 10, to: 60)
        XCTAssertEqual(chimeTimes(log), [30, 45, 55])
        XCTAssertEqual(firstSirenTime(log), 60)
    }

    func testConnectingMidOutageKeepsClockRunning() {
        // The baby rejoined (Baby offline → Connecting) but no media yet: the
        // outage is not over, and the clock keeps counting through Connecting.
        drive(.interrupted, from: 0, to: 19.5)
        let log = drive(.connecting, from: 20, to: 35)
        XCTAssertEqual(chimeTimes(log), [30])
    }

    // MARK: - Silence (any tap)

    func testTapSilenceBuysFiveMinutesThenSirenReturnsDirectly() {
        drive(.interrupted, from: 0, to: 65)
        machine.silence(at: at(65))

        let silencedLog = drive(.interrupted, from: 65.5, to: 364.5)
        XCTAssertTrue(silencedLog.allSatisfy { !$0.decision.sirenOn && !$0.decision.playChime })
        XCTAssertEqual(silencedLog.last?.decision.phase, .silenced(until: at(365)))

        // Same outage persists: the siren returns directly — no chime first.
        let after = drive(.interrupted, from: 365, to: 366)
        XCTAssertEqual(firstSirenTime(after), 365)
        XCTAssertEqual(chimeTimes(after), [])
    }

    // MARK: - Stop (hold 3s)

    func testHoldStopSilencesRestOfOutageAndRecoveryReArms() {
        drive(.interrupted, from: 0, to: 65)
        machine.stopForOutage()

        let stopped = drive(.interrupted, from: 65.5, to: 600)
        XCTAssertTrue(stopped.allSatisfy {
            $0.decision.phase == .stopped && !$0.decision.sirenOn && !$0.decision.playChime
        })

        // Recovery re-arms; the next outage runs a fresh clock, stop forgotten.
        drive(.connected, from: 600.5, to: 601)
        let next = drive(.interrupted, from: 700, to: 760)
        XCTAssertEqual(chimeTimes(next), [730, 745, 755])
        XCTAssertEqual(firstSirenTime(next), 760)
    }

    func testRecoveryCancelsSilence() {
        drive(.interrupted, from: 0, to: 40)
        machine.silence(at: at(40))
        drive(.connected, from: 50, to: 51)

        // Fresh outage long after: the old silence must not carry into it.
        let next = drive(.interrupted, from: 100, to: 131)
        XCTAssertEqual(chimeTimes(next), [130])
    }

    func testRecoveryToDegradedEndsOutage() {
        // Mic restored while the link is shaky: Degraded means media is arriving,
        // and that is recovery as far as the alarm is concerned.
        drive(.micFailed, from: 0, to: 40)
        let log = drive(.degraded, from: 40.5, to: 70)
        XCTAssertTrue(log.allSatisfy { $0.decision == AlarmMachine.Decision() })
    }

    // MARK: - Siren opt-out

    func testOptOutRepeatsChimeInsteadOfSiren() {
        // The escalating run is identical; the siren's 60s slot gets a chime
        // instead, then one every 60s for as long as the outage lasts.
        let log = drive(.interrupted, from: 0, to: 200, escalates: false)
        XCTAssertEqual(chimeTimes(log), [30, 45, 55, 60, 120, 180])
        XCTAssertNil(firstSirenTime(log))
    }

    func testOptOutSilenceReturnsRepeatingChime() {
        drive(.interrupted, from: 0, to: 70, escalates: false)
        machine.silence(at: at(70))
        drive(.interrupted, from: 70.5, to: 369.5, escalates: false)

        let after = drive(.interrupted, from: 370, to: 431, escalates: false)
        XCTAssertEqual(chimeTimes(after), [370, 430])
        XCTAssertNil(firstSirenTime(after))
    }

    func testOptOutMidSirenSwitchesToChimes() {
        // Escalation toggled off while the siren is running (slice 6's toggle):
        // the siren stops on the next decision, the chime cadence resumes.
        let siren = drive(.interrupted, from: 0, to: 90)
        XCTAssertEqual(firstSirenTime(siren), 60)

        let after = drive(.interrupted, from: 90.5, to: 200, escalates: false)
        XCTAssertTrue(after.allSatisfy { !$0.decision.sirenOn })
        XCTAssertEqual(chimeTimes(after), [150.5])
    }
}
