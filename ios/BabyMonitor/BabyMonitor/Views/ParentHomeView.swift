//
//  ParentHomeView.swift
//  BabyMonitor
//
//  SPEC 3: joined to the room, unsubscribed. Live presence and battery from the
//  nursery phone, no media, and one primary action. Start monitoring is the required
//  tap — this screen never starts a session on its own.
//
//  The full Baby-offline / Service-unreachable treatments are the slice-4 state
//  machine; what shows here is presence, which is all Home can honestly know yet.
//
//  Slice 11a: presence became the Pulse rather than a sentence. It is deliberately
//  `respondsToLevel: false` here — Home is unsubscribed, so there is no audio arriving,
//  and a ring reacting to silence it isn't even receiving would be theatre.
//  Imports SwiftUI only, never LiveKit.
//

import SwiftUI

struct ParentHomeView: View {
    @ObservedObject var session: ParentSession
    /// Observed as well as the session: presence lives on the transport's participant
    /// list, and the baby arriving or leaving moves nothing on the session itself.
    @ObservedObject var transport: TransportService
    let footer: DiagnosticsFooter
    /// Returns a message if it failed, `nil` if it went through — this screen is
    /// replaced by the empty state on success.
    var onUnpair: () async -> String?
    /// The escape hatches that used to live in the diagnostics footer, which is now
    /// hidden by default. Settings is where they are reachable from.
    var maintenance: MaintenanceActions?

    @State private var isShowingSettings = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                SettingsButton { isShowingSettings = true }
            }
            .padding(.horizontal, Space.sm)

            Spacer()

            VStack(spacing: Space.lg) {
                Pulse(levels: transport.levels,
                      tone: session.isBabyPresent ? .healthy : .warn,
                      isStill: !session.isBabyPresent,
                      respondsToLevel: false,
                      diameter: 210)

                VStack(spacing: Space.sm) {
                    Text(headline)
                        .font(NightType.status)
                        .multilineTextAlignment(.center)

                    Text(detail)
                        .font(NightType.guidance)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(Night.inkDim)
                        .padding(.horizontal, Space.xl)
                }

                // Says whose battery it is. The parent's own is in the status bar just
                // above, and an unlabelled percentage between the two is a coin toss.
                Label("Baby device \(battery?.description ?? "—")",
                      systemImage: battery?.isCharging == true ? "battery.100.bolt" : "battery.50")
                    .font(NightType.meta)
                    .foregroundStyle(Night.inkFaint)
                    .opacity(battery == nil ? 0 : 1)
            }

            Spacer()

            VStack(spacing: Space.md) {
                // A slide rather than a tap: starting a night's monitoring is the most
                // consequential deliberate act in the app, and the track carries its own
                // instruction — which is why this is the one control that keeps words.
                // The commit lands as a haptic, because the screen changes a beat later
                // and the hand should know first.
                SlideAction(
                    systemName: "play.fill",
                    verb: "start",
                    height: 80,
                    isEnabled: !session.isStarting
                ) {
                    Task { await session.startMonitoring() }
                }
                // Chunky rather than long: a track stretched edge to edge reads like a
                // 2012 lock screen. Narrower and taller is the same gesture with a
                // better silhouette, and it puts the knob within one thumb's arc.
                .frame(maxWidth: 280)

                // Deliberately not disabled while the baby is away: SPEC's
                // Connecting → Baby offline path starts with this gesture, and a
                // control that can't be used would make that state unreachable.
                //
                // The space is reserved whether or not the sentence is there: text that
                // appears and disappears shoves everything around it, and the slide
                // moving under a thumb that is already reaching for it is worse than a
                // little empty room.
                Text("You can start now — it will connect when the baby device is back.")
                    .font(NightType.meta)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Night.inkFaint)
                    .padding(.horizontal, Space.lg)
                    .frame(height: 34)
                    .opacity(session.isBabyPresent ? 0 : 1)

                footer
            }
            .padding(Space.md)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Night.ground)
        .sheet(isPresented: $isShowingSettings) {
            SettingsView(role: .parent, onUnpair: onUnpair, maintenance: maintenance)
        }
    }

    private var battery: BatteryReading? { session.babyBattery }

    private var headline: String {
        session.isBabyPresent ? "Ready" : "Baby device is offline"
    }

    /// "Baby device", never "nursery phone". SPEC's state table says "Baby device is
    /// offline — check it's plugged in", and that copy is a test contract; two names for
    /// one phone is how a parent ends up wondering whether they are two things.
    private var detail: String {
        session.isBabyPresent
            ? "Nothing is being watched or recorded until you start."
            : "Check it's plugged in and the app is open on the baby device."
    }
}
