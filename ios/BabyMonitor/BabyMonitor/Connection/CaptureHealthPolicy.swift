//
//  CaptureHealthPolicy.swift
//  BabyMonitor
//
//  "Is the nursery camera actually producing frames? Is the mic actually
//  producing sound?" — evidence in, health and a retry decision out. Pure:
//  no SDK calls, no UI, no clock of its own, same shape as DegradationPolicy.
//
//  It exists because the nursery phone is unattended (SPEC): a capture that dies
//  to a phone call, a Siri request or a trip through the background has to come
//  back on its own, and nothing in this app may ever require a tap in the room
//  where the baby is asleep. One instance guards the camera, one the mic.
//

import Foundation

enum CaptureHealth: Equatable {
    /// Frames / audio buffers are arriving, or capture isn't expected at all.
    case ok
    /// Capture is expected and nothing is arriving. SPEC: tell the parent
    /// (CAMERA_ERROR / MIC_ERROR) and keep retrying.
    case failed

    var label: String {
        switch self {
        case .ok: "ok"
        case .failed: "failed"
        }
    }
}

/// One sample of what this device can see about its own capture.
struct CaptureSignals: Equatable {
    /// This device believes it is capturing right now: the track is published
    /// and not muted. False while the ladder has video paused or nobody is
    /// watching — absence of frames proves nothing then.
    var isExpected = false

    /// Seconds since the last frame / PCM buffer arrived. `nil` means nothing
    /// has arrived at all, which is a failure like any other once the start
    /// grace has passed — a camera that never opened is exactly as dead as one
    /// that stopped.
    var silence: TimeInterval?

    /// A restart could work right now. False while the app is backgrounded:
    /// iOS will not hand a backgrounded app the camera however often it asks,
    /// so retrying there only burns the backoff ladder before the moment it
    /// could actually help. The failure is still reported — the parent is told
    /// the picture is gone either way.
    var canRetry = true
}

struct CaptureHealthPolicy {
    enum Holds {
        /// No frames / no audio this long → failed.
        static let failsAfterSilence: TimeInterval = 3
        /// A camera takes a moment to open, and a republished track a moment to
        /// start. Nothing is called failed until capture has been expected this
        /// long — otherwise every Start would announce a broken camera.
        static let startGrace: TimeInterval = 5
        /// Between retries. The first attempt goes out the moment failure is
        /// declared; these are the gaps after it.
        static let retryBackoff: [TimeInterval] = [2, 5, 10, 20, 30]
    }

    struct Decision: Equatable {
        let health: CaptureHealth
        let shouldRetry: Bool
        /// Which attempt this is, 0-based. The caller escalates on it — a
        /// capturer restart first, a republish once that has plainly not worked.
        let attempt: Int
    }

    private(set) var health: CaptureHealth = .ok

    private var expectedSince: Date?
    private var attempts = 0
    private var nextRetryAt: Date?

    mutating func reset() {
        health = .ok
        expectedSince = nil
        attempts = 0
        nextRetryAt = nil
    }

    mutating func update(_ signals: CaptureSignals, at now: Date) -> Decision {
        guard signals.isExpected else {
            // Capture is off on purpose. Forget everything: when it comes back
            // it gets a fresh start grace rather than being judged on silence
            // it was told to produce.
            reset()
            return Decision(health: .ok, shouldRetry: false, attempt: 0)
        }

        if expectedSince == nil { expectedSince = now }

        // Evidence beats every clock: a frame arriving *is* the recovery, and
        // it resets the ladder so the next outage starts from the fast end.
        if let silence = signals.silence, silence < Holds.failsAfterSilence {
            health = .ok
            attempts = 0
            nextRetryAt = nil
            return Decision(health: .ok, shouldRetry: false, attempt: 0)
        }

        guard let since = expectedSince,
              now.timeIntervalSince(since) >= Holds.startGrace
        else {
            // Still opening. Not healthy, not yet a failure — say nothing.
            return Decision(health: health, shouldRetry: false, attempt: attempts)
        }

        health = .failed

        guard signals.canRetry else {
            return Decision(health: .failed, shouldRetry: false, attempt: attempts)
        }
        if let at = nextRetryAt, now < at {
            return Decision(health: .failed, shouldRetry: false, attempt: attempts)
        }

        let attempt = attempts
        let delay = Holds.retryBackoff[min(attempt, Holds.retryBackoff.count - 1)]
        attempts += 1
        nextRetryAt = now.addingTimeInterval(delay)
        return Decision(health: .failed, shouldRetry: true, attempt: attempt)
    }
}
