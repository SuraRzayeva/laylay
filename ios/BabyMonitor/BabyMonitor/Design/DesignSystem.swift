//
//  DesignSystem.swift
//  BabyMonitor
//
//  Slice 11a. The tokens the whole app draws from — see decisions.md, "Quiet Design".
//
//  The one rule worth restating here, because it is the reason the palette is shaped
//  this way: **lavender is the only colour that means "touch me"**. It appears nowhere
//  in the state ladder, so it can never be read as a warning. Everything that reports a
//  condition is a pastel — mint, peach, rose — dimmed for a dark room. The alarm does
//  its shouting through the speaker, not the screen.
//
//  **There is one appearance.** No light mode, no follow-the-system option, and nothing
//  in Settings to change it with — see decisions.md, "Dark only". So these are flat
//  colours rather than trait-resolved pairs: a light palette that no screen can reach is
//  a palette nobody ever looks at, and it would rot quietly until the day someone turned
//  it back on. The light values that existed are in git history if that day comes.
//

import SwiftUI

// MARK: - Colour

enum Night {
    /// Near-black with a violet cast, never a default grey — the neutral is tinted
    /// toward the accent so the whole screen reads as one temperature.
    static let ground = hex(0x0A0810)
    /// Blurred material behind floating pills. There are no rigid cards in this app.
    static let raise = hex(0x1E1A29)
    static let hair = hex(0x2A2436)

    static let ink = hex(0xEFEAF7)
    static let inkDim = hex(0x9C94AE)
    static let inkFaint = hex(0x635B75)

    /// Interactive, and the Pulse at rest.
    static let lavender = hex(0xB9A7F5)

    /// Connected · publishing · someone is watching.
    static let mint = hex(0x93E0C2)
    /// Degraded · reduced video · low battery · camera trouble.
    static let peach = hex(0xF2C08E)
    /// Interrupted · offline · mic failed · alarm · stop.
    static let rose = hex(0xF09AA6)

    // Chrome floating over a moving picture, rather than on the page. Kept separate
    // from `ink` because it sits on whatever the camera happens to be pointing at —
    // `VideoScrim` is what makes it survive a sunlit cot.
    static let onVideoInk = Color(white: 0.96)
    static let onVideoDim = Color(white: 0.70)
    static let onVideoMaterial = Color.white.opacity(0.10)

    private static func hex(_ value: UInt32) -> Color {
        Color(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}

// MARK: - Type

/// Two sizes do almost everything. There is deliberately no middle tier — that is
/// what makes the big things read as big from across a dark room.
///
/// Everything a parent *reads* is relative to a text style so Dynamic Type works;
/// only the hero numerals are fixed, and they are already enormous.
enum NightType {
    /// The elapsed-outage clock and the wall clock. Tabular so digits don't dance.
    static let display = Font.system(size: 56, weight: .light, design: .rounded)
        .monospacedDigit()
    static let timer = Font.system(size: 44, weight: .light, design: .rounded)
        .monospacedDigit()

    /// "Sleeping peacefully", "Connection lost". The one line that carries the screen.
    static let status = Font.system(.title, design: .rounded).weight(.medium)
    static let statusSmall = Font.system(.title3, design: .rounded).weight(.medium)

    /// What to do about it — the SPEC state table's instruction half.
    static let guidance = Font.system(.body)
    /// Battery, camera name, "watching 3h 12m".
    static let meta = Font.system(.footnote).weight(.medium)
    /// The diagnostics panel. Deliberately unbeautiful; it is evidence.
    static let evidence = Font.system(size: 11, design: .monospaced)
}

// MARK: - Space

enum Space {
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 16
    static let lg: CGFloat = 24
    static let xl: CGFloat = 40
    static let xxl: CGFloat = 64
}

// MARK: - Motion

/// One spring for everything that moves, and one continuous animation in the whole
/// app (the Pulse). If several things drift on their own, none of them mean anything —
/// and the Pulse's stillness has to be the only stillness worth noticing.
enum Motion {
    static let spring = Animation.spring(response: 0.42, dampingFraction: 0.78)
    /// Slow enough that a blip nobody saw doesn't flash the screen a new colour.
    static let stateFade = Animation.easeInOut(duration: 0.9)
    static let quick = Animation.easeOut(duration: 0.2)

    static func spring(reduceMotion: Bool) -> Animation {
        reduceMotion ? quick : spring
    }

    static func stateFade(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.25) : stateFade
    }
}
