//
//  Haptics.swift
//  BabyMonitor
//
//  Slice 11a. One owner of touch feedback, for the same reason AlarmController is the
//  one owner of sound.
//
//  Haptics carry more weight in this app than they usually would: once the controls
//  lose their labels, the tap in your hand is the confirmation the word used to give.
//  And the nursery is out of sight — when the parent holds the mic button, feedback in
//  the palm is the *only* evidence anything opened.
//
//  UIKit generators rather than CoreHaptics: no new dependency, and they already honour
//  the system's haptics setting and Low Power Mode without being asked.
//

import UIKit

@MainActor
enum Haptics {
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let soft = UIImpactFeedbackGenerator(style: .soft)
    private static let heavy = UIImpactFeedbackGenerator(style: .heavy)
    private static let notice = UINotificationFeedbackGenerator()
    private static let select = UISelectionFeedbackGenerator()

    /// Call before a gesture that is *about* to produce feedback — wakes the Taptic
    /// Engine so the first tap isn't late. Cheap, and a late haptic reads as a missed one.
    static func prepare() {
        light.prepare()
        notice.prepare()
    }

    /// The mic opened. The nursery is out of sight; this is the whole confirmation.
    static func talkStart() { light.impactOccurred() }
    /// The mic closed.
    static func talkEnd() { soft.impactOccurred(intensity: 0.6) }

    /// Any icon-only toggle — mute, camera, low-light, keep-screen-on.
    static func toggle() { select.selectionChanged() }

    /// SPEC: haptic on entering Degraded, no sound cue (Silent Recovery). A single
    /// heavy thud — the double-tick warning haptic went unnoticed twice on device.
    static func degraded() { heavy.impactOccurred() }

    /// Paired. The one genuinely happy moment in the app.
    static func paired() { notice.notificationOccurred(.success) }

    /// While a hold is filling. Deliberately faint and repeated: it should feel like
    /// something charging up, not like a series of separate taps.
    static func holdTick() { light.impactOccurred(intensity: 0.45) }

    /// The hold completed — the alarm stopped.
    static func holdComplete() { notice.notificationOccurred(.success) }

    /// A slide reached its commit point. Starting a night's monitoring is the most
    /// consequential thing this app does on purpose; it should land in the hand.
    static func committed() { notice.notificationOccurred(.success) }

    /// A destructive commit landed (Stop monitoring). Distinct from `committed` on
    /// purpose — ending a session should not feel like the same event as starting one.
    static func sessionEnded() { notice.notificationOccurred(.warning) }
}
