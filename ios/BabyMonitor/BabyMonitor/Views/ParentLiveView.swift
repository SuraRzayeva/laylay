//
//  ParentLiveView.swift
//  BabyMonitor
//
//  SPEC 4: full-bleed video with the Pulse over it, and the slice-4 state machine
//  deciding what the screen says. Every treatment here renders a state the machine
//  declared — no view invents a connection judgement of its own.
//
//  Slice 11a rebuilt the presentation and three interactions. What did *not* change is
//  the important part: the stage's branch on `connection.state`, the outage copy (it is
//  SPEC's test contract), the talk-back gesture, the zoom/pan maths, and the scene-phase
//  guard that closes the mic. `silence()`, `stopForOutage()` and `stopMonitoring()` are
//  called with identical semantics — only what triggers them moved.
//
//  Imports SwiftUI only, never LiveKit.
//

import SwiftUI
import UIKit

struct ParentLiveView: View {
    @ObservedObject var session: ParentSession
    /// Observed as well as the session: the video arrives on the transport, and the
    /// session's phase doesn't move when it does.
    @ObservedObject var transport: TransportService
    /// The slice-4 machine's output. Its own object so a state change redraws
    /// this screen without the transport's 2Hz readouts being involved.
    @ObservedObject var connection: ConnectionMonitor
    /// The alarm's phase — what the hold circle renders from.
    @ObservedObject var alarm: AlarmController
    let footer: DiagnosticsFooter

    /// SPEC: pinch-to-zoom is *local* — the stream is unchanged, so zooming in
    /// softens the picture rather than revealing anything. Committed scale, plus
    /// the in-flight pinch multiplier.
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    /// Where the zoomed picture is looking. A zoom you can't move only ever
    /// shows the middle of the cot, which is the half of the feature that
    /// isn't useful — the baby is usually not in the middle of the frame.
    @State private var pan: CGSize = .zero
    @GestureState private var drag: CGSize = .zero

    /// The talk-back button is down. View-local because it is a property of the
    /// finger, not of the session — and it must clear even if the gesture ends
    /// somewhere the session never hears about.
    @State private var isHoldingTalkBack = false

    /// Slice 11a: the utility controls retire after 20s untouched, leaving video, the
    /// Pulse, talk-back and Stop. Same language as the nursery screen's auto-dim, which
    /// already shipped. Its own clock rather than a timer restarted on every touch, for
    /// the same reason as there: one loop, and it can never be left armed by a gesture
    /// that ended somewhere this view never heard about.
    @State private var areControlsVisible = true
    @State private var lastTouchedAt = Date()

    /// Captions under the glyphs, for the first few seconds of a session only. Icons are
    /// unreadable until you've been told once and redundant afterwards, so they are told
    /// once. Reserved space either way, so retiring them moves nothing.
    @State private var showsControlCaptions = true

    /// What just happened, shown for a moment after a control is used. The other half of
    /// the same problem: a caption says what a button *is*, this says what it *did*.
    @State private var flashText: String?
    @State private var flashToken = 0

    /// A button still held when iOS takes the app away never gets its release —
    /// and a talk-back that outlives the screen is a hot mic in a bedroom.
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let maxZoom: CGFloat = 4
    private static let controlsRetireAfter: TimeInterval = 20
    /// Long enough to read four short words, short enough not to be furniture.
    private static let captionsRetireAfter: TimeInterval = 6
    private static let flashLingers: TimeInterval = 2

    private var currentZoom: CGFloat {
        min(max(zoom * pinch, 1), Self.maxZoom)
    }

    /// Clamped to the picture's own edges, so panning can never drag black in
    /// from outside the frame — and collapses to centre as the zoom returns to
    /// 1×, which is the only position that exists there.
    private func clampedPan(_ proposed: CGSize, in size: CGSize) -> CGSize {
        let limitX = max(0, (currentZoom - 1) * size.width / 2)
        let limitY = max(0, (currentZoom - 1) * size.height / 2)
        return CGSize(
            width: min(max(proposed.width, -limitX), limitX),
            height: min(max(proposed.height, -limitY), limitY)
        )
    }

    private func currentPan(in size: CGSize) -> CGSize {
        clampedPan(CGSize(width: pan.width + drag.width, height: pan.height + drag.height), in: size)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Background only — never text. The message below is laid out *in flow*
            // between the two chrome blocks, which is the fix for the first version:
            // centring it in a full-screen layer while the controls were pinned to the
            // bottom meant the two overlapped on a shorter phone.
            backdrop
                .ignoresSafeArea()

            // Only over live video: the outage and explainer screens already dim the
            // still to 78%, and a scrim on top of that would just be murk.
            if isShowingVideo {
                VideoScrim()
            }

            VStack(spacing: 0) {
                topChrome
                Spacer(minLength: Space.sm)
                centerpiece
                Spacer(minLength: Space.sm)
                bottomChrome
            }
        }
        // Any touch anywhere counts as attention, including one that lands on a control.
        // Simultaneous so nothing is swallowed — this replaced the screen-wide
        // tap-to-silence, which was both undiscoverable and a footgun (SPEC amendment).
        .simultaneousGesture(TapGesture().onEnded { wake() })
        .onChange(of: scenePhase) { phase in
            guard phase != .active else { return }
            isHoldingTalkBack = false
            session.setTalkingBack(false)
        }
        .onChange(of: connection.state) { state in
            // SPEC: haptic on entering Degraded — Silent Recovery, no sound cue.
            if state == .degraded { Haptics.degraded() }
            // An outage is news: bring the controls back rather than making a parent
            // who just woke up tap a dark screen to find out what it can do.
            if state != .connected { wake() }
        }
        .task {
            wake()
            while !Task.isCancelled {
                let idle = Date().timeIntervalSince(lastTouchedAt)
                if areControlsVisible, idle >= Self.controlsRetireAfter {
                    withAnimation(Motion.spring(reduceMotion: reduceMotion)) {
                        areControlsVisible = false
                    }
                }
                if showsControlCaptions, idle >= Self.captionsRetireAfter {
                    withAnimation(Motion.spring(reduceMotion: reduceMotion)) {
                        showsControlCaptions = false
                    }
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
        // Redundant with the root's forced dark for this screen itself, kept for what
        // it presents: sheets and covers are their own presentations and do not
        // reliably inherit the scheme, and `.ultraThinMaterial` renders light-on-light
        // if they don't.
        .environment(\.colorScheme, .dark)
        // SPEC (slice 11a): the volume floor is answered, not warned about — below it
        // the alarm cannot be heard, and that is the one condition that silently
        // disarms the safety net.
        .sheet(isPresented: $session.needsVolumeAcknowledgement) {
            VolumeFloorSheet { session.needsVolumeAcknowledgement = false }
        }
    }

    private func wake() {
        lastTouchedAt = Date()
        guard !areControlsVisible else { return }
        withAnimation(Motion.spring(reduceMotion: reduceMotion)) {
            areControlsVisible = true
            // Coming back after a while: show the captions again. Somebody returning to
            // a screen at 3am has not been rehearsing what four glyphs mean.
            showsControlCaptions = true
        }
    }

    /// Announce what a control just did, for a couple of seconds.
    ///
    /// The token guards the overlap: pressing two controls quickly must not let the
    /// first one's timer clear the second one's message.
    private func flash(_ text: String) {
        flashToken += 1
        let token = flashToken
        withAnimation(Motion.spring(reduceMotion: reduceMotion)) { flashText = text }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(Self.flashLingers * 1_000_000_000))
            guard flashToken == token else { return }
            withAnimation(Motion.spring(reduceMotion: reduceMotion)) { flashText = nil }
        }
    }

    // MARK: - What the screen is showing

    /// One decision, read by both the backdrop and the message. Splitting them was what
    /// let them collide; deriving both from the same value is what stops it recurring.
    private enum Presentation: Equatable {
        /// Live picture, nothing over it.
        case video
        case connecting
        /// Video is gone for a named, benign reason and audio is not.
        case explainer(icon: String, tone: PulseTone, headline: String, detail: String)
        case outage
    }

    private var presentation: Presentation {
        switch connection.state {
        case .connected, .degraded, .critical, .micFailed:
            // The "Video paused to protect audio" card renders only when video
            // was actually stopped — this side's unsubscribe or the baby's
            // VIDEO_PAUSED — never merely because the machine reads Critical:
            // a card over a still-moving picture claims an action nobody took
            // (seen on device, slice 4). Mic failed keeps the picture: the
            // connection may look healthy — the pill and the alarm carry the failure.
            if session.isCameraFailedOnBaby {
                // More specific than the ladder's card, so it wins when both
                // apply: "the camera is broken" and "video was dropped to save
                // audio" are different pieces of news.
                return .explainer(
                    icon: "video.slash",
                    tone: .warn,
                    headline: "Camera problem on baby device",
                    detail: "Audio is still live. The baby device keeps trying to restart "
                        + "its camera by itself — if the app was moved off screen there, "
                        + "open it again."
                )
            }
            if session.isVideoPaused {
                return .explainer(
                    icon: "video.slash",
                    tone: .warn,
                    headline: "Video paused to protect audio",
                    detail: "The connection can't carry video right now. Audio stays live — "
                        + "video returns by itself."
                )
            }
            return .video
        case .connecting:
            return .connecting
        case .reconnecting, .interrupted, .babyOffline, .parentOffline, .serviceUnreachable:
            // Media already back: show it, with a stabilizing chip — an outage
            // label over a moving picture reads as broken (seen on device). The
            // machine still recovers on SPEC's 10s clock.
            return connection.isRecovering ? .video : .outage
        }
    }

    @ViewBuilder private var backdrop: some View {
        switch presentation {
        case .video:
            liveVideo
        case .connecting:
            Color.black
        case .explainer, .outage:
            dimmedStill
        }
    }

    @ViewBuilder private var centerpiece: some View {
        switch presentation {
        case .video:
            EmptyView()
        case .connecting:
            VStack(spacing: Space.lg) {
                Pulse(levels: transport.levels, tone: .resting, isStill: false,
                      respondsToLevel: false, diameter: 190)
                Text("Connecting")
                    .font(NightType.status)
                    .foregroundStyle(Night.onVideoInk)
            }
        case let .explainer(icon, tone, headline, detail):
            VStack(spacing: Space.lg) {
                Pulse(levels: transport.levels, tone: tone, isStill: false, diameter: 168)
                    .overlay { dialGlyph(icon, tint: tone.tint) }

                VStack(spacing: Space.sm) {
                    Text(headline)
                        .font(NightType.status)
                        .foregroundStyle(Night.onVideoInk)
                        .multilineTextAlignment(.center)

                    Text(detail)
                        .font(NightType.guidance)
                        .foregroundStyle(Night.onVideoDim)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(.horizontal, Space.xl)
        case .outage:
            outageBlock
        }
    }

    private var liveVideo: some View {
        ZStack {
            if let remote = transport.remotePreview {
                GeometryReader { geometry in
                    remote
                        .scaleEffect(currentZoom)
                        .offset(currentPan(in: geometry.size))
                        // Pinch to zoom, drag to move, double-tap to come back —
                        // the reset matters more than either at 3am, so it is
                        // the simplest gesture of the three.
                        .gesture(
                            MagnificationGesture()
                                .updating($pinch) { value, state, _ in state = value }
                                .onEnded { value in
                                    zoom = min(max(zoom * value, 1), Self.maxZoom)
                                    // Re-clamp: zooming back out shrinks how far
                                    // off-centre the picture is allowed to sit.
                                    pan = zoom == 1 ? .zero : clampedPan(pan, in: geometry.size)
                                }
                        )
                        .simultaneousGesture(
                            DragGesture()
                                .updating($drag) { value, state, _ in
                                    state = value.translation
                                }
                                // The in-flight offset is read from the gesture's
                                // own value: `drag` is already back to zero here.
                                .onEnded { value in
                                    pan = clampedPan(
                                        CGSize(width: pan.width + value.translation.width,
                                               height: pan.height + value.translation.height),
                                        in: geometry.size
                                    )
                                }
                        )
                        .onTapGesture(count: 2) {
                            zoom = 1
                            pan = .zero
                        }
                }
            } else {
                Pulse(levels: transport.levels, tone: .resting, isStill: false,
                      respondsToLevel: false, diameter: 190)
            }

        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Zooming must not push the video over the controls or the chrome.
        .clipped()
        .animation(Motion.stateFade(reduceMotion: reduceMotion), value: connection.state)
    }

    private var qualityChip: (text: String, icon: String, tint: Color)? {
        if connection.isRecovering {
            return ("Connection restored — stabilizing", "arrow.triangle.2.circlepath", Night.mint)
        }
        if connection.state == .critical {
            return ("Poor connection — protecting audio", "wifi.exclamationmark", Night.peach)
        }
        // Machine state or the transport's layer report — the chip is a statement of
        // fact ("you are watching reduced video"), and the SFU can lower a layer
        // without the score ever going poor.
        //
        // It always names the audio. A parent who sees "reduced quality" on a monitor
        // has no way to know from those words whether the thing they actually rely on
        // is still arriving — and at this rung it is, untouched. Saying so is the
        // audio-first principle showing up in the one place it gets doubted. (The rung
        // below already says "protecting audio", and both video-gone cards say audio is
        // live; this was the only quality message that left it open.)
        if connection.state == .degraded || transport.isVideoReduced {
            return ("Reduced video quality · sound unaffected",
                    "wifi.exclamationmark", Night.peach)
        }
        return nil
    }

    /// SPEC: last frame dimmed under the outage message. The still survives the track
    /// dying — that gap is exactly when it's shown.
    ///
    /// It lives in an overlay so its scaled size can never leak into layout: as a direct
    /// child, `scaledToFill` stretched the whole screen and pushed the footer and
    /// controls off the edge on device.
    private var dimmedStill: some View {
        ZStack {
            Color.black
                .overlay {
                    if let frame = transport.lastFrame {
                        Image(uiImage: frame)
                            .resizable()
                            .scaledToFill()
                    }
                }
                .clipped()
            Color.black.opacity(0.78)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    /// The still Pulse *is* the alarm control while one is sounding — one circle, not a
    /// message circle with a separate button circle beneath it.
    ///
    /// SPEC: tap silences for 5 minutes, hold stops for the rest of this outage. It
    /// replaced a screen-wide tap nobody could see plus a separate hold pill; the
    /// behaviour on the other side of both calls is unchanged.
    private var outageBlock: some View {
        VStack(spacing: Space.lg) {
            outageDial

            VStack(spacing: Space.sm) {
                Text(outageHeadline)
                    .font(NightType.status)
                    .foregroundStyle(Night.rose)
                    .multilineTextAlignment(.center)

                if connection.state == .interrupted, let since = connection.silenceStartedAt {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(NightFormat.clock(Int(context.date.timeIntervalSince(since))))
                            .font(NightType.timer)
                            .foregroundStyle(Night.onVideoInk)
                    }
                }

                if let detail = outageDetail {
                    Text(detail)
                        .font(NightType.guidance)
                        .foregroundStyle(Night.onVideoDim)
                        .multilineTextAlignment(.center)
                }

                if isAlarmActive {
                    Text(isAlarmSilenced
                        ? "Hold to stop for this outage"
                        : "Tap to silence · hold to stop")
                        .font(NightType.meta)
                        .foregroundStyle(Night.onVideoDim)
                        .padding(.top, Space.xs)
                }
            }
        }
        .padding(.horizontal, Space.xl)
    }

    @ViewBuilder private var outageDial: some View {
        if isAlarmActive {
            HoldCircle(
                diameter: 168,
                tint: Night.rose,
                showsBackground: false,
                onTap: { if alarm.phase == .sounding { alarm.silence() } },
                onHoldComplete: { alarm.stopForOutage() }
            ) {
                stillDial
            }
            .accessibilityLabel(isAlarmSilenced ? "Alarm silenced" : "Silence alarm")
            .accessibilityHint("Tap to silence for five minutes. "
                + "Hold for three seconds to stop it for the rest of this outage.")
        } else {
            stillDial
        }
    }

    /// Still, because nothing is arriving. Every other ring in this app breathes.
    private var stillDial: some View {
        Pulse(levels: transport.levels, tone: .alarm, isStill: true,
              respondsToLevel: false, diameter: 168)
            .overlay {
                dialGlyph(isAlarmActive
                    ? (isAlarmSilenced ? "bell.slash.fill" : "bell.fill")
                    : outageIcon,
                    tint: Night.rose)
            }
    }

    private func dialGlyph(_ systemName: String, tint: Color) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 30, weight: .medium))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(tint)
    }

    private var outageIcon: String {
        switch connection.state {
        case .reconnecting: "arrow.triangle.2.circlepath"
        case .babyOffline: "powerplug"
        case .parentOffline: "wifi.slash"
        case .serviceUnreachable: "antenna.radiowaves.left.and.right.slash"
        default: "exclamationmark.triangle"
        }
    }

    // The state table's "Parent sees" column, verbatim. This copy is a test contract —
    // it is the half of the screen that tells the parent what to *do*, which is why the
    // design pass made it bigger rather than removing it.
    private var outageHeadline: String {
        switch connection.state {
        case .reconnecting: "Reconnecting…"
        case .interrupted: "Connection lost"
        case .babyOffline: "Baby device is offline"
        case .parentOffline: "Your device lost its connection"
        case .serviceUnreachable: "Can't reach the service"
        default: ""
        }
    }

    private var outageDetail: String? {
        switch connection.state {
        case .babyOffline: "Check it's plugged in."
        case .parentOffline: "Check your Wi-Fi."
        case .serviceUnreachable:
            "Check your internet; if it's fine, the service is down. "
                + "Keep this open, it retries."
        default: nil
        }
    }

    // MARK: - Top chrome

    private var topChrome: some View {
        VStack(spacing: Space.sm) {
            pills

            // The quality chip lives here rather than floating over the video, so it
            // queues with everything else that wants the top of the screen instead of
            // landing on top of it.
            if let chip = qualityChip {
                NightPill(text: chip.text, systemName: chip.icon, tint: chip.tint)
                    .transition(.opacity)
            }

            // Shown only once the controls have retired: this is the resting screen,
            // the thing a phone on a nightstand actually displays all night.
            if !areControlsVisible, isNightStateOrdinary {
                restingReadout
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .padding(.horizontal, Space.md)
        .padding(.top, Space.sm)
    }

    /// The outage treatments already own the screen with their own large type; a wall
    /// clock stacked above "Connection lost" competes with the thing that matters.
    private var isNightStateOrdinary: Bool {
        switch connection.state {
        case .connected, .degraded, .critical: true
        default: false
        }
    }

    private var restingReadout: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            VStack(spacing: Space.xs) {
                Text(context.date.formatted(date: .omitted, time: .shortened))
                    .font(NightType.display)
                    .foregroundStyle(Night.onVideoInk.opacity(0.85))

                if let line = sessionSummary(at: context.date) {
                    Text(line)
                        .font(NightType.meta)
                        .foregroundStyle(Night.onVideoDim)
                }
            }
            .padding(.top, Space.lg)
            // Same reason as the level trace: a white clock over a bright nursery.
            .shadow(color: .black.opacity(0.7), radius: 6, y: 1)
        }
    }

    /// "watching 3h 12m · no loud sounds for 41m".
    ///
    /// Deliberately **"no loud sounds", never "quiet"**: it is a threshold on a peak
    /// meter, so it can only honestly report that nothing crossed the line. The quiet
    /// half disappears entirely whenever the meter isn't listening — see `LoudnessWatch`.
    private func sessionSummary(at now: Date) -> String? {
        var parts: [String] = []
        if let started = session.startedMonitoringAt {
            parts.append("watching \(NightFormat.spoken(now.timeIntervalSince(started)))")
        }
        if let quiet = session.quietFor {
            parts.append("no loud sounds for \(NightFormat.spoken(quiet))")
        }
        return parts.isEmpty ? nil : parts.joined(separator: "  ·  ")
    }

    // MARK: - Pills

    private var pills: some View {
        let resolution = BannerQueue.resolve(bannerCandidates)
        return VStack(spacing: Space.xs) {
            ForEach(resolution.shown, id: \.self) { kind in
                pill(for: kind)
                    .transition(.opacity)
            }
            if resolution.hiddenCount > 0 {
                NightPillOverflow(count: resolution.hiddenCount)
            }
        }
        .animation(Motion.spring(reduceMotion: reduceMotion), value: resolution.shown)
    }

    /// The mic-denied case is deliberately absent: a sentence of instructions in a
    /// banner is not a control (slice-8 backlog). It lives on the talk-back button now,
    /// which is the thing it is actually about.
    private var bannerCandidates: [BannerKind] {
        var kinds: [BannerKind] = []

        if transport.isCallInterrupted { kinds.append(.callInterrupted) }

        switch alarm.phase {
        case .sounding: kinds.append(.alarmSounding)
        case .silenced: kinds.append(.alarmSilenced)
        case .stopped: kinds.append(.alarmStopped)
        case .idle, .armed: break
        }

        if connection.state == .micFailed {
            // Same treatment, two causes: the baby's mic died (telemetry), or this
            // device's own playback never came back after a call.
            kinds.append(transport.didReclaimFail ? .micFailedPlayback : .micFailedBaby)
        }

        if session.isVolumeTooLow { kinds.append(.volumeTooLow) }

        switch session.batteryWarning {
        case .critical: kinds.append(.batteryCritical)
        case .low: kinds.append(.batteryLow)
        case .none: break
        }

        if session.isStreamMuted { kinds.append(.streamMuted) }

        return kinds
    }

    @ViewBuilder private func pill(for kind: BannerKind) -> some View {
        switch kind {
        case .callInterrupted:
            NightPill(text: "Paused by a call", systemName: "phone.fill", tint: Night.peach)
        case .alarmSounding:
            NightPill(text: "Alarm sounding", systemName: "bell.fill", tint: Night.rose)
        case .alarmSilenced:
            NightPill(text: "Silenced — still disconnected",
                      systemName: "bell.slash.fill", tint: Night.peach)
        case .alarmStopped:
            NightPill(text: "Alarm stopped for this outage",
                      systemName: "bell.slash", tint: Night.onVideoDim)
        case .micFailedPlayback:
            NightPill(text: "Can't play audio — restart the session",
                      systemName: "speaker.slash.fill", tint: Night.rose)
        case .micFailedBaby:
            NightPill(text: "Microphone failed on baby device",
                      systemName: "mic.slash.fill", tint: Night.rose)
        case .volumeTooLow:
            NightPill(text: "Volume too low to hear the baby or the alarm",
                      systemName: "speaker.slash.fill", tint: Night.peach)
        case .batteryCritical:
            NightPill(text: "Baby device at \(session.babyBattery?.percent ?? 0)% — plug it in",
                      systemName: "battery.25", tint: Night.rose)
        case .batteryLow:
            NightPill(text: "Baby device at \(session.babyBattery?.percent ?? 0)%",
                      systemName: "battery.25", tint: Night.peach)
        case .micDenied:
            NightPill(text: "Microphone off", systemName: "mic.slash", tint: Night.onVideoDim)
        case .streamMuted:
            NightPill(text: "Muted — the alarm still sounds",
                      systemName: "speaker.slash", tint: Night.onVideoDim)
        }
    }

    // MARK: - Bottom chrome

    private var bottomChrome: some View {
        VStack(spacing: Space.md) {
            // Only where audio could actually be arriving. During an outage the trace
            // would be a flat line under a message that already says why — and a flat
            // line has to keep meaning "no stream", not "quiet room".
            if showsLevelTrace {
                LevelTrace(levels: transport.levels,
                           isUnavailable: transport.isAudioLevelUnavailable)
            }

            ActionFlash(text: flashText)

            // Retiring controls fade rather than unmount. Removing them shortened this
            // stack, which slid talk-back and the end slide down the screen — controls
            // that move on their own are controls you have to look at, which is the
            // opposite of what retiring them is for.
            utilityRow
                .opacity(areControlsVisible ? 1 : 0)
                .allowsHitTesting(areControlsVisible)

            primaryRow

            footer.minimal()
                .padding(.horizontal, Space.xs)
                .opacity(areControlsVisible ? 1 : 0)
                .allowsHitTesting(areControlsVisible)
        }
        .padding(.horizontal, Space.md)
        .padding(.bottom, Space.sm)
    }

    private var isAlarmActive: Bool {
        switch alarm.phase {
        case .sounding, .silenced: true
        case .idle, .armed, .stopped: false
        }
    }

    private var isShowingVideo: Bool {
        if case .video = presentation { return true }
        return false
    }

    private var showsLevelTrace: Bool {
        switch presentation {
        case .video, .explainer: true
        case .connecting, .outage: false
        }
    }

    private var isAlarmSilenced: Bool {
        if case .silenced = alarm.phase { return true }
        return false
    }

    private var utilityRow: some View {
        HStack(spacing: Space.sm) {
            GlyphButton(
                systemName: session.isStreamMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                label: "Mute",
                isOn: session.isStreamMuted,
                showsCaption: showsControlCaptions
            ) {
                session.setStreamMuted(!session.isStreamMuted)
                // Says what *happened*, not what the button is — which is the thing an
                // icon can't tell you. Two or three words: it is read out of the corner
                // of an eye while something else has your attention, and a sentence
                // there is a sentence nobody finishes.
                flash(session.isStreamMuted ? "Muted" : "Unmuted")
            }

            GlyphButton(
                systemName: "arrow.trianglehead.2.clockwise.rotate.90.camera",
                label: "Camera",
                showsCaption: showsControlCaptions
            ) {
                session.switchCamera()
                flash("Switching camera")
            }

            GlyphButton(
                systemName: session.isNightModeRequested ? "moon.fill" : "moon",
                label: "Low light",
                isOn: session.isNightModeRequested,
                showsCaption: showsControlCaptions
            ) {
                session.toggleNightMode()
                flash(session.isNightModeRequested ? "Low-light on" : "Low-light off")
            }

            GlyphButton(
                systemName: session.keepsScreenAwake ? "sun.max.fill" : "sun.max",
                label: "Screen",
                isOn: session.keepsScreenAwake,
                showsCaption: showsControlCaptions
            ) {
                session.setKeepsScreenAwake(!session.keepsScreenAwake)
                flash(session.keepsScreenAwake ? "Screen stays on" : "Screen can sleep")
            }

            Spacer()

            if currentZoom > 1.05 {
                Text(String(format: "%.1f×", currentZoom))
                    .font(NightType.meta.monospacedDigit())
                    .foregroundStyle(Night.onVideoDim)
            }

            // Named, because the parent's own battery is in the status bar three
            // centimetres away and an unlabelled percentage is a coin toss.
            if let battery = session.babyBattery {
                Label("Baby \(battery.description)",
                      systemImage: battery.isCharging ? "battery.100.bolt" : "battery.50")
                    .font(NightType.meta)
                    .foregroundStyle(Night.onVideoDim)
                    .shadow(color: .black.opacity(0.6), radius: 3)
            }
        }
    }

    /// Talk-back and ending the session share one line. Talk-back was a large centred
    /// circle in the first pass and did not need to be — it is a thing you reach for
    /// occasionally, not the subject of the screen; the video is.
    ///
    /// Ending the session is a slide rather than a hold. The hold failed on device for a
    /// reason worth keeping: the finger covered the progress ring, so there was no way to
    /// see it registering and nothing to suggest a hold was wanted. A slide puts the
    /// feedback beside the hand instead of under it, and says what it wants.
    private var primaryRow: some View {
        HStack(spacing: Space.sm) {
            SlideAction(
                systemName: "stop.fill",
                verb: "end",
                tint: Night.rose,
                height: 62
            ) {
                Haptics.sessionEnded()
                Task { await session.stopMonitoring() }
            }

            // On the right, where a thumb rests. Talk-back is the control you reach for
            // in a hurry; ending the session is the one you should have to travel to.
            talkBackButton
        }
    }

    /// SPEC / decisions.md: press **and hold**. The mic is live only while the
    /// finger is down — nobody holds an open mic in their own bedroom all night,
    /// and an accidental one is worse than no talk-back at all. A drag gesture
    /// with no minimum distance rather than a long-press: talk-back has to start
    /// on contact, not after iOS decides the press was deliberate.
    ///
    /// Denied permission is carried *here* rather than in a banner: the control is what
    /// the message is about, and a sentence of instructions at the top of the screen is
    /// not an affordance (slice-8 backlog).
    @ViewBuilder private var talkBackButton: some View {
        if session.isMicrophoneDenied {
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } label: {
                ZStack {
                    Circle().strokeBorder(Night.onVideoDim.opacity(0.35),
                                          style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
                    Image(systemName: "mic.slash")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(Night.onVideoDim)
                }
                .frame(width: 62, height: 62)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Talk-back unavailable")
            .accessibilityHint("Microphone access is off. Opens Settings.")
        } else {
            ZStack {
                // Opaque layers rather than a white wash: over a sunlit cot the old
                // 10%-white fill was invisible.
                Circle().fill(.ultraThinMaterial)
                Circle().fill(transport.isTalkingBack ? Night.lavender : .black.opacity(0.28))
                Circle()
                    .strokeBorder(Night.lavender.opacity(transport.isTalkingBack ? 0 : 0.45),
                                  lineWidth: 1.5)
                Image(systemName: transport.isTalkingBack ? "mic.fill" : "mic")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(transport.isTalkingBack ? Night.ground : Night.onVideoInk)
            }
            .frame(width: 62, height: 62)
            .scaleEffect(transport.isTalkingBack ? 1.08 : 1)
            .shadow(color: Night.lavender.opacity(transport.isTalkingBack ? 0.55 : 0), radius: 24)
            .animation(Motion.spring(reduceMotion: reduceMotion), value: transport.isTalkingBack)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        // A drag reports continuously; the latch keeps one press
                        // to one haptic and one publish.
                        guard !isHoldingTalkBack else { return }
                        isHoldingTalkBack = true
                        // The nursery is out of sight; the only confirmation the
                        // parent gets that the mic opened is in their hand.
                        Haptics.talkStart()
                        session.setTalkingBack(true)
                    }
                    .onEnded { _ in
                        isHoldingTalkBack = false
                        Haptics.talkEnd()
                        session.setTalkingBack(false)
                    }
            )
            .accessibilityLabel("Talk back")
            .accessibilityHint("Hold to speak through the baby device")
        }
    }
}

// MARK: - Volume floor

/// SPEC (slice 11a): unmissable, not blocking. Below the floor the alarm cannot be
/// heard — the same class of failure as a monitor that dies quietly — but there are real
/// reasons to proceed anyway, so the parent decides rather than the app.
private struct VolumeFloorSheet: View {
    var onDismiss: () -> Void

    var body: some View {
        VStack(spacing: Space.lg) {
            Spacer()

            Image(systemName: "speaker.slash.fill")
                .font(.system(size: 52, weight: .light))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Night.peach)

            Text("You won't hear the baby — or the alarm")
                .font(NightType.status)
                .multilineTextAlignment(.center)

            Text("Both come out of this phone's media volume, and it is turned right "
                + "down. Turn it up with the buttons on the side, or carry on if you "
                + "meant to.")
                .font(NightType.guidance)
                .foregroundStyle(Night.inkDim)
                .multilineTextAlignment(.center)
                .padding(.horizontal, Space.lg)

            Spacer()

            Button(action: onDismiss) {
                Text("Start anyway")
                    .font(NightType.guidance.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Night.raise, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, Space.lg)
            .padding(.bottom, Space.lg)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Night.ground)
        .presentationDetents([.medium])
    }
}
