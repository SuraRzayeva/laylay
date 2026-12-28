//
//  ConnectionStateMachine.swift
//  BabyMonitor
//
//  The parent-side connection state machine — SPEC's states table is the contract,
//  and the unit tests assert its numbers. Pure: signals and a clock in, state out.
//  No SDK calls, no UI, no side effects; Foundation only.
//
//  Hysteresis is the point (decisions.md): bad conditions must persist before a
//  state is declared, good conditions must persist longer before recovery, so the
//  screen never flickers on a blip.
//

import Foundation

/// SDK connection quality with the SDK stripped out. The transport maps its own
/// enum onto this; the machine never sees a LiveKit type.
enum LinkQuality: Equatable {
    case unknown
    case lost
    case poor
    case good
    case excellent

    var isPoorOrWorse: Bool { self == .poor || self == .lost }
    var isGoodOrBetter: Bool { self == .good || self == .excellent }

    /// For picking the worse of two legs. `unknown` has no rank — callers must
    /// handle it before comparing.
    var rank: Int {
        switch self {
        case .unknown: -1
        case .lost: 0
        case .poor: 1
        case .good: 2
        case .excellent: 3
        }
    }

    var label: String {
        switch self {
        case .unknown: "unknown"
        case .lost: "lost"
        case .poor: "poor"
        case .good: "good"
        case .excellent: "excellent"
        }
    }
}

enum ParentConnectionState: String, Equatable {
    case connecting
    case connected
    case degraded
    case critical
    case reconnecting
    case interrupted
    case babyOffline = "baby offline"
    case parentOffline = "parent offline"
    case serviceUnreachable = "service unreachable"
    case micFailed = "mic failed"

    /// Diagnostics-line form. The user-facing texts live in the views.
    var shortLabel: String { rawValue }
}

/// One sample of everything the machine is allowed to know. The adapter fills
/// this from the transport, NWPathMonitor and telemetry; the machine adds time.
struct ConnectionSignals: Equatable {
    /// Worse of the two legs (own link, baby's link). SPEC: excellent/good/poor/lost.
    var quality: LinkQuality = .unknown
    /// SDK says the room connection is up.
    var isRoomConnected = false
    /// SDK is inside a reconnect attempt.
    var isSDKReconnecting = false
    /// The baby device appears in the room participant list.
    var isBabyPresent = false
    /// Received audio bytes increased within the last second. The Opus DTX
    /// keepalive floor (measured 113 B/s) keeps this true in a silent nursery —
    /// zero bytes is real absence, never just quiet.
    var isAudioFlowing = false
    /// Precise seconds since bytes last increased, as the transport measures it.
    /// Used to backdate the silence clock: sampling cadence must not delay the
    /// 3s answer, and the elapsed readout must count from the real freeze.
    var audioSilence: TimeInterval?
    /// NWPathMonitor: this device has a network route of its own.
    var hasOwnNetworkPath = true
    /// Telemetry latch: MIC_ERROR seen and not yet MIC_RESTORED (or an
    /// audio-session reclaim failed, slice 9). Audio is dead while the
    /// connection may look healthy.
    var isMicFailed = false
}

struct ConnectionStateMachine {
    // SPEC's numbers — tests assert these until SPEC changes them.
    enum Holds {
        /// quality ≤ poor this long → Degraded.
        static let degradeAfterPoor: TimeInterval = 3
        /// still poor this long beyond entering Degraded → Critical.
        static let criticalAfterFurtherPoor: TimeInterval = 10
        /// quality ≥ good this long → back to Connected.
        static let recoverAfterGood: TimeInterval = 10
        /// zero received audio bytes this long → Interrupted.
        static let interruptAfterSilence: TimeInterval = 3
        /// media flowing this long → recovery to Connected.
        static let recoverAfterFlowing: TimeInterval = 10
        /// baby absent from the participant list this long → Baby offline.
        static let babyOfflineAfterAbsent: TimeInterval = 10
        /// Connecting with no room connection this long → Service unreachable.
        static let serviceUnreachableAfterConnecting: TimeInterval = 15
        /// A gap between updates longer than this means the app was suspended;
        /// every hold is stale, so the machine starts over from Connecting
        /// rather than firing on old timers the moment it wakes.
        static let staleAfterGap: TimeInterval = 5
        /// Room reconnect attempts while Service unreachable: 5/10/20, capped 30.
        /// Used by the session's retry keeper, kept here with the other numbers.
        static let retryBackoff: [TimeInterval] = [5, 10, 20, 30]
    }

    private(set) var state: ParentConnectionState = .connecting
    private(set) var stateEnteredAt: Date?

    /// When received audio last stopped. Deliberately continuous across relabels
    /// (Interrupted → Baby offline): SPEC's alarm runs one clock from first media
    /// loss, and a relabel never resets it. Slice 5 reads this.
    private(set) var silenceStartedAt: Date?

    /// Media has flowed since the machine last entered Connecting. Interrupted
    /// means "media stopped", so it can only follow media having started; without
    /// this, every fresh connect would be declared Interrupted three seconds in.
    private(set) var hasMediaFlowed = false

    /// Media is already arriving again while an outage state waits out its 10s
    /// recovery hold. Amended on device 2026-08-01: the hold is hysteresis, not
    /// news — a screen saying "Connection lost" over visibly moving video reads
    /// as broken, so the view shows live video with a "stabilizing" chip while
    /// this is true, and the state still recovers on SPEC's clock.
    private(set) var isRecovering = false

    private var flowingSince: Date?
    private var babyAbsentSince: Date?
    private var poorSince: Date?
    private var goodSince: Date?
    private var noRoomSince: Date?
    private var lastUpdatedAt: Date?

    /// Reconnecting and Mic failed return to "prior state" (SPEC); these remember it.
    private var stateBeforeReconnecting: ParentConnectionState = .connected
    private var stateBeforeMicFailed: ParentConnectionState = .connected

    /// Start tapped, or the app returned from a suspension. Everything forgotten.
    mutating func begin(at now: Date) {
        state = .connecting
        stateEnteredAt = now
        silenceStartedAt = nil
        hasMediaFlowed = false
        isRecovering = false
        flowingSince = nil
        babyAbsentSince = nil
        poorSince = nil
        goodSince = nil
        noRoomSince = nil
        lastUpdatedAt = nil
    }

    @discardableResult
    mutating func update(_ signals: ConnectionSignals, at now: Date) -> ParentConnectionState {
        if let last = lastUpdatedAt, now.timeIntervalSince(last) > Holds.staleAfterGap {
            begin(at: now)
        }
        lastUpdatedAt = now

        if signals.isAudioFlowing {
            silenceStartedAt = nil
            if flowingSince == nil { flowingSince = now }
            hasMediaFlowed = true
        } else {
            if silenceStartedAt == nil {
                // Backdated by the transport's own clock (capped at the hold):
                // stats refresh at ~1s, so the edge is seen late — the label
                // must still appear 3s after the real freeze, not 5.
                let known = min(signals.audioSilence ?? 0, Holds.interruptAfterSilence)
                silenceStartedAt = now.addingTimeInterval(-known)
            }
            // A gap shorter than an interruption is sampling jitter, not an
            // outage: it must not reset the 10s recovery hold, and it must not
            // flicker the recovering treatment back to the dark screen.
            if let began = silenceStartedAt,
               now.timeIntervalSince(began) >= Holds.interruptAfterSilence
            {
                flowingSince = nil
            }
        }
        // Absence is only knowable from inside the room: an empty participant
        // list on a dead room connection says nothing about the baby.
        Self.track(&babyAbsentSince,
                   active: signals.isRoomConnected && !signals.isBabyPresent, now: now)
        Self.track(&noRoomSince, active: !signals.isRoomConnected, now: now)

        // Quality evidence persists until contradicted. The SDK refreshes its
        // score sparsely and reads .unknown around reconnects; a hold that reset
        // on every gap could never complete — seen on device as Degraded and
        // Critical outliving a connection that had visibly recovered.
        if signals.quality.isPoorOrWorse {
            if poorSince == nil { poorSince = now }
            goodSince = nil
        } else if signals.quality.isGoodOrBetter {
            if goodSince == nil { goodSince = now }
            poorSince = nil
        }

        let next = nextState(signals, now: now)
        if next != state {
            if next == .reconnecting { stateBeforeReconnecting = state }
            if next == .micFailed { stateBeforeMicFailed = state }
            state = next
            stateEnteredAt = now
            if next == .connecting { hasMediaFlowed = false }
        }

        isRecovering = (state == .interrupted || state == .parentOffline)
            && flowingSince != nil
        return state
    }

    private func nextState(_ signals: ConnectionSignals, now: Date) -> ParentConnectionState {
        let flowingLongEnough = held(flowingSince, Holds.recoverAfterFlowing, now)
        let silentLongEnough = held(silenceStartedAt, Holds.interruptAfterSilence, now)

        // Precedence (SPEC): Mic failed > Parent offline > Baby offline >
        // Interrupted — the most specific cause wins the label.
        if signals.isMicFailed, !flowingLongEnough {
            return .micFailed
        }
        if !signals.hasOwnNetworkPath {
            return .parentOffline
        }
        if held(babyAbsentSince, Holds.babyOfflineAfterAbsent, now) {
            return .babyOffline
        }

        switch state {
        case .connecting:
            if held(noRoomSince, Holds.serviceUnreachableAfterConnecting, now) {
                return .serviceUnreachable
            }
            if signals.isAudioFlowing { return .connected }
            return .connecting

        case .connected:
            if hasMediaFlowed, silentLongEnough { return .interrupted }
            if signals.isSDKReconnecting { return .reconnecting }
            if held(poorSince, Holds.degradeAfterPoor, now) { return .degraded }
            return .connected

        case .degraded:
            if hasMediaFlowed, silentLongEnough { return .interrupted }
            if signals.isSDKReconnecting { return .reconnecting }
            if held(goodSince, Holds.recoverAfterGood, now) { return .connected }
            if held(poorSince, Holds.criticalAfterFurtherPoor, now),
               held(stateEnteredAt, Holds.criticalAfterFurtherPoor, now)
            {
                return .critical
            }
            return .degraded

        case .critical:
            if hasMediaFlowed, silentLongEnough { return .interrupted }
            if signals.isSDKReconnecting { return .reconnecting }
            if held(goodSince, Holds.recoverAfterGood, now) { return .connected }
            return .critical

        case .reconnecting:
            if hasMediaFlowed, silentLongEnough { return .interrupted }
            if !signals.isSDKReconnecting, signals.isRoomConnected, signals.isAudioFlowing {
                return stateBeforeReconnecting
            }
            return .reconnecting

        case .interrupted:
            if flowingLongEnough { return .connected }
            return .interrupted

        case .babyOffline:
            // The baby participant is back: a fresh Connecting, waiting on first
            // media bytes — never straight to Interrupted off the old silence.
            if signals.isRoomConnected, signals.isBabyPresent { return .connecting }
            return .babyOffline

        case .parentOffline:
            // Path restored is not enough — media flowing 10s is the recovery.
            if flowingLongEnough { return .connected }
            return .parentOffline

        case .serviceUnreachable:
            if signals.isRoomConnected { return .connecting }
            return .serviceUnreachable

        case .micFailed:
            // Latch cleared (MIC_RESTORED) or audio demonstrably back for 10s.
            return stateBeforeMicFailed
        }
    }

    private func held(_ since: Date?, _ duration: TimeInterval, _ now: Date) -> Bool {
        guard let since else { return false }
        return now.timeIntervalSince(since) >= duration
    }

    /// Remembers when a condition became continuously true; nil while false.
    private static func track(_ since: inout Date?, active: Bool, now: Date) {
        if active {
            if since == nil { since = now }
        } else {
            since = nil
        }
    }
}
