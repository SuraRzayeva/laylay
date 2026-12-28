//
//  BannerQueue.swift
//  BabyMonitor
//
//  Slice 11a. Which of several simultaneous notices a half-asleep parent actually sees,
//  and in what order.
//
//  Why this is a pure function with tests rather than a `VStack`: seven banners could
//  previously show at once on Live, stacking over each other and over the video
//  (slice-5 device run). "What does the parent see when four things are true at 3am" is
//  a product rule that is expensive to get wrong and impossible to eyeball — the same
//  argument that put the state machine and the degradation ladder in this folder.
//
//  No SwiftUI here on purpose. Ordering is the logic; icon, tint and wording are the
//  view's business, and the battery pills need a live percentage the queue never sees.
//

import Foundation

enum BannerKind: CaseIterable, Hashable, Sendable {
    /// An outage is sounding right now.
    case alarmSounding
    /// This device's own playback never came back after a call — you can hear nothing.
    case micFailedPlayback
    /// The nursery microphone is dead.
    case micFailedBaby
    /// Outage ongoing, alarm suppressed for five minutes.
    case alarmSilenced
    /// Outage ongoing, alarm stopped for the remainder of it.
    case alarmStopped
    /// A call holds the audio session; monitor playback is paused.
    case callInterrupted
    /// Media volume is below the floor — the alarm has been silently disarmed.
    case volumeTooLow
    case batteryCritical
    case batteryLow
    /// Talk-back unavailable because the microphone permission is off.
    case micDenied
    /// The parent muted the stream. Never the alarm.
    case streamMuted

    /// Lower sorts first. The ordering encodes three judgements:
    ///
    /// 1. **Audio failures outrank everything**, because audio is the product. A parent
    ///    who cannot hear the nursery has no monitor, whatever else the screen says.
    /// 2. **The alarm outranks its own explanations.** While it is sounding, that is the
    ///    news; why it started can wait for the second slot.
    /// 3. **Anything the parent chose sorts last.** You already know you muted it.
    var priority: Int {
        switch self {
        case .alarmSounding: 0
        case .micFailedPlayback: 1
        case .micFailedBaby: 2
        case .alarmSilenced: 3
        case .alarmStopped: 4
        case .callInterrupted: 5
        case .volumeTooLow: 6
        case .batteryCritical: 7
        case .batteryLow: 8
        case .micDenied: 9
        case .streamMuted: 10
        }
    }
}

struct BannerResolution: Equatable, Sendable {
    var shown: [BannerKind]
    /// Withheld, not discarded. The screen shows a count rather than pretending these
    /// aren't true — bounded, but never silently swallowed.
    var hiddenCount: Int

    static let none = BannerResolution(shown: [], hiddenCount: 0)
}

enum BannerQueue {
    /// Two. One is a screen that hides real information; three is the stack this
    /// replaced, which covered the video it was drawn over.
    static let visibleLimit = 2

    static func resolve(_ candidates: [BannerKind], limit: Int = visibleLimit) -> BannerResolution {
        guard limit > 0 else {
            return BannerResolution(shown: [], hiddenCount: Set(candidates).count)
        }

        // Deduped: callers assemble this list from independent booleans and the same
        // condition can be reachable twice.
        let ranked = Set(candidates).sorted { $0.priority < $1.priority }

        return BannerResolution(
            shown: Array(ranked.prefix(limit)),
            hiddenCount: max(0, ranked.count - limit)
        )
    }
}
