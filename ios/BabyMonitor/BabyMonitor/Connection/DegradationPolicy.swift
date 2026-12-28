//
//  DegradationPolicy.swift
//  BabyMonitor
//
//  SPEC's degradation ladder — pure: quality in, rung out. No SDK calls, no UI,
//  no side effects; Foundation only. The unit tests assert SPEC's numbers
//  (poor 3s → Reduced, a further 10s → Audio-only, good 10s → recover).
//
//  Each device runs its own copy against its *own* network leg (SPEC: the baby
//  acts on its publish side, the parent on its subscribe side — no command ever
//  crosses the failing link). What acting on a rung means — unpublish, unsubscribe,
//  telemetry — belongs to the session driving it, never to this file.
//

import Foundation

enum DegradationRung: Equatable {
    /// Full video: 640×480@15fps under the publish caps.
    case healthy
    /// Poor held 3s. No action of ours — the SDK's simulcast lowers a layer;
    /// the UI reports it.
    case reduced
    /// Poor a further 10s. The driver stops video on its own leg; audio is
    /// untouched — never disabled, on any rung.
    case audioOnly
    /// The leg stopped delivering entirely. The SDK reconnects; the ladder
    /// takes no action and waits.
    case interrupted

    var label: String {
        switch self {
        case .healthy: "healthy"
        case .reduced: "reduced"
        case .audioOnly: "audio-only"
        case .interrupted: "interrupted"
        }
    }
}

/// One sample of what the policy is allowed to know about its own leg.
struct DegradationSignals: Equatable {
    /// This device's own link as the SFU scores it — never the worse-of-two-legs
    /// blend the connection state machine sees. Guarding the other side's leg
    /// from here would mean acting on a link this device can't fix.
    var quality: LinkQuality = .unknown
    /// The leg is delivering at all. Parent: received bytes moving (the DTX
    /// keepalive floor counts as flowing). Baby: the room link is up and not
    /// inside a reconnect.
    var isFlowing = true
}

struct DegradationPolicy {
    // SPEC's ladder numbers — tests assert these until SPEC changes them.
    enum Holds {
        /// quality ≤ poor this long → Reduced.
        static let reduceAfterPoor: TimeInterval = 3
        /// still poor this long beyond entering Reduced → Audio-only.
        static let audioOnlyAfterFurtherPoor: TimeInterval = 10
        /// quality ≥ good this long → back to Healthy (video returns).
        static let recoverAfterGood: TimeInterval = 10
        /// not flowing this long → Interrupted.
        static let interruptAfterStall: TimeInterval = 3
        /// flowing again this long → Healthy.
        static let recoverAfterFlowing: TimeInterval = 10
    }

    private(set) var rung: DegradationRung = .healthy
    private var rungEnteredAt: Date?

    /// Interrupted means "the leg *stopped* delivering", so it can only follow
    /// the leg having delivered — same gate as the state machine's, for the same
    /// reason: session start must not read as an outage.
    private var hasFlowed = false

    private var poorSince: Date?
    private var goodSince: Date?
    private var stalledSince: Date?
    private var flowingSince: Date?

    /// Session start. Everything forgotten.
    mutating func begin(at now: Date) {
        rung = .healthy
        rungEnteredAt = now
        hasFlowed = false
        poorSince = nil
        goodSince = nil
        stalledSince = nil
        flowingSince = nil
    }

    @discardableResult
    mutating func update(_ signals: DegradationSignals, at now: Date) -> DegradationRung {
        if signals.isFlowing {
            stalledSince = nil
            if flowingSince == nil { flowingSince = now }
            hasFlowed = true
        } else {
            if stalledSince == nil { stalledSince = now }
            // A gap shorter than an interruption is sampling jitter (the state
            // machine's rule, borrowed with its reasoning): it must not reset
            // the 10s recovery hold.
            if held(stalledSince, Holds.interruptAfterStall, now) { flowingSince = nil }
        }

        // Quality evidence persists until contradicted — the SDK's score
        // refreshes sparsely and reads .unknown around reconnects; a hold that
        // reset on every gap could never complete. Same rule as the machine.
        if signals.quality.isPoorOrWorse {
            if poorSince == nil { poorSince = now }
            goodSince = nil
        } else if signals.quality.isGoodOrBetter {
            if goodSince == nil { goodSince = now }
            poorSince = nil
        }

        let next = nextRung(now)
        if next != rung {
            rung = next
            rungEnteredAt = now
            // Quality evidence from before an outage says nothing about the
            // link that comes back; recovery re-earns every hold from scratch.
            if next == .interrupted {
                poorSince = nil
                goodSince = nil
            }
        }
        return rung
    }

    private func nextRung(_ now: Date) -> DegradationRung {
        if hasFlowed, held(stalledSince, Holds.interruptAfterStall, now) {
            return .interrupted
        }

        switch rung {
        case .healthy:
            if held(poorSince, Holds.reduceAfterPoor, now) { return .reduced }
            return .healthy

        case .reduced:
            if held(goodSince, Holds.recoverAfterGood, now) { return .healthy }
            // Both clocks, like the machine's Critical guard: poor for the full
            // 13s *and* at least 10s spent in Reduced — the ladder is walked
            // rung by rung, never jumped.
            if held(poorSince, Holds.reduceAfterPoor + Holds.audioOnlyAfterFurtherPoor, now),
               held(rungEnteredAt, Holds.audioOnlyAfterFurtherPoor, now)
            {
                return .audioOnly
            }
            return .reduced

        case .audioOnly:
            // Straight back to Healthy — SPEC: republish/resubscribe on good
            // held 10s; there is no descent through Reduced on the way up.
            if held(goodSince, Holds.recoverAfterGood, now) { return .healthy }
            return .audioOnly

        case .interrupted:
            if held(flowingSince, Holds.recoverAfterFlowing, now) { return .healthy }
            return .interrupted
        }
    }

    private func held(_ since: Date?, _ duration: TimeInterval, _ now: Date) -> Bool {
        guard let since else { return false }
        return now.timeIntervalSince(since) >= duration
    }
}
