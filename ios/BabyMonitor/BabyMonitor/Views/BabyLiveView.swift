//
//  BabyLiveView.swift
//  BabyMonitor
//
//  SPEC 5: publishing, with the "someone is watching" indicator. The indicator is the
//  same signal that keeps the camera publishing, so it cannot say "nobody is here"
//  while the camera is hot, or the reverse.
//
//  SPEC also: the screen auto-dims to near-black after 30s untouched — a nursery is
//  a dark room and this phone is in it — leaving a faint status dot; a tap brings
//  the screen back for another 30s.
//
//  Slice 11b put it on the Quiet Design system. The dim behaviour is untouched: it was
//  verified on device in slice 10 and it is the one thing on this screen that matters
//  after the first minute.
//  Imports SwiftUI only, never LiveKit.
//

import SwiftUI
import UIKit

struct BabyLiveView: View {
    @ObservedObject var session: BabySession
    /// Observed as well as the session: the local preview and the status dot both
    /// come from the transport, and neither moves the session's own state.
    @ObservedObject var transport: TransportService
    let footer: DiagnosticsFooter

    /// SPEC: 30s untouched dims, a tap reveals for 30s. View-local because it is
    /// a property of the screen, not of the session — nothing about monitoring
    /// changes when this phone dims, and nothing may.
    @State private var isDimmed = false
    @State private var lastTouchedAt = Date()

    private static let dimAfter: TimeInterval = 30

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()

            preview
                .ignoresSafeArea()

            // Same reason as the parent's Live screen: a sunlit cot is a near-white
            // rectangle, and white chrome disappears into it.
            VideoScrim()

            VStack(spacing: 0) {
                header
                Spacer()
                footer
                    .padding(.horizontal, Space.md)
                    .padding(.bottom, Space.sm)
            }

            if isDimmed { dimCover }
        }
        // Belt and braces on top of the root's forced dark — see ParentLiveView.
        .environment(\.colorScheme, .dark)
        // "Near-black" has to include iOS's own furniture: the clock, the
        // battery and the Wi-Fi bars are the brightest thing left on a dimmed
        // screen, and this phone is in a room with a sleeping baby in it.
        .statusBarHidden(isDimmed)
        .persistentSystemOverlays(isDimmed ? .hidden : .automatic)
        // Any touch anywhere counts as attention, including one that lands on a
        // control: the dim clock is about the room, not about this view's
        // buttons. Simultaneous so nothing is swallowed.
        .simultaneousGesture(TapGesture().onEnded { wake() })
        .task {
            // Its own clock rather than a timer restarted on every touch: one
            // loop, and the dim can never be left armed by a gesture that
            // ended somewhere the view never heard about.
            wake()
            while !Task.isCancelled {
                let idle = Date().timeIntervalSince(lastTouchedAt)
                if !isDimmed, idle >= Self.dimAfter { isDimmed = true }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func wake() {
        lastTouchedAt = Date()
        isDimmed = false
    }

    /// Near-black, not black: SPEC asks for a faint status dot, and a screen
    /// that goes completely dark is indistinguishable from a phone that died.
    /// The camera keeps running underneath — this is paint, nothing else.
    private var dimCover: some View {
        ZStack(alignment: .bottomTrailing) {
            Color.black.opacity(0.97)
                .ignoresSafeArea()

            Circle()
                .fill(dimDotColor)
                .frame(width: 7, height: 7)
                .opacity(0.5)
                .padding(Space.lg)
        }
        .contentShape(Rectangle())
        .onTapGesture { wake() }
        .accessibilityLabel("Screen dimmed. Double tap to show the status.")
    }

    /// The same colours as the status dot, so the dimmed screen still answers
    /// "is it working?" from across a dark room — mint publishing, peach
    /// reconnecting or hardware trouble, rose no server.
    private var dimDotColor: Color {
        if session.cameraHealth == .failed || session.micHealth == .failed { return Night.peach }
        return switch session.status {
        case .ok: Night.mint
        case .reconnecting: Night.peach
        case .noServer: Night.rose
        }
    }

    private var preview: some View {
        ZStack {
            if session.isVideoPaused {
                // The capturer is stopped, so the preview would be a frozen
                // frame — which reads as a broken camera, not a working ladder.
                explainer(
                    icon: "video.slash",
                    tone: .warn,
                    headline: "Video paused to protect audio",
                    detail: "Sound is still going out."
                )
            } else if session.cameraHealth == .failed {
                // Retrying is automatic and says so: nobody should feel invited
                // to fix this by tapping something in a room with a sleeping
                // baby in it. The one exception is a permission, which no
                // amount of retrying can grant.
                VStack(spacing: Space.md) {
                    explainer(
                        icon: "video.slash",
                        tone: .warn,
                        headline: CameraPermission.isDenied
                            ? "Camera access is off — sound only"
                            : "Camera stopped — restarting it",
                        detail: "The microphone is still live."
                    )

                    if CameraPermission.isDenied {
                        Button {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        } label: {
                            Text("Open Settings")
                                .font(NightType.meta)
                                .foregroundStyle(Night.onVideoInk)
                                .padding(.horizontal, Space.md)
                                .padding(.vertical, 10)
                                .background(.ultraThinMaterial, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else if let local = transport.localPreview {
                local
            } else {
                explainer(icon: "camera", tone: .resting,
                          headline: "Starting camera", detail: nil)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func explainer(icon: String,
                           tone: PulseTone,
                           headline: String,
                           detail: String?) -> some View
    {
        VStack(spacing: Space.lg) {
            Pulse(levels: transport.levels, tone: tone, isStill: false,
                  respondsToLevel: false, diameter: 168)
                .overlay {
                    Image(systemName: icon)
                        .font(.system(size: 30, weight: .medium))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(tone.tint)
                }

            VStack(spacing: Space.sm) {
                Text(headline)
                    .font(NightType.statusSmall)
                    .foregroundStyle(Night.onVideoInk)
                    .multilineTextAlignment(.center)

                if let detail {
                    Text(detail)
                        .font(NightType.meta)
                        .foregroundStyle(Night.onVideoDim)
                        .multilineTextAlignment(.center)
                }
            }
        }
        .padding(.horizontal, Space.xl)
    }

    private var header: some View {
        HStack(alignment: .top) {
            watchingIndicator
            Spacer()
            VStack(alignment: .trailing, spacing: Space.xs) {
                BabyStatusDot(status: session.status, isPublishing: transport.isPublishing)

                if let battery = session.battery {
                    Text(battery.description)
                        .font(NightType.meta)
                        .foregroundStyle(Night.onVideoDim)
                }

                // Read from the capture that is actually running, not from the
                // command that asked for it. "Low-light mode" is the honest
                // name — the phone has no infrared and this is not night vision
                // (decisions.md).
                Text(transport.isNightMode ? "Low-light · \(cameraName)" : cameraName)
                    .font(NightType.meta)
                    .foregroundStyle(transport.isNightMode ? Night.peach : Night.onVideoDim)

                // The mic is the product, so its failure gets words on this
                // screen too — the parent has already been told.
                if session.micHealth == .failed {
                    Label("Microphone not capturing", systemImage: "mic.slash.fill")
                        .font(NightType.meta)
                        .foregroundStyle(Night.rose)
                }
            }
        }
        .shadow(color: .black.opacity(0.6), radius: 4)
        .padding(.horizontal, Space.md)
        .padding(.top, Space.sm)
    }

    /// SPEC's trust feature. It reads off the same lease that keeps the camera
    /// publishing, so it cannot claim a viewer that isn't there — or miss one that is.
    private var watchingIndicator: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.sm) {
                Image(systemName: session.isWatched ? "eye.fill" : "eye.slash")
                    .font(.system(size: 15, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(session.isWatched ? Night.mint : Night.onVideoDim)
                Text(session.isWatched ? watchingLabel : "No one watching")
                    .font(NightType.meta)
                    .foregroundStyle(session.isWatched ? Night.mint : Night.onVideoDim)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay {
                Capsule().strokeBorder(
                    (session.isWatched ? Night.mint : Night.onVideoDim).opacity(0.25),
                    lineWidth: 0.5
                )
            }

            // Only ever shown for a watcher that vanished — an explicit Stop goes
            // straight to Standby. The wind-down made visible: a camera still on
            // with nobody watching is a promise about to be kept, not a bug.
            //
            // The lease-age readout that used to sit under this ("last heard 8s ago")
            // is gone: it is the mechanism, not the news, and this screen is in a room
            // with a sleeping baby in it. It survives in the diagnostics footer, which
            // is where a number that only means something to its author belongs.
            if !session.isWatched, let seconds = session.secondsUntilStandby {
                Text("Camera stops in \(seconds)s")
                    .font(NightType.meta)
                    .foregroundStyle(Night.onVideoDim)
                    .padding(.leading, Space.xs)
            }
        }
    }

    private var cameraName: String {
        transport.isUsingFrontCamera ? "Front camera" : "Rear camera"
    }

    private var watchingLabel: String {
        session.watcherCount > 1
            ? "\(session.watcherCount) devices watching"
            : "Someone is watching"
    }
}
