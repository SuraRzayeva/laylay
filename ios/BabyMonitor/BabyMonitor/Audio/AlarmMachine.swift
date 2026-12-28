//
//  AlarmMachine.swift
//  BabyMonitor
//
//  The alarm's clock — SPEC "The alarm" is the contract, and the unit tests assert
//  its numbers. Pure: machine state and a clock in, decision out. No SDK calls, no
//  audio, no UI; Foundation only.
//
//  One clock shared by every source, and a relabel (Interrupted → Baby offline)
//  never resets it: the outage starts once, at first media loss, and ends only at
//  confirmed recovery.
//

import Foundation

enum AlarmPhase: Equatable {
    /// No outage (or none that qualifies — session start never alarms).
    case idle
    /// Outage running, first chime not yet due.
    case armed
    /// The alarm is audible territory: chime fired / siren running / between
    /// repeating chimes. The whole screen is a silence target while here.
    case sounding
    /// Tap-silenced; the outage persists and the alarm returns at `until`.
    case silenced(until: Date)
    /// Hold-stopped for the remainder of this outage.
    case stopped

    var shortLabel: String {
        switch self {
        case .idle: "idle"
        case .armed: "armed"
        case .sounding: "sounding"
        case .silenced: "silenced"
        case .stopped: "stopped"
        }
    }
}

struct AlarmMachine {
    // SPEC's numbers — tests assert these until SPEC changes them.
    enum Holds {
        /// Escalating chimes before the siren: the gaps shrink (30s of quiet,
        /// then 15, then 10, then 5 into the siren) so the cadence itself says
        /// it's getting worse. The first is long enough that Wi-Fi roaming
        /// (~5–15s re-path) can never reach it (decisions.md).
        static let chimeTimes: [TimeInterval] = [30, 45, 55]
        /// Chimes unanswered → siren (or, opted out, the chime repeats instead).
        static let sirenAt: TimeInterval = 60
        /// Cadence of the repeating chime when the siren is opted out.
        static let chimeRepeat: TimeInterval = 60
        /// Any tap buys this much quiet. A half-asleep tap costs at most this.
        static let silenceFor: TimeInterval = 300
    }

    /// What should be true of the sound *now*. `playChime` is an edge (play one
    /// chime this update); `sirenOn` is a level (the loop runs while true).
    struct Decision: Equatable {
        var phase: AlarmPhase = .idle
        var playChime = false
        var sirenOn = false
    }

    private(set) var outageStartedAt: Date?
    private var silencedUntil: Date?
    private var isStoppedForOutage = false
    private var nextChimeAt: Date?
    /// Position in the escalating schedule; past the end means repeat territory.
    private var chimeIndex = 0

    mutating func update(state: ParentConnectionState,
                         hasMediaFlowed: Bool,
                         outageHint: Date?,
                         escalatesToSiren: Bool,
                         now: Date) -> Decision
    {
        let isAlarmSource = state == .interrupted || state == .babyOffline
            || state == .parentOffline || state == .micFailed
        // Degraded and Critical mean media is arriving; Connected is the 10s
        // recovery hold already served. Connecting and Reconnecting are neither —
        // mid-outage they are relabels, and the clock keeps running through them.
        let isRecovered = state == .connected || state == .degraded || state == .critical

        if outageStartedAt == nil {
            // SPEC: never at session start. An outage only begins from a live
            // session — absent baby / down service / own connection out while the
            // parent is looking shows the instruction, no alarm.
            guard isAlarmSource, hasMediaFlowed else { return Decision() }
            // The clock starts at first media loss, not at the state's 3s
            // declaration — the hint is the machine's silence clock, which
            // backdates to the real freeze and survives relabels.
            let began = outageHint.map { min($0, now) } ?? now
            outageStartedAt = began
            chimeIndex = 0
            nextChimeAt = began.addingTimeInterval(Holds.chimeTimes[0])
        } else if isRecovered {
            // Re-arm: silences and stops die with the outage; the next one
            // starts a fresh clock.
            self = AlarmMachine()
            return Decision()
        }

        guard let began = outageStartedAt else { return Decision() }

        if isStoppedForOutage { return Decision(phase: .stopped) }

        if let until = silencedUntil {
            if now < until { return Decision(phase: .silenced(until: until)) }
            silencedUntil = nil
            if escalatesToSiren {
                // Same outage, silence spent: the siren returns directly — no
                // chime, the situation is already known-bad.
                nextChimeAt = nil
            } else {
                // Opted out: the repeating chime returns, starting now.
                chimeIndex = Holds.chimeTimes.count
                nextChimeAt = now.addingTimeInterval(Holds.chimeRepeat)
                return Decision(phase: .sounding, playChime: true)
            }
        }

        let elapsed = now.timeIntervalSince(began)
        var decision = Decision(phase: elapsed >= Holds.chimeTimes[0] ? .sounding : .armed)

        if escalatesToSiren {
            if elapsed >= Holds.sirenAt {
                decision.sirenOn = true
                nextChimeAt = nil
            } else if let due = nextChimeAt, now >= due {
                decision.playChime = true
                chimeIndex += 1
                nextChimeAt = chimeIndex < Holds.chimeTimes.count
                    ? began.addingTimeInterval(Holds.chimeTimes[chimeIndex])
                    : nil
            }
        } else {
            if nextChimeAt == nil {
                // Escalation switched off mid-siren (slice 6's toggle): the
                // siren stops on this decision, the chime cadence resumes.
                chimeIndex = Holds.chimeTimes.count
                nextChimeAt = now.addingTimeInterval(Holds.chimeRepeat)
            }
            if let due = nextChimeAt, now >= due {
                decision.playChime = true
                chimeIndex += 1
                if chimeIndex < Holds.chimeTimes.count {
                    // Still inside the escalating run — same cadence as the
                    // siren path, opted out or not.
                    nextChimeAt = began.addingTimeInterval(Holds.chimeTimes[chimeIndex])
                } else if elapsed < Holds.sirenAt {
                    // SPEC: the 60s siren is replaced by the chime repeating
                    // every 60s — the replacing chime lands in the siren's slot.
                    nextChimeAt = began.addingTimeInterval(Holds.sirenAt)
                } else {
                    nextChimeAt = now.addingTimeInterval(Holds.chimeRepeat)
                }
            }
        }
        return decision
    }

    /// Any tap on the alarm screen — the low-attention path.
    mutating func silence(at now: Date) {
        guard outageStartedAt != nil, !isStoppedForOutage else { return }
        silencedUntil = now.addingTimeInterval(Holds.silenceFor)
    }

    /// Hold 3s — the high-attention path, for the rest of this outage.
    mutating func stopForOutage() {
        guard outageStartedAt != nil else { return }
        isStoppedForOutage = true
        silencedUntil = nil
    }
}
