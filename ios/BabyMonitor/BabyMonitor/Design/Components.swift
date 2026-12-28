//
//  Components.swift
//  BabyMonitor
//
//  Slice 11a. One implementation of each piece of chrome, replacing the hand-rolled
//  `.black.opacity(0.55)` capsules that had accumulated across four view files at three
//  different corner radii.
//
//  Nothing here is a rigid box. Surfaces are blurred material and capsules, because the
//  screen behind them is usually a moving picture and a hard-edged card over video reads
//  as a dialog — which is exactly the wrong register for "everything is fine".
//

import SwiftUI

// MARK: - Hold circle

/// The app's one gesture for "I mean this": tap for the reversible thing, hold for the
/// committing one. Used by the alarm (tap = silence 5 min, hold = stop for this outage)
/// and by Stop monitoring (hold = end the session).
///
/// It replaced two separate affordances on the alarm screen — a screen-wide tap nobody
/// could see, and a small "Hold to stop alarm" pill. The screen-wide tap was
/// simultaneously undiscoverable *and* a footgun: a thumb landing anywhere while picking
/// the phone up bought five silent minutes. At ~200pt this is still aim-free in the dark,
/// which was the reason the whole screen was the target, while requiring actual intent.
///
/// The filling ring and its haptic ticks exist because the old 3-second hold gave no
/// feedback at all, so there was no way to tell it was registering (slice-5 backlog).
struct HoldCircle<Label: View>: View {
    var diameter: CGFloat = 200
    var tint: Color
    var holdDuration: Double = 3
    /// `false` draws only the progress ring, letting the label supply its own body.
    /// The outage screen uses this so the still Pulse *is* the button — two stacked
    /// circles competing for the same spot was the first version, and it read as two
    /// unrelated things.
    var showsBackground = true
    /// Optional: Stop monitoring has no tap action — only the hold commits.
    var onTap: (() -> Void)?
    var onHoldComplete: () -> Void
    @ViewBuilder var label: () -> Label

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPressing = false
    @State private var progress: Double = 0
    @State private var didComplete = false

    private static var tickInterval: Double { 0.35 }

    var body: some View {
        ZStack {
            if showsBackground {
                Circle().fill(tint.opacity(0.13))
                Circle().strokeBorder(tint.opacity(0.30), lineWidth: 1.5)
            }

            label()

            Circle()
                .trim(from: 0, to: progress)
                .stroke(tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .padding(1.5)
                .rotationEffect(.degrees(-90))
        }
        .frame(width: diameter, height: diameter)
        .contentShape(Circle())
        .scaleEffect(isPressing ? 0.97 : 1)
        .animation(Motion.spring(reduceMotion: reduceMotion), value: isPressing)
        // A zero-distance drag rather than a long-press: the press has to register on
        // contact, not after iOS decides it was deliberate. Same reasoning as talk-back.
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !isPressing else { return }
                    Haptics.prepare()
                    isPressing = true
                }
                .onEnded { _ in
                    isPressing = false
                    let completed = didComplete
                    withAnimation(Motion.quick) { progress = 0 }
                    // A release before the ring fills is a tap — including a long one.
                    // Forgiving on purpose: half asleep, "I pressed the thing" should do
                    // the reversible thing rather than nothing.
                    if !completed { onTap?() }
                }
        )
        // `.task(id:)` rather than a Task we hold: releasing flips the id, which cancels
        // the fill for us. A hold that could be left running by a gesture ending
        // somewhere the view never heard about is exactly the bug class to avoid here.
        .task(id: isPressing) {
            guard isPressing else { return }
            didComplete = false
            Haptics.holdTick()

            let step = 0.04
            var elapsed = 0.0
            var nextTick = Self.tickInterval

            while !Task.isCancelled, elapsed < holdDuration {
                try? await Task.sleep(nanoseconds: UInt64(step * 1_000_000_000))
                if Task.isCancelled { return }
                elapsed += step
                progress = min(1, elapsed / holdDuration)
                if elapsed >= nextTick {
                    nextTick += Self.tickInterval
                    Haptics.holdTick()
                }
            }

            didComplete = true
            Haptics.holdComplete()
            onHoldComplete()
        }
    }
}

// MARK: - Video legibility

/// Chrome over live video has no idea what is behind it, and a nursery in daylight is a
/// bright, near-white rectangle — which made white glyphs, white meter bars and a white
/// clock disappear entirely (found on device). Rather than boxing every control, the
/// video gets a soft scrim at the two edges where chrome lives.
///
/// Non-interactive, so pinch, pan and double-tap-to-reset still reach the picture.
struct VideoScrim: View {
    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [.black.opacity(0.55), .black.opacity(0.18), .clear],
                startPoint: .top, endPoint: .bottom
            )
            .frame(height: 210)

            Spacer(minLength: 0)

            LinearGradient(
                colors: [.clear, .black.opacity(0.35), .black.opacity(0.72)],
                startPoint: .top, endPoint: .bottom
            )
            .frame(height: 300)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

// MARK: - Glyph button

/// An icon-only control. The `label` is not optional and is not decoration — once the
/// visible caption is gone, this is the only name the control has, for VoiceOver and for
/// anyone reading the code.
///
/// It carries its own dark disc as well as sitting on the scrim: belt and braces, because
/// a control that vanishes against a bright cot is not a control.
struct GlyphButton: View {
    let systemName: String
    let label: String
    var tint: Color = Night.onVideoInk
    var activeTint: Color = Night.lavender
    var isOn = false
    var size: CGFloat = 21
    var isEnabled = true
    /// Short caption under the glyph. Shown briefly when a screen's controls first
    /// appear and then retired — icons alone are unreadable until you have been told
    /// once, and a caption that never goes away is just a label.
    var showsCaption = false
    var action: () -> Void

    var body: some View {
        VStack(spacing: 5) {
            Button {
                Haptics.toggle()
                action()
            } label: {
                ZStack {
                    Circle().fill(.ultraThinMaterial)
                    Circle().fill(.black.opacity(0.28))
                    Circle().strokeBorder(.white.opacity(0.10), lineWidth: 0.5)
                    Image(systemName: systemName)
                        .font(.system(size: size, weight: .medium))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(isOn ? activeTint : tint)
                }
                .frame(width: 46, height: 46)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!isEnabled)

            // Always laid out, never conditionally inserted: a caption that appears and
            // vanishes would shove the whole control row around it.
            Text(label)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(Night.onVideoDim)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(height: 11)
                .opacity(showsCaption ? 1 : 0)
        }
        .opacity(isEnabled ? 1 : 0.35)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : [.isButton])
        .accessibilityAction { if isEnabled { action() } }
    }
}

/// What just happened, said once and then gone.
///
/// Icon-only controls are unambiguous *after* you have pressed them once, and confusing
/// before. This is the "after": press mute and the screen tells you the stream is muted,
/// so the glyph acquires a meaning by being used rather than by carrying a permanent
/// label. It also covers the case a caption cannot — a control whose two states look
/// similar in the dark.
struct ActionFlash: View {
    let text: String?

    var body: some View {
        Group {
            if let text {
                Text(text)
                    .font(NightType.meta)
                    .foregroundStyle(Night.onVideoInk)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }
        }
        // Reserved height so appearing and disappearing never moves the controls.
        .frame(height: 30)
        .accessibilityHidden(true)
    }
}

// MARK: - Slide action

/// Slide to commit. Used for the two actions that begin and end a night's monitoring.
///
/// It replaced a hold-to-confirm circle, which failed on device for a reason worth
/// recording: **the finger covers the thing giving the feedback.** A 52pt circle with a
/// progress ring around it is entirely hidden under a thumb, so there was no way to see
/// that the hold was registering, and nothing to suggest holding was required in the
/// first place. A slide moves the evidence out from under the hand — the track fills
/// beside the knob — and it announces what it wants without a sentence of instructions.
struct SlideAction: View {
    let systemName: String
    /// "start" / "end". The three states of copy are built from it so they can't drift
    /// apart, and so the control teaches while it is being used.
    let verb: String
    var tint: Color = Night.lavender
    var height: CGFloat = 68
    var isEnabled = true
    var onCommit: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var offset: CGFloat = 0
    @State private var isDragging = false
    @State private var isArmed = false
    @State private var isHinting = false

    /// Past this much of the track, releasing commits. High enough that a brush of the
    /// thumb cannot start or end a session, low enough not to need a full stretch.
    private static let commitFraction: CGFloat = 0.75

    private var knob: CGFloat { height - 12 }

    var body: some View {
        GeometryReader { geometry in
            let travel = max(1, geometry.size.width - knob - 12)
            let progress = offset / travel

            ZStack(alignment: .leading) {
                Capsule().fill(.ultraThinMaterial)
                Capsule().fill(.black.opacity(0.25))
                Capsule().strokeBorder(tint.opacity(isArmed ? 0.55 : 0.25), lineWidth: 1)

                Capsule()
                    .fill(tint.opacity(isArmed ? 0.30 : 0.20))
                    .frame(width: offset + knob + 12)

                // Arrows *then* words, both left-aligned in the space the knob starts
                // from. They used to be a centred label and a separately-offset row of
                // chevrons, which meant the text sat on top of the arrows — the whole
                // point of which is to be seen.
                HStack(spacing: 9) {
                    chevrons
                    Text(label)
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(Night.onVideoInk)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                }
                .padding(.leading, knob + 18)
                .padding(.trailing, Space.sm)
                // Fades only as the knob actually reaches the words, so "Keep sliding"
                // is readable for most of the travel.
                .opacity(1 - Double(min(1, max(0, progress - 0.25) * 2.2)))

                knobView
                    .offset(x: offset + 6)
                    .gesture(gesture(travel: travel))
            }
        }
        .frame(height: height)
        .opacity(isEnabled ? 1 : 0.45)
        .onAppear { isHinting = !reduceMotion }
        // A drag is invisible to VoiceOver, so the whole thing is exposed as a button.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Slide to \(verb)")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { if isEnabled { onCommit() } }
    }

    /// Three states, so the control explains itself while it is being used rather than
    /// only before: what to do, that it is working, and that it is ready to let go.
    private var label: String {
        if isArmed { return "Release to \(verb)" }
        if isDragging { return "Keep sliding" }
        return "Slide to \(verb)"
    }

    private var knobView: some View {
        ZStack {
            Circle().fill(tint)
            // The knob is under the thumb, so it says "armed" with a shape rather than
            // with text: past the threshold it becomes a tick, and a haptic fires at the
            // moment it crosses. You feel it arm before you can look at it.
            Image(systemName: isArmed ? "checkmark" : systemName)
                .font(.system(size: knob * 0.40, weight: .semibold))
                .foregroundStyle(Night.ground)
        }
        .frame(width: knob, height: knob)
        .shadow(color: tint.opacity(isDragging ? 0.55 : 0.30), radius: isDragging ? 18 : 10)
        .scaleEffect(isDragging ? 1.04 : 1)
        .animation(Motion.spring(reduceMotion: reduceMotion), value: isDragging)
        .animation(Motion.spring(reduceMotion: reduceMotion), value: isArmed)
    }

    /// The one piece of ambient motion outside the Pulse, and it says which way to go.
    private var chevrons: some View {
        HStack(spacing: 3) {
            ForEach(0 ..< 3, id: \.self) { index in
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(tint.opacity(isHinting ? 0.25 : 0.75))
                    .animation(
                        reduceMotion
                            ? nil
                            : .easeInOut(duration: 0.9)
                                .repeatForever(autoreverses: true)
                                .delay(Double(index) * 0.14),
                        value: isHinting
                    )
            }
        }
    }

    private func gesture(travel: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard isEnabled else { return }
                if !isDragging {
                    isDragging = true
                    Haptics.prepare()
                    Haptics.talkStart()
                }
                offset = min(max(0, value.translation.width), travel)

                let armed = offset >= travel * Self.commitFraction
                if armed != isArmed {
                    isArmed = armed
                    // Only on the way in: a tick every time you wobble across the line
                    // would be noise rather than information.
                    if armed { Haptics.holdTick() }
                }
            }
            .onEnded { _ in
                guard isEnabled else { return }
                isDragging = false

                guard offset >= travel * Self.commitFraction else {
                    isArmed = false
                    withAnimation(Motion.spring(reduceMotion: reduceMotion)) { offset = 0 }
                    return
                }

                withAnimation(Motion.spring(reduceMotion: reduceMotion)) { offset = travel }
                Haptics.committed()
                onCommit()

                // Springs back if the screen it belongs to is still here a moment later —
                // usually it isn't, because committing changes the screen.
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 700_000_000)
                    isArmed = false
                    withAnimation(Motion.spring(reduceMotion: reduceMotion)) { offset = 0 }
                }
            }
    }
}

// MARK: - Floating pill

/// What a banner became. Floats over whatever is behind it on blurred material, sized to
/// its content rather than stretched edge to edge — a full-width bar reads as a system
/// error, and most of these are not errors.
struct NightPill: View {
    let text: String
    let systemName: String
    var tint: Color = Night.onVideoInk
    var action: (() -> Void)?

    var body: some View {
        let content = HStack(spacing: Space.sm) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
            Text(text)
                .font(NightType.meta)
                .fixedSize(horizontal: false, vertical: true)
            if action != nil {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .opacity(0.6)
            }
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(tint.opacity(0.18), lineWidth: 0.5))

        if let action {
            Button(action: action) { content }
                .buttonStyle(.plain)
        } else {
            content
        }
    }
}

/// The count of pills the queue withheld. Bounded honesty: the screen never stacks more
/// than two, and it never silently swallows the rest either.
struct NightPillOverflow: View {
    let count: Int

    var body: some View {
        Text("+\(count)")
            .font(NightType.meta.monospacedDigit())
            .foregroundStyle(Night.onVideoDim)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(.ultraThinMaterial, in: Capsule())
            .accessibilityLabel("\(count) more notices")
    }
}

// MARK: - Primary circular action

/// Start monitoring, and talk-back. The one filled, saturated thing on its screen.
struct PrimaryCircle: View {
    let systemName: String
    let label: String
    var diameter: CGFloat = 76
    var tint: Color = Night.lavender
    var isActive = false
    var isEnabled = true
    var action: (() -> Void)?

    var body: some View {
        ZStack {
            Circle().fill(isActive ? tint : tint.opacity(0.92))
            Image(systemName: systemName)
                .font(.system(size: diameter * 0.36, weight: .semibold))
                .foregroundStyle(Night.ground)
        }
        .frame(width: diameter, height: diameter)
        .shadow(color: tint.opacity(isActive ? 0.5 : 0.25), radius: isActive ? 22 : 12)
        .opacity(isEnabled ? 1 : 0.4)
        .contentShape(Circle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isButton)
        .onTapGesture { if isEnabled { action?() } }
    }
}

// MARK: - Formatting

enum NightFormat {
    /// m:ss under an hour, h:mm:ss over — the outage clock and the session clock read
    /// the same way, so a glance doesn't have to work out which one it is looking at.
    static func clock(_ seconds: Int) -> String {
        let s = max(0, seconds)
        return s < 3600
            ? String(format: "%d:%02d", s / 60, s % 60)
            : String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
    }

    /// "3h 12m" / "41m" / "less than a minute" — for durations a parent reads as prose
    /// rather than watches tick.
    static func spoken(_ interval: TimeInterval) -> String {
        let minutes = Int(max(0, interval) / 60)
        if minutes < 1 { return "less than a minute" }
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
    }
}
