//
//  BabyStandbyView.swift
//  BabyMonitor
//
//  SPEC 4: "Ready — waiting for parent", battery, charging state. The camera is cold
//  here and the screen says so — a baby device showing a live preview with nobody
//  watching is exactly the privacy smell the unpublish rule exists to remove.
//
//  Slice 11b: on the Quiet Design system. The Pulse rests in lavender rather than mint,
//  which is the honest colour here — this phone is connected and ready, and it is
//  claiming nothing at all about a baby, because nothing is being captured.
//  Imports SwiftUI only, never LiveKit.
//

import SwiftUI

struct BabyStandbyView: View {
    @ObservedObject var session: BabySession
    /// Observed as well as the session: the status dot is derived from the
    /// connection, which changes without the session's own state moving.
    @ObservedObject var transport: TransportService
    let footer: DiagnosticsFooter
    /// Returns a message if it failed, `nil` if it went through — this screen is
    /// replaced by the pairing code on success.
    var onUnpair: () async -> String?
    /// SPEC's camera/mic check, reachable again from the calm screen. Moving
    /// the phone, or a lens that got covered overnight, is a thing you want to
    /// verify without unpairing to get the screen back.
    var onCheckCameraAndMic: () -> Void
    /// The escape hatches that used to live in the diagnostics footer, which is now
    /// hidden by default — including the way back to this phone's pairing code.
    var maintenance: MaintenanceActions?

    @State private var isShowingSettings = false
    /// iOS's single-app lock. This screen is where the triple-click happens —
    /// it is the one the nursery phone rests on — so it is also the only place
    /// that can honestly say whether it took.
    @State private var isGuidedAccessOn = GuidedAccess.isOn

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                BabyStatusDot(status: session.status, isPublishing: false)
                Spacer()
                SettingsButton { isShowingSettings = true }
            }
            .padding(.horizontal, Space.md)
            .padding(.vertical, Space.sm)

            Spacer()

            VStack(spacing: Space.lg) {
                Pulse(levels: transport.levels,
                      tone: tone,
                      isStill: session.status == .noServer,
                      respondsToLevel: false,
                      diameter: 210)
                    .overlay {
                        Image(systemName: "moon.zzz.fill")
                            .font(.system(size: 40, weight: .light))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(tone.tint)
                    }

                VStack(spacing: Space.sm) {
                    Text("Waiting for the parent device")
                        .font(NightType.status)
                        .multilineTextAlignment(.center)

                    Text("The camera and microphone stay off until monitoring starts.")
                        .font(NightType.guidance)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(Night.inkDim)
                        .padding(.horizontal, Space.xl)
                }
            }

            Spacer()

            VStack(spacing: Space.md) {
                // "This device" because this screen is on the phone whose battery it is —
                // and because the parent's copy calls this same phone the baby device,
                // so neither side ever has to guess which battery it is looking at.
                Label("This device \(session.battery?.description ?? "—")",
                      systemImage: batteryIcon)
                    .font(NightType.meta)
                    .foregroundStyle(Night.inkFaint)
                    .opacity(session.battery == nil ? 0 : 1)

                // One line, at the weight of the battery readout, because for
                // months at a time this says "still protected" and nothing else.
                // Both states are one line, so it can flip without moving the
                // button under it.
                Label(isGuidedAccessOn
                    ? "Locked to this app"
                    : "Triple-click the side button to lock this app",
                    systemImage: isGuidedAccessOn ? "lock.fill" : "lock.open")
                    .font(NightType.meta)
                    .foregroundStyle(isGuidedAccessOn ? Night.mint : Night.inkFaint)

                Button(action: onCheckCameraAndMic) {
                    Label("Check camera & microphone", systemImage: "camera.viewfinder")
                        .font(NightType.meta)
                        .foregroundStyle(Night.ink)
                        .padding(.horizontal, Space.md)
                        .padding(.vertical, 12)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(Night.lavender.opacity(0.25), lineWidth: 1))
                }
                .buttonStyle(.plain)

                footer
            }
            .padding(Space.md)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Night.ground)
        .onReceive(NotificationCenter.default.publisher(for: GuidedAccess.statusDidChange)) { _ in
            isGuidedAccessOn = GuidedAccess.isOn
        }
        .sheet(isPresented: $isShowingSettings) {
            SettingsView(role: .baby, onUnpair: onUnpair, maintenance: maintenance)
        }
    }

    private var tone: PulseTone {
        switch session.status {
        case .ok: .resting
        case .reconnecting: .warn
        case .noServer: .alarm
        }
    }

    private var batteryIcon: String {
        guard let battery = session.battery else { return "battery.50" }
        if battery.isCharging { return "battery.100.bolt" }
        return switch battery.percent {
        case ..<15: "battery.0"
        case ..<40: "battery.25"
        case ..<70: "battery.50"
        default: "battery.100"
        }
    }
}
