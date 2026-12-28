//
//  ControlMessage.swift
//  BabyMonitor
//
//  The data channel's whole vocabulary, in one place. SPEC: JSON `{v:1, type, …}`,
//  sent ordered + reliable. Later slices add message types (camera, night mode,
//  telemetry); an unknown type decodes to nil and is ignored, so a phone running an
//  older build never chokes on a message a newer one sends.
//

import Foundation

enum ControlMessage: Equatable {
    /// Parent → Baby. Wakes publishing. Means "this parent wants media", not
    /// "begin the session" — see `BabySession`'s watcher ledger.
    ///
    /// A **lease**, not an event: the parent repeats it while it is watching, and
    /// the nursery forgets a watcher that stops renewing. Anything else makes the
    /// camera depend on the SFU noticing a dead client, which it does not reliably
    /// do — a force-quit parent stayed in the participant list indefinitely on
    /// device, and the nursery camera stayed on with it.
    case start

    /// Parent → Baby. Means "this parent stopped watching", not "end the session".
    /// The 120s no-watcher rule is what actually unpublishes.
    case stop

    /// Parent → Baby. Flip the nursery phone between its rear and front camera.
    /// A toggle rather than "use the front one": only the baby device knows which
    /// camera it is actually on after a republish, so the parent asks for a
    /// change rather than asserting a position it can't see.
    case switchCamera

    /// Parent → Baby. Low-light capture on or off (SPEC: 10fps, max ISO, locked
    /// exposure, contrast lift). Manual by decision — auto-flipping the picture
    /// at 3am reads as a glitch.
    case nightMode(on: Bool)

    /// Baby → Parent, on change.
    case battery(percent: Int, isCharging: Bool)

    /// Baby → Parent. The baby stopped its own video on its uplink signal
    /// (SPEC's ladder, Audio-only rung) — the parent's card can say the missing
    /// picture is deliberate. Telemetry, not a command: the parent changes
    /// nothing on receipt but what the screen says.
    case videoPaused

    /// Baby → Parent. Video restored on recovery.
    case videoResumed

    /// Baby → Parent. The nursery camera stopped delivering frames — a call took
    /// the capture session, iOS backgrounded the app, the capture died on its
    /// own. Quiet by design (SPEC): a card over the picture, no alarm. Audio is
    /// the product and audio is unaffected.
    case cameraError

    /// Baby → Parent. Frames are arriving again. Sent on evidence, not on hope:
    /// the nursery phone says this because it saw a frame.
    case cameraRestored

    /// Baby → Parent. The nursery mic stopped delivering audio. Loud by design:
    /// this is the product dying, and it can happen with the connection looking
    /// perfectly healthy — bytes still flowing at the Opus DTX floor while the
    /// room is silent (seen on device 2026-08-02, a call relayed from an Apple
    /// Watch). Feeds the Mic failed state and its alarm.
    case micError

    /// Baby → Parent. Audio buffers are arriving again — clears Mic failed.
    case micRestored

    /// Either direction. "I just deleted the pairing" — sent by the device the
    /// Settings tap happened on, immediately before it disconnects.
    ///
    /// A hint, never the authority: the receiver re-asks the token server and
    /// believes the 403, so a spoofed or stale message can't unpair anybody. It
    /// exists only to collapse the delay — without it the peer waits out its
    /// 20s alone-timer before thinking to ask, and a nursery phone still
    /// offering a live session half a minute after it was unpaired reads as
    /// broken. If it is lost, or the peer is offline, that timer still catches
    /// it.
    case unpaired

    /// Bumped only if the shape changes incompatibly. Messages carrying a version
    /// this build doesn't know are dropped rather than guessed at.
    static let version = 1

    func encoded() -> Data? {
        let wire: Wire = switch self {
        case .start: Wire(v: Self.version, type: "START")
        case .stop: Wire(v: Self.version, type: "STOP")
        case .switchCamera: Wire(v: Self.version, type: "SWITCH_CAMERA")
        case let .nightMode(on):
            Wire(v: Self.version, type: on ? "NIGHT_MODE_ON" : "NIGHT_MODE_OFF")
        case let .battery(percent, isCharging):
            Wire(v: Self.version, type: "BATTERY", pct: percent, charging: isCharging)
        case .videoPaused: Wire(v: Self.version, type: "VIDEO_PAUSED")
        case .videoResumed: Wire(v: Self.version, type: "VIDEO_RESUMED")
        case .cameraError: Wire(v: Self.version, type: "CAMERA_ERROR")
        case .cameraRestored: Wire(v: Self.version, type: "CAMERA_RESTORED")
        case .micError: Wire(v: Self.version, type: "MIC_ERROR")
        case .micRestored: Wire(v: Self.version, type: "MIC_RESTORED")
        case .unpaired: Wire(v: Self.version, type: "UNPAIRED")
        }
        return try? JSONEncoder().encode(wire)
    }

    init?(_ data: Data) {
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data),
              wire.v == Self.version
        else { return nil }

        switch wire.type {
        case "START":
            self = .start
        case "STOP":
            self = .stop
        case "SWITCH_CAMERA":
            self = .switchCamera
        case "NIGHT_MODE_ON":
            self = .nightMode(on: true)
        case "NIGHT_MODE_OFF":
            self = .nightMode(on: false)
        case "BATTERY":
            guard let pct = wire.pct, let charging = wire.charging else { return nil }
            self = .battery(percent: pct, isCharging: charging)
        case "VIDEO_PAUSED":
            self = .videoPaused
        case "VIDEO_RESUMED":
            self = .videoResumed
        case "CAMERA_ERROR":
            self = .cameraError
        case "CAMERA_RESTORED":
            self = .cameraRestored
        case "MIC_ERROR":
            self = .micError
        case "MIC_RESTORED":
            self = .micRestored
        case "UNPAIRED":
            self = .unpaired
        default:
            return nil
        }
    }

    /// Short form for the on-screen log — the phone is the only debugger available
    /// once both devices are out of reach of Xcode.
    var logLabel: String {
        switch self {
        case .start: "START"
        case .stop: "STOP"
        case .switchCamera: "SWITCH_CAMERA"
        case let .nightMode(on): on ? "NIGHT_MODE_ON" : "NIGHT_MODE_OFF"
        case let .battery(percent, isCharging):
            "BATTERY \(percent)%\(isCharging ? " charging" : "")"
        case .videoPaused: "VIDEO_PAUSED"
        case .videoResumed: "VIDEO_RESUMED"
        case .cameraError: "CAMERA_ERROR"
        case .cameraRestored: "CAMERA_RESTORED"
        case .micError: "MIC_ERROR"
        case .micRestored: "MIC_RESTORED"
        case .unpaired: "UNPAIRED"
        }
    }

    /// Optional fields stay optional on the wire: `JSONEncoder` omits nil, so a
    /// START is four bytes of payload rather than a battery message full of nulls.
    private struct Wire: Codable {
        let v: Int
        let type: String
        var pct: Int?
        var charging: Bool?
    }
}
