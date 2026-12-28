//
//  DeviceReadings.swift
//  BabyMonitor
//
//  Two small facts about the phone this app is running on: how much battery it has,
//  and whether its media volume is high enough to be heard. Both are read the same
//  way on both roles; what each role does with them differs.
//

import AVFoundation
import UIKit

struct BatteryReading: Equatable {
    let percent: Int
    let isCharging: Bool

    var description: String {
        "\(percent)%\(isCharging ? " · charging" : "")"
    }
}

enum DeviceBattery {
    /// iOS reports −1 until this is switched on, and never switches it on itself.
    static func startMonitoring() {
        UIDevice.current.isBatteryMonitoringEnabled = true
    }

    static var reading: BatteryReading? {
        let device = UIDevice.current
        guard device.isBatteryMonitoringEnabled, device.batteryLevel >= 0 else { return nil }
        let state = device.batteryState
        return BatteryReading(
            percent: Int((device.batteryLevel * 100).rounded()),
            isCharging: state == .charging || state == .full
        )
    }
}

/// What the parent is told about the *nursery* phone's battery. SPEC: a banner
/// and one soft ping at 20%, and from 10% the ping repeats every 5 minutes — a
/// nursery phone running out is monitoring ending quietly, so it escalates
/// rather than being said once and forgotten.
enum BatteryWarning: Equatable {
    case none
    case low
    case critical

    var label: String {
        switch self {
        case .none: "ok"
        case .low: "low"
        case .critical: "critical"
        }
    }
}

/// Readings in, warning level and "ping now" out — no sound, no UI, no clock of
/// its own. Kept apart from the session so the thresholds and the repeat rule
/// are readable in one place.
struct BatteryWarningPolicy {
    struct Decision {
        let level: BatteryWarning
        let shouldPing: Bool
    }

    /// One knob per threshold. The exits are *derived* rather than set beside
    /// the entries, because an exit that ends up below its entry makes the
    /// level flap — none → low → none → low, once per tick, a ping each time.
    /// Found on device 2026-08-02, by changing one number to test the warning
    /// without draining a phone; the shipped pair happened to be consistent,
    /// which is the kind of luck that shouldn't be load-bearing.
    ///
    /// *Also amended that day: SPEC's 10% critical moved to 7%, and the two
    /// levels no longer sound alike.* At 20% a nursery phone has hours left,
    /// and a ping every five minutes for hours is the nagging that teaches a
    /// parent to ignore this app — the same failure the false-siren rule exists
    /// to prevent. So 20% is a reminder every 20 minutes (three or four before
    /// it turns critical), and only under 7% — roughly the last twenty minutes
    /// — does it repeat every five.
    static let lowEnters = 20
    static let lowRepeat: TimeInterval = 1200
    static let criticalEnters = 7
    static let criticalRepeat: TimeInterval = 300

    static var lowLeaves: Int { lowEnters + 5 }
    static var criticalLeaves: Int { criticalEnters + 3 }

    /// No two pings within a minute, whatever the levels do. The thresholds
    /// above are shaped not to flap; this is the floor under them, because it
    /// is a sound played beside a sleeping parent and one bad edit must not be
    /// able to turn it into a machine gun.
    static let minimumGap: TimeInterval = 60

    private var level: BatteryWarning = .none
    private var lastPingAt: Date?

    mutating func reset() {
        level = .none
        lastPingAt = nil
    }

    private static func repeatInterval(for level: BatteryWarning) -> TimeInterval? {
        switch level {
        case .none: nil
        case .low: lowRepeat
        case .critical: criticalRepeat
        }
    }

    mutating func update(_ reading: BatteryReading?, at now: Date) -> Decision {
        // A phone on a charger is not on its way to dying, and a soft ping at
        // 3am for a battery that is climbing is exactly the false alarm that
        // teaches a parent to ignore this app.
        guard let reading, !reading.isCharging else {
            reset()
            return Decision(level: .none, shouldPing: false)
        }

        let next: BatteryWarning = switch level {
        case .none:
            if reading.percent <= Self.criticalEnters { .critical }
            else if reading.percent <= Self.lowEnters { .low }
            else { .none }
        case .low:
            if reading.percent <= Self.criticalEnters { .critical }
            else if reading.percent >= Self.lowLeaves { .none }
            else { .low }
        case .critical:
            if reading.percent > Self.criticalLeaves { .low }
            else { .critical }
        }

        var shouldPing = false
        if next != level {
            // Getting worse pings; getting better never does.
            shouldPing = next == .critical || (next == .low && level == .none)
        } else if let interval = Self.repeatInterval(for: next),
                  now.timeIntervalSince(lastPingAt ?? .distantPast) >= interval
        {
            shouldPing = true
        }

        // The floor, applied last: a suppressed ping leaves `lastPingAt` alone,
        // so the repeat clock still counts from a sound that was actually made.
        if shouldPing, now.timeIntervalSince(lastPingAt ?? .distantPast) < Self.minimumGap {
            shouldPing = false
        }

        if shouldPing { lastPingAt = now }
        level = next
        return Decision(level: next, shouldPing: shouldPing)
    }
}

/// The microphone permission, as a readout. On the baby device it decides
/// whether there is a product at all; on the parent it only decides talk-back —
/// and a session that stalls with the permission off has to be diagnosable
/// without a debugger attached, on a phone in another room.
enum MicPermission {
    static var label: String {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: "granted"
        case .denied: "denied"
        case .restricted: "restricted"
        case .notDetermined: "not asked"
        @unknown default: "unknown"
        }
    }
}

/// The camera permission, same shape as the microphone's. On the nursery
/// device a revoked camera is not an error the SDK reports — the publish simply
/// throws — so the screens read it here and say which half is missing rather
/// than sitting on "Starting camera…" forever (device 2026-08-02).
enum CameraPermission {
    static var isDenied: Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .denied, .restricted: true
        default: false
        }
    }

    static var label: String {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: "granted"
        case .denied: "denied"
        case .restricted: "restricted"
        case .notDetermined: "not asked"
        @unknown default: "unknown"
        }
    }
}

/// Guided Access — iOS's own "lock this phone to one app": Settings →
/// Accessibility → Guided Access, then triple-click the side button. It is the
/// only thing that stops a person swiping the nursery phone out of this app,
/// and it costs the app nothing, because it works on every app already.
///
/// **This is a readout and nothing else.** The API that would start a session
/// from code, `requestGuidedAccessSession`, is Autonomous Single App Mode: it
/// needs a *supervised* device with an MDM profile naming this bundle, and
/// fails silently on a phone anyone actually owns. So the nursery screens
/// explain the feature and report whether it is on, and the protection itself
/// is entirely iOS's. Worth stating plainly rather than letting the screens
/// imply the app is doing something.
///
/// What it does not cover: iOS taking the app away on its own — memory,
/// thermal, a crash, a reboot. Those stay the capture-health policy's job, and
/// a backgrounded nursery app still reports CAMERA_ERROR honestly.
enum GuidedAccess {
    static var isOn: Bool {
        UIAccessibility.isGuidedAccessEnabled
    }

    static var label: String { isOn ? "on" : "off" }

    /// Posted when the lock starts or ends. A notification rather than a poll:
    /// this is a thing somebody does once and then leaves alone for months.
    static let statusDidChange = UIAccessibility.guidedAccessStatusDidChangeNotification
}

enum MediaVolume {
    /// decisions.md: `.playAndRecord` ignores the silent switch, but nothing overrides
    /// media volume at zero. A parent who watched something quietly before bed has
    /// silently disarmed the alarm, so the floor is checked rather than assumed.
    static let floor: Float = 0.25

    static var current: Float {
        AVAudioSession.sharedInstance().outputVolume
    }

    static var isBelowFloor: Bool {
        current < floor
    }
}
