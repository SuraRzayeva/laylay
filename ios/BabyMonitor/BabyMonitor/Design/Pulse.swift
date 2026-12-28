//
//  Pulse.swift
//  BabyMonitor
//
//  Slice 11a. The hero, and the only continuous animation in the app.
//
//  It carries the state ladder without words: it breathes slowly when all is well,
//  swells on real sound arriving from the nursery, warms as the link degrades — and
//  goes **completely still** when nothing is arriving. Because nothing else in this app
//  moves on its own, a stopped Pulse can only mean one thing. Stillness is the failure
//  state (decisions.md, "Quiet Design").
//
//  It is honest by construction rather than by promise: the breath is decoration, but
//  the *swell* is the same played-out PCM level the transport meters and the *stillness*
//  is the same absence of bytes the state machine reads. It cannot show a baby sleeping
//  peacefully while the connection is dead.
//
//  Built from animatable SwiftUI shapes rather than a Canvas redrawn per frame: the
//  breath is one repeating Core Animation, which costs the CPU essentially nothing on a
//  phone that has to survive a whole night, and colour transitions cross-fade for free.
//

import Combine
import SwiftUI

enum PulseTone: Equatable {
    /// Nothing to report yet — Home before a session, Connecting. Lavender: the app
    /// is here and ready, but it is not claiming anything about the baby.
    case resting
    /// Connected, audio arriving.
    case healthy
    /// Degraded, reduced video, a camera problem — still breathing, because audio is
    /// still arriving and that is the whole point of the ladder.
    case warn
    /// Interrupted, offline, mic failed. Paired with `isStill`.
    case alarm

    var tint: Color {
        switch self {
        case .resting: Night.lavender
        case .healthy: Night.mint
        case .warn: Night.peach
        case .alarm: Night.rose
        }
    }
}

struct Pulse: View {
    /// Observed here rather than by the parent view so that a level arriving ten times
    /// a second redraws one ring and nothing else on the screen.
    @ObservedObject var levels: AudioLevels

    var tone: PulseTone
    /// Nothing is arriving. The ring stops dead, thins and dims.
    var isStill: Bool
    /// Home is joined but unsubscribed — there is no audio to respond to, and a ring
    /// reacting to silence it isn't even receiving would be theatre.
    var respondsToLevel: Bool = true
    var diameter: CGFloat = 168

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isBreathingOut = false

    /// SPEC's sleeping-baby cadence, slowed: a 4s round trip reads as calm rather than
    /// as a progress indicator.
    private static let breathPeriod: Double = 2.0

    private var isAnimating: Bool { !isStill && !reduceMotion }

    private var breathScale: CGFloat {
        guard isAnimating else { return 1 }
        return isBreathingOut ? 1.055 : 0.955
    }

    /// Immediate, not smoothed into the breath: a cry should show up as a jump, and the
    /// two motions layered read as "breathing, and something just happened".
    private var levelScale: CGFloat {
        guard respondsToLevel, !isStill else { return 1 }
        return 1 + CGFloat(min(max(levels.value, 0), 1)) * 0.16
    }

    private var levelGlow: Double {
        guard respondsToLevel, !isStill else { return 0 }
        return Double(min(max(levels.value, 0), 1)) * 0.22
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            tone.tint.opacity((isStill ? 0.12 : 0.26) + levelGlow),
                            tone.tint.opacity(0.06),
                            tone.tint.opacity(0)
                        ],
                        center: .center,
                        startRadius: diameter * 0.08,
                        endRadius: diameter * 0.62
                    )
                )

            Circle()
                .strokeBorder(tone.tint.opacity(isStill ? 0.34 : 0.52), lineWidth: isStill ? 1 : 2)
                .frame(width: diameter * 0.74, height: diameter * 0.74)

            Circle()
                .strokeBorder(tone.tint.opacity(isStill ? 0.08 : 0.15), lineWidth: 1)
                .frame(width: diameter * 0.53, height: diameter * 0.53)
        }
        .frame(width: diameter, height: diameter)
        // Inner: responds to sound instantly.
        .scaleEffect(levelScale)
        .animation(.easeOut(duration: 0.14), value: levelScale)
        // Outer: the slow breath. Composes multiplicatively with the level.
        .scaleEffect(breathScale)
        .animation(breathAnimation, value: isBreathingOut)
        .animation(Motion.stateFade(reduceMotion: reduceMotion), value: tone)
        .animation(Motion.stateFade(reduceMotion: reduceMotion), value: isStill)
        .onAppear { if isAnimating { isBreathingOut = true } }
        .onChange(of: isStill) { still in
            // Settle back to rest when it stops, so "still" is a definite size rather
            // than wherever the breath happened to be when the bytes stopped.
            isBreathingOut = still ? false : !reduceMotion
        }
        .accessibilityElement()
        .accessibilityLabel("Nursery")
        .accessibilityValue(accessibilityValue)
    }

    private var breathAnimation: Animation? {
        guard isAnimating else { return Motion.stateFade(reduceMotion: reduceMotion) }
        return .easeInOut(duration: Self.breathPeriod).repeatForever(autoreverses: true)
    }

    /// Reduce Motion removes the breath, so the state has to survive in words for
    /// anyone who never sees it move.
    private var accessibilityValue: String {
        if isStill { return "No sound arriving" }
        return switch tone {
        case .resting: "Ready"
        case .healthy: "Connected, sound arriving"
        case .warn: "Connected with reduced quality"
        case .alarm: "Attention needed"
        }
    }
}

/// The last few seconds of sound from the baby device, as a mirrored waveform flowing
/// right to left.
///
/// The Pulse answers "is this working"; this answers "what just happened" — and the
/// memory is the point rather than the decoration. A row of bars showing the present
/// instant can only be read by staring at it. A trace with a few seconds of history lets
/// a parent glance once and see that the room settled again after a noise. Besides the
/// "no loud sounds for" line, it is the only thing on this screen that remembers
/// anything.
struct LevelTrace: View {
    @ObservedObject var levels: AudioLevels
    /// Neutral rather than lavender or a state colour, deliberately: lavender means
    /// "touch me" and the pastels mean a condition. This is a readout, so the shape
    /// carries the interest and the hue stays out of the argument.
    var tint: Color = Night.onVideoInk
    var isUnavailable = false

    @StateObject private var history = LevelHistory()

    /// ~3.5s across the width. Long enough to show a cry tailing off, short enough that
    /// the right-hand edge is still obviously "now".
    private static let sampleHz: Double = 15

    var body: some View {
        Canvas(rendersAsynchronously: false) { context, size in
            draw(in: &context, size: size)
        }
        .frame(height: 36)
        // The scrim does most of the work against a bright nursery; this keeps the wave
        // readable on the very brightest frame.
        .shadow(color: .black.opacity(0.6), radius: 3, y: 1)
        .task {
            while !Task.isCancelled {
                history.append(isUnavailable ? 0 : levels.value)
                try? await Task.sleep(nanoseconds: UInt64(1_000_000_000 / Self.sampleHz))
            }
        }
        .accessibilityLabel("Sound from the baby device")
        .accessibilityValue(isUnavailable
            ? "Unavailable during a call"
            : "\(Int(levels.value * 100)) percent")
    }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let samples = history.samples
        guard samples.count > 1, size.width > 0 else { return }

        let mid = size.height / 2
        let half = size.height / 2 - 1
        let step = size.width / CGFloat(samples.count - 1)

        // A hairline through the middle, so a silent stream reads as a quiet room
        // rather than as a component that failed to draw.
        var centre = Path()
        centre.move(to: CGPoint(x: 0, y: mid))
        centre.addLine(to: CGPoint(x: size.width, y: mid))
        context.stroke(centre, with: .color(tint.opacity(0.18)), lineWidth: 0.75)

        guard !isUnavailable else { return }

        // A floor so speech never renders as nothing, and a curve that gives quiet
        // sounds visible room — amplitude is logarithmic to the ear.
        func amplitude(_ index: Int) -> CGFloat {
            let value = min(max(samples[index], 0), 1)
            return (0.04 + pow(value, 0.75) * 0.96) * half
        }

        func point(_ index: Int, top: Bool) -> CGPoint {
            let amp = amplitude(index)
            return CGPoint(x: CGFloat(index) * step, y: top ? mid - amp : mid + amp)
        }

        // One closed, mirrored envelope, smoothed through the midpoints between
        // samples. Quadratic curves rather than straight segments: a sleeping baby's
        // room is not a square wave, and the softness is what stops this reading as a
        // chart.
        var wave = Path()
        wave.move(to: point(0, top: true))
        for index in 1 ..< samples.count {
            let previous = point(index - 1, top: true)
            let current = point(index, top: true)
            wave.addQuadCurve(
                to: CGPoint(x: (previous.x + current.x) / 2, y: (previous.y + current.y) / 2),
                control: previous
            )
        }
        wave.addLine(to: point(samples.count - 1, top: false))
        for index in stride(from: samples.count - 1, to: 0, by: -1) {
            let previous = point(index, top: false)
            let current = point(index - 1, top: false)
            wave.addQuadCurve(
                to: CGPoint(x: (previous.x + current.x) / 2, y: (previous.y + current.y) / 2),
                control: previous
            )
        }
        wave.closeSubpath()

        // Older sound fades to the left, so the trace reads as flowing rather than as a
        // static shape, and "now" is unmistakably the bright right-hand edge.
        context.fill(
            wave,
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: tint.opacity(0.05), location: 0),
                    .init(color: tint.opacity(0.32), location: 0.55),
                    .init(color: tint.opacity(0.85), location: 1),
                ]),
                startPoint: .zero,
                endPoint: CGPoint(x: size.width, y: 0)
            )
        )

        // A bright cap on the newest sample, so the eye lands on the present without
        // having to work out which end is which.
        let now = amplitude(samples.count - 1)
        var cap = Path()
        cap.move(to: CGPoint(x: size.width - 1, y: mid - now))
        cap.addLine(to: CGPoint(x: size.width - 1, y: mid + now))
        context.stroke(cap, with: .color(tint.opacity(0.95)),
                       style: StrokeStyle(lineWidth: 2, lineCap: .round))
    }
}

/// A short ring buffer of recent levels, on its own clock.
///
/// Its own timer rather than reacting to the level publishing: a genuinely silent room
/// publishes the same value over and over, and a trace that froze whenever nothing
/// changed would be a second kind of stillness on a screen where stillness already means
/// the connection died.
@MainActor
private final class LevelHistory: ObservableObject {
    @Published private(set) var samples: [CGFloat]

    init(capacity: Int = 52) {
        samples = Array(repeating: 0, count: capacity)
    }

    func append(_ value: Float) {
        samples.removeFirst()
        samples.append(CGFloat(min(max(value, 0), 1)))
    }
}
