//
//  LoudnessWatch.swift
//  BabyMonitor
//
//  Slice 11a. The "no loud sounds for 41m" readout on Live.
//
//  It exists because the success metric is a parent who does not come back to check, and
//  nothing on that screen previously answered "has it been quiet?". The Pulse shows the
//  present moment; this is the only thing in the app with a memory.
//
//  It is a pure function with tests for one reason: it is the only readout in the build
//  that can *lie by omission*. Two traps, both closed here:
//
//  1. **It may only ever claim the absence of something loud** — never "quiet". A
//     threshold on a peak meter cannot know a room is quiet; it can know nothing crossed
//     the line. The wording on screen matches this exactly, and the threshold is set low
//     so it under-claims rather than over-claims.
//  2. **It must go blind when it is not listening.** Muted stream, a call holding the
//     audio session, or no stream at all all produce a level of zero, which would
//     otherwise accumulate into "no loud sounds for 3h" while the parent heard nothing at
//     all. On resuming, the clock restarts from that moment, because what happened during
//     the blind window is genuinely unknown.
//

import Foundation

struct LoudnessWatch: Equatable, Sendable {
    /// Peak played-out level counted as a loud sound.
    ///
    /// **Starting value — tune on device**, like every other threshold in this build.
    /// The failure direction that matters: a threshold too *low* reports a whimper as
    /// noise and resets the clock, which is merely unhelpful. A threshold too *high*
    /// reports "no loud sounds for 41m" through a crying baby, which is the kind of lie
    /// this product exists not to tell. When in doubt, lower it.
    static let loudThreshold: Float = 0.10

    /// Below this the readout stays hidden. "No loud sounds for 2m" is noise; the line
    /// earns its place on the screen only once it means something.
    static let minimumReportable: TimeInterval = 60

    private(set) var lastLoudAt: Date?
    /// Not metering — muted, interrupted by a call, or no stream. Nothing may be claimed
    /// about a window we did not listen to.
    private(set) var isBlind = true

    init() {}

    mutating func begin(at now: Date) {
        lastLoudAt = now
        isBlind = false
    }

    mutating func reset() {
        lastLoudAt = nil
        isBlind = true
    }

    /// - Parameter isMetering: the received-level meter is actually running. `false`
    ///   covers a muted stream, a call holding the session, and an absent stream — all of
    ///   which read as a level of zero and none of which are evidence of a quiet nursery.
    mutating func update(level: Float, isMetering: Bool, at now: Date) {
        guard isMetering else {
            isBlind = true
            return
        }

        if isBlind {
            // Coming back from a blind window: the clock starts now. Carrying the old
            // timestamp across would silently count the muted minutes as quiet ones.
            isBlind = false
            lastLoudAt = now
            return
        }

        if lastLoudAt == nil { lastLoudAt = now }
        if level >= Self.loudThreshold { lastLoudAt = now }
    }

    /// How long since anything crossed the threshold, or `nil` when the answer would be
    /// unknown or too short to be worth saying.
    func quietFor(now: Date) -> TimeInterval? {
        guard !isBlind, let lastLoudAt else { return nil }
        let interval = now.timeIntervalSince(lastLoudAt)
        guard interval >= Self.minimumReportable else { return nil }
        return interval
    }
}
