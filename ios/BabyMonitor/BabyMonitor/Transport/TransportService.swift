//
//  TransportService.swift
//  BabyMonitor
//
//  All LiveKit contact lives in this file — views never import LiveKit, and the SDK
//  choice stays reversible. Ports the spike's verified behaviour: stats polling, the
//  silence clock, the audio-session hold, speaker routing.
//
//  Slice 3 made it role-aware. The parent joins its room **unsubscribed** and never
//  publishes; the baby publishes only while a parent is watching. Nothing above this
//  file knows either of those is an SDK concept.
//

import AVFoundation
import Combine
import CoreImage
import CoreImage.CIFilterBuiltins
import LiveKit
import SwiftUI
import UIKit

/// Which leg of the session this device is. Decides what gets published and whether
/// media is subscribed at all.
enum TransportRole {
    case baby
    case parent
}

@MainActor
final class TransportService: ObservableObject {
    // MARK: - Readouts (SDK types never cross this boundary)

    @Published private(set) var connectionState = "disconnected"
    @Published private(set) var isConnected = false

    /// The SDK is inside a reconnect attempt / has no room connection at all.
    /// Signals for the slice-4 state machine, which never sees the SDK's enum.
    @Published private(set) var isReconnecting = false
    @Published private(set) var isDisconnected = true

    /// Worse of the two legs: this device's link and the remote's, as the SFU
    /// scores them. SDK type mapped away at this boundary.
    @Published private(set) var linkQuality: LinkQuality = .unknown

    /// This device's own leg alone — what the degradation ladder acts on. SPEC:
    /// each side guards its own leg; acting on the blend would mean unpublishing
    /// video because the *other* device's link is bad, which fixes nothing.
    ///
    /// The SFU's score, deliberately nothing else. A first attempt synthesized
    /// "poor" from the SFU sending a lowered layer — and built a feedback loop:
    /// cutting video starves the bandwidth estimator, the estimate never
    /// recovers, the layer stays low, video gets cut again, forever (seen on
    /// device: the card cycling on healthy Wi-Fi). If the score is good, the
    /// adapted stream is flowing and audio isn't threatened — a lowered layer
    /// is `isVideoReduced`, a report, never a reason to act.
    @Published private(set) var ownLinkQuality: LinkQuality = .unknown

    /// Arriving video is below the published 640×480: the SFU lowered this
    /// leg's simulcast layer. SPEC's Reduced rung verbatim — "none of ours; the
    /// UI reports it". A fact for the chip, not an input to anything.
    @Published private(set) var isVideoReduced = false

    /// The most recent decoded video frame, refreshed about once a second while
    /// video arrives. When the stream dies this deliberately keeps its last
    /// value — it is the "last frame, dimmed" the interrupted treatments show.
    @Published private(set) var lastFrame: UIImage?

    /// Everyone else in the room. Presence only — being here is not watching.
    @Published private(set) var remoteIdentities: [String] = []

    /// This device is sending camera + mic right now. Baby side.
    @Published private(set) var isPublishing = false

    /// Which way the nursery camera is pointing, as the capturer actually
    /// resolved it — not as it was asked to. Baby side.
    @Published private(set) var isUsingFrontCamera = false

    /// Low-light capture is running. Baby side; the label on both screens reads
    /// from this rather than from the command that requested it, so a mode the
    /// camera refused can't be claimed on screen.
    @Published private(set) var isNightMode = false

    /// The parent is holding the talk-back button and its mic is live. Parent
    /// side — the hot-mic indicator on screen reads from this.
    @Published private(set) var isTalkingBack = false

    /// Media is actually arriving under subscription — the SDK's answer, not our
    /// intent. Parent side.
    @Published private(set) var isSubscribed = false

    /// iOS took the audio session — a phone call, FaceTime, Siri. Playback is
    /// suspended until the interruption ends and the session is reclaimed. The
    /// call banner and the alarm's no-alarm-during-a-call rule read this.
    @Published private(set) var isCallInterrupted = false

    /// The interruption ended and playback could not be brought back: bytes
    /// arriving, engine still stopped past the grace. Audio is silently dead —
    /// SPEC routes this into the Mic failed alarm treatment.
    @Published private(set) var didReclaimFail = false

    /// PCM is actually reaching the level meter — playout is really rendering,
    /// not merely subscribed. Whether this survives a call suspension is SPEC's
    /// ⚠; the view shows the graphic while true and an honest "unavailable"
    /// note while it isn't, so the device answers the question itself.
    @Published private(set) var isReceivingAudioLevel = false

    /// The sound graphic would be a lie right now: a call has playout suspended
    /// and no level is arriving, so a flat bar would read as a quiet nursery.
    var isAudioLevelUnavailable: Bool { isCallInterrupted && !isReceivingAudioLevel }

    /// The SFU told us a remote subscribed to one of our published tracks. Baby
    /// side, log evidence only: the signal has no down-edge and names no
    /// participant, so nothing is allowed to depend on it. See `BabySession`.
    @Published private(set) var didConfirmSubscriber = false

    /// Baby side: this device believes its camera / mic should be producing
    /// right now — track published, not muted, not paused by the ladder. The
    /// capture-health policy only judges silence while these are true.
    @Published private(set) var isCapturingVideo = false
    @Published private(set) var isCapturingAudio = false

    /// Baby side: seconds since the local camera last delivered a frame, and
    /// since the local mic last delivered PCM. `nil` means nothing has arrived
    /// yet. Measured at the renderer rather than inferred from the SDK's state,
    /// because every failure this slice exists for leaves the SDK claiming a
    /// perfectly healthy published track.
    @Published private(set) var localVideoSilence: TimeInterval?
    @Published private(set) var localAudioSilence: TimeInterval?

    /// The app is in the foreground. iOS stops the camera when it isn't — the
    /// picture genuinely dies, and no amount of restarting brings it back until
    /// the app is on screen again.
    @Published private(set) var isForeground = true

    /// Baby side: what this device is actually *sending*, layer by layer, and
    /// why the encoder is holding back if it is. The parent already shows what
    /// arrives; without this pair there is no way to tell a publisher that
    /// stopped offering its top layer from an SFU that stopped forwarding it —
    /// and those two have completely different fixes.
    @Published private(set) var localVideoLayers = "—"
    @Published private(set) var localVideoLimit = "—"

    /// The received audio level, on its own publisher. Deliberately *not* a
    /// `@Published` on this object: it updates ten times a second, and anything
    /// observing the transport for connection state would then re-evaluate its body
    /// ten times a second along with it — including the full-bleed video screens.
    let levels = AudioLevels()

    @Published private(set) var audioBytes: UInt64 = 0
    @Published private(set) var audioPackets: UInt64 = 0
    @Published private(set) var audioBytesPerSecond = 0
    @Published private(set) var videoBytes: UInt64 = 0
    @Published private(set) var videoFPS: Double = 0

    /// Decoded size of the arriving video. This is how "Reduced" is *seen* to be
    /// the SDK lowering a simulcast layer rather than taken on faith: the number
    /// drops from 640×480 while the publish side changes nothing.
    @Published private(set) var videoResolution = "—"

    /// Wall-clock seconds since received audio bytes last increased. `nil` until audio
    /// has arrived at least once. The interrupted detector and the alarm key off this.
    @Published private(set) var secondsSinceAudio: Int?

    /// The same clock, unrounded — the state machine backdates its silence hold
    /// with this so the ~1s stats cadence never delays the 3s answer.
    @Published private(set) var audioSilence: Double?

    @Published private(set) var isAudioEngineRunning = false

    /// Where the sound is actually going, and under which category. Silence with a
    /// healthy byte count is an audio-session problem, and these two rows are the
    /// difference between diagnosing that in one test round and guessing at it.
    @Published private(set) var audioRoute = "—"
    @Published private(set) var audioCategory = "—"
    @Published private(set) var events: [String] = []

    /// Decoded control messages with the identity that sent them. The session layer
    /// wires this up; `Data` never leaves this file.
    var onMessage: ((ControlMessage, String) -> Void)?

    // MARK: - Private

    /// `reportRemoteTrackStatistics` is **off** by default in the SDK. Without it,
    /// `remoteTrack.statistics` is nil on every poll, every byte counter stays at zero
    /// and the alarm can never fire — silently, with no error anywhere.
    ///
    /// Publish caps per SPEC's ladder: 640×480@15fps, ~600 kbps, simulcast on —
    /// so "Reduced" is the SFU lowering a layer, never anything this app does.
    /// Camera position lives here too: the SDK's own default is `.unspecified`,
    /// which grabbed front or rear at random between runs on device; SPEC says
    /// rear. Opus DTX stays explicit (the 113 B/s keepalive floor the silence
    /// clock relies on is DTX behaviour); in-band FEC has no switch in this SDK —
    /// WebRTC negotiates it for Opus on its own, and `fecPacketsReceived` in the
    /// stats is the evidence.
    private let room = Room(roomOptions: RoomOptions(
        defaultCameraCaptureOptions: CameraCaptureOptions(
            position: .back,
            dimensions: .h480_43,
            fps: 15
        ),
        defaultVideoPublishOptions: VideoPublishOptions(
            encoding: VideoEncoding(maxBitrate: 600_000, maxFps: 15),
            simulcast: true
        ),
        defaultAudioPublishOptions: AudioPublishOptions(dtx: true),
        reportRemoteTrackStatistics: true
    ))

    private var role: TransportRole = .parent

    @Published private var localTrack: VideoTrack?
    @Published private var remoteTrack: VideoTrack?

    private var pollTask: Task<Void, Never>?
    private var levelTask: Task<Void, Never>?

    /// Held for the entire session — the `AVAudioSession` renders silence when no
    /// stream is present, which is what keeps the app alive to sound the alarm after
    /// the remote side dies. Never released mid-session.
    ///
    /// Playback only. The SDK registers its *own* recording requirement whenever it
    /// enables capture (`engineWillEnable`), so the baby's session becomes
    /// `.playAndRecord` at the moment it publishes a mic and not a second earlier.
    /// When talk-back lands, the parent upgrades the same way — and must do it only
    /// after the permission is granted, never before.
    private var playbackHold: SessionRequirementHandle?

    private var lastAudioBytes: UInt64 = 0
    private var lastAudioBytesAt = Date()
    private var lastAudioIncrease: Date?

    /// Intent, on both sides. Reconciled against reality on every poll rather than
    /// acted on once — tracks appear a moment after START, and again after every
    /// reconnect, and a START can land before the poll has even noticed the room is
    /// connected.
    private var wantsMedia = false
    private var wantsPublish = false

    /// Slice-7 ladder intents, one per role. Baby: video capture stops while the
    /// mic keeps publishing. Parent: video unsubscribed while audio stays. Both
    /// are refinements of the intents above, never replacements — a Stop clears
    /// everything regardless of where the ladder stood.
    private var wantsVideoPaused = false
    private var wantsVideo = true

    /// Slice-8 capture intents, baby side. Both are applied by restarting the
    /// camera *capturer* — the track and its publication are never touched, so
    /// neither costs a renegotiation or a gap in audio.
    private var wantsFrontCamera = false
    private var wantsNightMode = false

    /// The camera change `reconcileCapture` most recently attempted, as
    /// "position·fps". A change that threw — or ran and didn't take — is not
    /// attempted again at poll cadence: every restart is itself a second of no
    /// frames, so a 2Hz retry guarantees the silence it is trying to cure, and
    /// on TestFlight (2026-08-03) that fed the capture-health ladder into an
    /// endless rear/front rebuild loop. One attempt per intent; retries belong
    /// to the recovery ladder, which backs off. Cleared when the intent
    /// changes, when an attempt converges, and after each recovery rung.
    private var attemptedCameraChange: String?

    /// Parent side: the talk-back button is down.
    private var wantsTalkback = false

    /// Parent side: keep the mic *published* (muted between presses) from the
    /// first Start onward. The publish is the renegotiation, and it takes long
    /// enough that words spoken during a first press were simply lost — so it
    /// happens at session start, while nobody is talking, and every press is
    /// only ever an unmute.
    private var wantsMicPublished = false

    /// When a camera / mic publish last threw, and therefore that this stream
    /// is failing rather than merely starting. Load-bearing twice: it stops
    /// `reconcilePublishing` from re-attempting behind the retry ladder, and it
    /// tells the capture-health policy to judge a stream whose track never
    /// appeared at all — a denied permission produces no track and no SDK
    /// error, only a publish that threw once.
    private var cameraPublishFailedAt: Date?
    private var micPublishFailedAt: Date?

    private var isStreamAudioMuted = false

    /// Video tracks this device has successfully asked the SFU to send at full
    /// quality, by sid. See `askForFullQuality`.
    private var qualityAsserted: Set<String> = []
    private var didWarnAboutQuality = false
    private var subscriptionWork: Task<Void, Never>?
    private var publishWork: Task<Void, Never>?
    private var captureWork: Task<Void, Never>?
    private var micWork: Task<Void, Never>?

    /// Owned here because `CameraCapturer.processor` is a *weak* reference —
    /// attached only while low-light mode is on.
    private let lowLight = LowLightProcessor()

    /// SPEC: 15fps normally, fewer in low light — and the frame rate is what
    /// *caps the exposure*, because a frame cannot take longer to expose than
    /// the gap between frames. SPEC's 10fps was a starting value; on device
    /// 1/10s of light was not enough to show a dark nursery at all, so this is
    /// 5fps: double the light per frame, at the cost of visibly choppy motion.
    /// A sleeping baby is nearly still, which is the trade this mode exists for.
    private static let normalFps = 15
    private static let nightModeFps = 5

    private let levelMeter = ReceivedAudioLevel()

    /// Weak, and compared by identity rather than by `ObjectIdentifier`. An
    /// `ObjectIdentifier` is just the address, and a freed track's address gets
    /// reused by its replacement often enough to matter: after a Stop and a second
    /// Start, "same address" read as "same track", the meter was never re-attached,
    /// and the graphic sat flat while audio played perfectly. A weak reference goes
    /// nil when the track dies, so a replacement can never be mistaken for it.
    private weak var meteredTrack: Track?

    /// Same follow-the-track pattern for the last-frame store.
    private let frameStore = RemoteFrameStore()
    private weak var frameStoreTrack: Track?
    private var lastFrameRevision = 0

    /// Baby side: proof that this device's own camera and mic are alive, taken
    /// from the tracks it publishes. Same weak follow-the-track pattern as the
    /// meter — a watcher left on a track that was republished reads a flat
    /// silence and looks exactly like a dead camera.
    private let localFrameWatch = CaptureWatch()
    private let localAudioWatch = CaptureWatch()
    private weak var watchedCameraTrack: Track?
    private weak var watchedMicTrack: Track?

    /// Audio-engine watchdog. Three different on-device triggers have killed
    /// WebRTC's playout engine with audio bytes still arriving — a video
    /// unsubscribe's renegotiation, a remote video mute, an app switch on the
    /// far side — always silently: no error, level 0.00, forever. Audio is the
    /// product; a dead engine under a live stream is the one failure that must
    /// not be allowed to persist.
    private var engineDeadSince: Date?
    private var lastEngineKickAt: Date?

    /// Set when an interruption ends: the moment by which playback must be
    /// demonstrably back, or the reclaim is declared failed.
    private var reclaimDeadline: Date?
    private static let reclaimGrace: TimeInterval = 5

    init() {
        room.add(delegate: self)
        observeAudioSession()
        observeAppState()
    }

    /// Whether the app is on screen decides what a dead camera *means*: on the
    /// nursery phone a backgrounded app has no camera by iOS policy, so the
    /// picture stopping is expected and restarting it is pointless until the
    /// app is back. The parent is told either way — a dark screen with no
    /// explanation is the thing this replaces.
    private func observeAppState() {
        isForeground = UIApplication.shared.applicationState != .background
        let center = NotificationCenter.default
        for (name, value) in [(UIApplication.didBecomeActiveNotification, true),
                              (UIApplication.willEnterForegroundNotification, true),
                              (UIApplication.didEnterBackgroundNotification, false)]
        {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.setForeground(value) }
            }
        }
    }

    private func setForeground(_ value: Bool) {
        guard isForeground != value else { return }
        isForeground = value
        note(value ? "app in foreground" : "app backgrounded — iOS owns the camera")
    }

    // MARK: - Session

    func connect(url: String, token: String, as role: TransportRole) async {
        self.role = role

        // Re-entrant by design: the session retries this on a backoff while the
        // service is unreachable. If the SDK is already connected or mid-attempt,
        // there is nothing to do — never fight its own reconnect.
        guard room.connectionState == .disconnected else {
            note("connect skipped — room is \(Self.label(for: room.connectionState))")
            return
        }

        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedURL.hasPrefix("ws"), !trimmedToken.isEmpty else {
            note("need a wss:// url and a token")
            return
        }

        // .playAndRecord routes to the earpiece by default; without this the monitor
        // whispers into nobody's ear. See decisions.md (talk-back).
        AudioManager.shared.isSpeakerOutputPreferred = true

        // Playback only until recording is actually needed. A `.playAndRecord`
        // session activated before the microphone permission exists can leave
        // WebRTC unable to start its VoiceProcessingIO unit — which does playback
        // and capture in one — and the symptom is silence with no error anywhere.
        // The parent joins Home before it has ever asked for the mic, so this is
        // the normal path, not an edge case. `.playback` ignores the silent switch
        // just as `.playAndRecord` does, so the alarm loses nothing here.
        // Held once across retries — the hold survives failed connect attempts.
        if playbackHold == nil {
            do {
                playbackHold = try AudioManager.shared.acquireSessionRequirement(.playbackOnly)
            } catch {
                note("audio session hold failed: \(error)")
            }
        }

        note("connecting as \(role == .baby ? "baby" : "parent")…")
        do {
            // SPEC: the parent's Home joins the room unsubscribed — presence and
            // battery, no media, and the nursery camera is never woken by a parent
            // simply opening the app. The baby auto-subscribes so talk-back audio
            // needs no extra wiring when it lands.
            try await room.connect(
                url: trimmedURL,
                token: trimmedToken,
                connectOptions: ConnectOptions(autoSubscribe: role == .baby)
            )
            note("connected as \(room.localParticipant.identity?.stringValue ?? "?")")
        } catch {
            note("connect failed: \(error)")
        }
    }

    func disconnect() async {
        await room.disconnect()
        try? playbackHold?.release()
        playbackHold = nil
        wantsMedia = false
        wantsPublish = false
        wantsVideoPaused = false
        wantsVideo = true
        wantsTalkback = false
        wantsMicPublished = false
        attemptedCameraChange = nil
        reclaimDeadline = nil
        didReclaimFail = false
        resetMediaTracking()
        note("disconnected")
    }

    // MARK: - Publishing (baby)

    /// Camera + mic on or off. Off *unpublishes* rather than mutes: the SDK stops the
    /// capture tracks, so the hardware camera indicator goes out — which is the
    /// visible half of "the camera is never hot without a viewer".
    ///
    /// Intent, not an action, for the same reason the parent's is: START can arrive
    /// on the data channel before this side has finished connecting, and a publish
    /// that quietly no-ops there would leave the nursery Live with a cold camera.
    func setPublishing(_ enabled: Bool) {
        guard wantsPublish != enabled else { return }
        wantsPublish = enabled
        // A new session gets a clean attempt at both tracks: last session's
        // failure is not evidence about this one, and a permission may well
        // have been granted in between.
        cameraPublishFailedAt = nil
        micPublishFailedAt = nil
        attemptedCameraChange = nil
        reconcilePublishing()
    }

    /// Ladder intent, baby side: stop sending video while the mic keeps going.
    /// A *mute* of the published camera track, not an unpublish — the SDK stops
    /// the capturer (hardware camera light goes out) but keeps the track in the
    /// session, so resuming is an unmute: no renegotiation, no audio gap. SPEC's
    /// recovery contract verbatim.
    func setVideoPaused(_ paused: Bool) {
        guard wantsVideoPaused != paused else { return }
        wantsVideoPaused = paused
        // Each direction is a fresh intent for the camera track: without this,
        // a mute that threw on the way down would block the unmute on the way
        // back up, and the ladder's recovery would silently never happen.
        cameraPublishFailedAt = nil
        note(paused ? "pausing video — audio continues" : "resuming video")
        reconcilePublishing()
    }

    private func reconcilePublishing() {
        guard role == .baby, publishWork == nil, room.connectionState == .connected else { return }
        let participant = room.localParticipant

        guard wantsPublish else {
            // Off *unpublishes* rather than mutes — camera and mic both — so the
            // hardware indicator can't stay lit with nobody watching.
            guard !participant.trackPublications.isEmpty else { return }
            publishWork = Task { [weak self] in
                guard let self else { return }
                await participant.unpublishAll()
                didConfirmSubscriber = false
                note("unpublished — nobody watching")
                isPublishing = !participant.trackPublications.isEmpty
                publishWork = nil
            }
            return
        }

        // Camera and mic reconciled separately: the ladder pauses video on its
        // own, and "publish" must not undo that on the next poll. `setCamera` on
        // an existing publication mutes/unmutes (capture stops, track stays);
        // on none it publishes fresh with the room's default caps.
        //
        // A publish that *threw* is attempted once here and then handed to the
        // capture-health policy, which owns every retry in this app and backs
        // them off properly. Two rounds on device 2026-08-02 with the camera
        // permission revoked: retrying on every poll left a publish permanently
        // in flight, and retrying on a 5s clock reset the policy's start grace
        // exactly as often as the grace was long — so the failure was never
        // declared either way, and the nursery sat on "Starting camera…" with
        // the log filling up. One attempt, then it is somebody else's job.
        let wantsCamera = !wantsVideoPaused
        let needsCamera = participant.isCameraEnabled() != wantsCamera
            && cameraPublishFailedAt == nil
        let needsMic = !participant.isMicrophoneEnabled()
            && micPublishFailedAt == nil
        guard needsCamera || needsMic else { return }

        publishWork = Task { [weak self] in
            guard let self else { return }
            // Caught separately: a mic that won't publish is the product dying
            // silently, and one shared catch reported it as "publish failed"
            // with no way to tell which half it was.
            if needsCamera {
                do {
                    // With the wanted options: a fresh publish must not come up
                    // rear/15fps by default and be restarted into shape after.
                    try await participant.setCamera(enabled: wantsCamera,
                                                    captureOptions: wantedCaptureOptions)
                    cameraPublishFailedAt = nil
                    note(wantsCamera
                        ? "camera on — 640×480, capped 600 kbps"
                        : "camera capture stopped — mic still publishing")
                } catch {
                    cameraPublishFailedAt = Date()
                    note("camera publish failed (\(CameraPermission.label)): \(error)")
                }
            }
            if needsMic {
                do {
                    try await participant.setMicrophone(enabled: true)
                    micPublishFailedAt = nil
                    note("mic on")
                } catch {
                    micPublishFailedAt = Date()
                    note("MIC PUBLISH FAILED (\(MicPermission.label)): \(error)")
                }
            }
            isPublishing = !participant.trackPublications.isEmpty
            publishWork = nil
        }
    }

    // MARK: - Camera controls (baby)

    /// SPEC's SWITCH_CAMERA. A toggle, because only this device knows which way
    /// the camera is actually pointing after a republish.
    func toggleCameraPosition() {
        wantsFrontCamera.toggle()
        attemptedCameraChange = nil
        note("camera flip requested — \(wantsFrontCamera ? "front" : "rear")")
        reconcileCapture()
    }

    /// SPEC's low-light mode: 10fps, max ISO, exposure locked there, contrast
    /// lifted on the way out. Honestly labelled — this is a dark picture made
    /// more legible, never fake night vision (decisions.md).
    func setNightMode(_ on: Bool) {
        guard wantsNightMode != on else { return }
        wantsNightMode = on
        attemptedCameraChange = nil
        note(on ? "low-light mode requested" : "normal capture requested")
        reconcileCapture()
    }

    /// Same intent-then-reconcile shape as publishing: a command can arrive
    /// while the camera is off, mid-restart, or paused by the ladder, and it has
    /// to apply when the camera comes back rather than be dropped.
    private func reconcileCapture() {
        guard role == .baby, captureWork == nil,
              let capturer = cameraCapturer,
              // Never restart the capturer while the ladder has video paused:
              // `restartCapture` starts a *stopped* capturer, which would light
              // the camera indicator with the track still muted — a hot camera
              // sending nothing, the one thing the publish rules exist to stop.
              !wantsVideoPaused, room.localParticipant.isCameraEnabled()
        else { return }

        let position: AVCaptureDevice.Position = wantsFrontCamera ? .front : .back
        let fps = wantsNightMode ? Self.nightModeFps : Self.normalFps
        var needsRestart = capturer.position != position || capturer.options.fps != fps
        // A republish hands back a capturer configured from the room defaults,
        // so drift is normal rather than exceptional — checked, not assumed.
        let needsProcessor = (capturer.processor === lowLight) != wantsNightMode
        let needsExposure = capturer.device.map { ($0.exposureMode == .custom) != wantsNightMode } ?? false

        // One attempt per intent, same rule as publishing: a restart that
        // failed — or ran and didn't take — is not retried at poll cadence,
        // because each restart is itself a gap in frames and the 2Hz retry
        // manufactures exactly the silence the health policy alarms on.
        let signature = "\(position.rawValue)·\(fps)"
        if needsRestart, attemptedCameraChange == signature { needsRestart = false }
        guard needsRestart || needsProcessor || needsExposure else { return }

        captureWork = Task { [weak self] in
            guard let self else { return }
            if needsRestart {
                attemptedCameraChange = signature
                do {
                    try await capturer.set(options: CameraCaptureOptions(
                        position: position,
                        dimensions: .h480_43,
                        fps: fps
                    ))
                    note("camera restarted — \(position == .front ? "front" : "rear"), \(fps)fps")
                    // Converged → future drift (a republish from defaults) may
                    // restart again. Not converged → stay blocked until the
                    // intent changes or a recovery rung rebuilds the session.
                    if capturer.position == position { attemptedCameraChange = nil }
                } catch {
                    note("camera change failed — leaving retries to recovery: \(error)")
                }
            }
            // After the restart, not before: `set(options:)` builds a new
            // capture session, and both the processor and the exposure lock
            // belong to the session that ends up running.
            capturer.processor = wantsNightMode ? lowLight : nil
            applyExposure(capturer.device, nightMode: wantsNightMode)
            captureWork = nil
        }
    }

    /// What a fresh camera publish should start as. Publishing from the room
    /// defaults and flipping afterwards was a built-in extra restart — a fresh
    /// track came up rear at 15fps and `reconcileCapture` immediately rebuilt
    /// it, one guaranteed frame gap per publish, and during capture-health
    /// recovery the two restarts alternated into the rear/front loop seen on
    /// TestFlight 2026-08-03. Publishing what is wanted leaves nothing to fix.
    private var wantedCaptureOptions: CameraCaptureOptions {
        CameraCaptureOptions(
            position: wantsFrontCamera ? .front : .back,
            dimensions: .h480_43,
            fps: wantsNightMode ? Self.nightModeFps : Self.normalFps
        )
    }

    /// The half of low-light mode no frame rate can do: hold the sensor at its
    /// maximum ISO with the exposure locked, so a dark nursery gathers all the
    /// light it can and the camera stops hunting for a face that isn't there.
    /// Off hands exposure back to iOS.
    private func applyExposure(_ device: AVCaptureDevice?, nightMode: Bool) {
        guard let device else { return }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }

            guard nightMode else {
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
                return
            }

            guard device.isExposureModeSupported(.custom) else {
                // The frame rate and the contrast lift still apply — say which
                // half is missing rather than claiming the whole mode.
                note("low-light: this camera has no manual exposure")
                return
            }

            // One low-light frame's worth of light, clamped to what the active
            // format allows. Longer than the frame interval and the camera
            // quietly drops below the fps it was just asked for.
            let format = device.activeFormat
            let frameInterval = CMTime(value: 1, timescale: CMTimeScale(Self.nightModeFps))
            let duration = min(max(frameInterval, format.minExposureDuration), format.maxExposureDuration)
            device.setExposureModeCustom(duration: duration, iso: format.maxISO, completionHandler: nil)
            note("low-light: ISO \(Int(format.maxISO)), exposure locked at "
                + "1/\(Int(1 / CMTimeGetSeconds(duration)))s")
        } catch {
            note("exposure change failed: \(error)")
        }
    }

    private var cameraCapturer: CameraCapturer? {
        (room.localParticipant.firstCameraVideoTrack as? LocalVideoTrack)?.capturer as? CameraCapturer
    }

    // MARK: - Capture health (baby)
    //
    // The SDK has no interruption or lifecycle handling of its own for capture
    // (checked against its sources: the capturer is started and stopped by
    // publish calls and by nothing else). A call, Siri, an alarm or a trip
    // through the background can leave the camera stopped and the mic's
    // recording dead with the publication looking perfectly healthy — which is
    // why health is measured from frames and PCM actually arriving, never from
    // what the SDK says it published.

    /// Follows the two local tracks and keeps the "seconds since anything
    /// arrived" clocks on them.
    private func watchLocalCapture() {
        let participant = room.localParticipant

        let cameraTrack = participant.firstCameraVideoTrack
        if let cameraTrack, watchedCameraTrack !== cameraTrack {
            (watchedCameraTrack as? VideoTrack)?.remove(videoRenderer: localFrameWatch)
            cameraTrack.add(videoRenderer: localFrameWatch)
            watchedCameraTrack = cameraTrack
            localFrameWatch.reset()
            note("watching local camera frames")
        } else if cameraTrack == nil, watchedCameraTrack != nil {
            (watchedCameraTrack as? VideoTrack)?.remove(videoRenderer: localFrameWatch)
            watchedCameraTrack = nil
            localFrameWatch.reset()
        }

        let micTrack = participant.firstAudioTrack
        if let micTrack, watchedMicTrack !== micTrack {
            (watchedMicTrack as? AudioTrackProtocol)?.remove(audioRenderer: localAudioWatch)
            micTrack.add(audioRenderer: localAudioWatch)
            watchedMicTrack = micTrack
            localAudioWatch.reset()
            note("watching local mic audio")
        } else if micTrack == nil, watchedMicTrack != nil {
            (watchedMicTrack as? AudioTrackProtocol)?.remove(audioRenderer: localAudioWatch)
            watchedMicTrack = nil
            localAudioWatch.reset()
        }

        // Expected = this device wants to publish, over a room that exists, and
        // either the track is live or trying to get it there has already
        // failed. A publish still running is the one thing not judged, since it
        // is by definition mid-answer — but a publish that *threw* is not
        // mid-anything, and treating it as pending is what hid a denied camera
        // twice over (device 2026-08-02).
        let isPublishingWanted = room.connectionState == .connected && wantsPublish
        let isCameraPending = publishWork != nil || captureWork != nil
        let isMicPending = publishWork != nil || micWork != nil
        isCapturingVideo = isPublishingWanted && !wantsVideoPaused
            && (participant.isCameraEnabled() || cameraPublishFailedAt != nil || !isCameraPending)
        isCapturingAudio = isPublishingWanted
            && (participant.isMicrophoneEnabled() || micPublishFailedAt != nil || !isMicPending)
        localVideoSilence = localFrameWatch.silence()
        localAudioSilence = localAudioWatch.silence()
        readLocalVideoStats(cameraTrack)
    }

    /// Every simulcast layer this device is publishing — including the ones
    /// encoding nothing, which are the interesting ones — plus what the camera
    /// is actually feeding the encoder. Read from the local track's own stats:
    /// the publisher's account of itself, against the parent's account of what
    /// arrives.
    ///
    /// A layer that exists but reads 0×0 is WebRTC declining to encode it; a
    /// capture size that is already small is a different bug in a different
    /// place. Those two need opposite fixes, so both numbers are on screen.
    private func readLocalVideoStats(_ track: VideoTrack?) {
        guard let track, let streams = track.statistics?.outboundRtpStream, !streams.isEmpty else {
            localVideoLayers = "—"
            localVideoLimit = "—"
            return
        }

        let capture = track.dimensions.map { "cap \($0.width)×\($0.height)" } ?? "cap —"
        let layers = streams
            .sorted { ($0.frameWidth ?? 0) > ($1.frameWidth ?? 0) }
            .map { stream in
                let rid = stream.rid ?? "-"
                let width = stream.frameWidth ?? 0
                let height = stream.frameHeight ?? 0
                let fps = Int(stream.framesPerSecond ?? 0)
                return "\(rid)\(width)×\(height)@\(fps)\(stream.active == false ? "!" : "")"
            }
            .joined(separator: " ")

        let summary = "\(capture) · \(layers)"
        if summary != localVideoLayers {
            // In the log as well as on screen: the footer is read after the
            // fact on a phone in another room, and a line that scrolled past is
            // still a line that was recorded.
            note("publishing \(summary)")
            localVideoLayers = summary
        }

        localVideoLimit = streams
            .compactMap(\.qualityLimitationReason)
            .first { $0 != .none }?
            .rawValue ?? "none"
    }

    /// Bring the camera back. Escalates with the attempt count the policy hands
    /// over: a capturer restart first — it costs nothing and fixes the common
    /// case — and a republish once restarting has plainly not worked. Serialised
    /// through the same `captureWork` token as every other camera change, so a
    /// recovery can never run against a flip or a low-light restart.
    func restartCameraCapture(attempt: Int) {
        guard role == .baby, wantsPublish, !wantsVideoPaused,
              room.connectionState == .connected,
              captureWork == nil, publishWork == nil else { return }
        let participant = room.localParticipant

        captureWork = Task { [weak self] in
            guard let self else { return }
            defer { captureWork = nil }

            // Each rung rebuilds the capture session, so `reconcileCapture`
            // gets one fresh attempt against whatever comes up — bounded by
            // this ladder's own backoff, never by the poll.
            defer { attemptedCameraChange = nil }

            if attempt < 2, let capturer = cameraCapturer {
                note("camera recovery \(attempt + 1) — restarting capture")
                do {
                    try await capturer.restartCapture()
                } catch {
                    note("camera restart failed: \(error)")
                }
                // A restarted capture session is a new one: the low-light
                // processor and the exposure lock belong to whichever session
                // ends up running, and the next poll re-applies them.
                return
            }

            note("camera recovery \(attempt + 1) — republishing the camera track")
            do {
                try await participant.setCamera(enabled: false)
                // Wanted options, not defaults: a recovery that brings the
                // camera back rear while front is wanted hands the poll a
                // restart to do — the other half of the rear/front loop.
                try await participant.setCamera(enabled: true,
                                                captureOptions: wantedCaptureOptions)
                cameraPublishFailedAt = nil
                note("camera republished")
            } catch {
                cameraPublishFailedAt = Date()
                note("camera republish failed (\(CameraPermission.label)): \(error)")
            }
            isPublishing = !participant.trackPublications.isEmpty
        }
    }

    /// Bring the mic back, escalating the same way. The first two rungs are the
    /// audio-engine restarts the watchdog already proved on device — the third
    /// renegotiates, which is the expensive one and so goes last.
    func restartMicCapture(attempt: Int) {
        guard role == .baby, wantsPublish,
              room.connectionState == .connected,
              micWork == nil, publishWork == nil else { return }
        let participant = room.localParticipant

        micWork = Task { [weak self] in
            guard let self else { return }
            defer { micWork = nil }

            switch attempt {
            case 0:
                note("mic recovery 1 — cycling the audio engine")
                do {
                    try AudioManager.shared.setEngineAvailability(.none)
                    try AudioManager.shared.setEngineAvailability(.default)
                } catch {
                    note("engine cycle failed: \(error)")
                }
            case 1:
                note("mic recovery 2 — restarting local recording")
                do {
                    try AudioManager.shared.stopLocalRecording()
                    try AudioManager.shared.startLocalRecording()
                } catch {
                    note("local recording restart failed: \(error)")
                }
            default:
                note("mic recovery \(attempt + 1) — republishing the mic track")
                do {
                    try await participant.setMicrophone(enabled: false)
                    try await participant.setMicrophone(enabled: true)
                    micPublishFailedAt = nil
                    note("mic republished")
                } catch {
                    micPublishFailedAt = Date()
                    note("mic republish failed (\(MicPermission.label)): \(error)")
                }
                isPublishing = !participant.trackPublications.isEmpty
            }
        }
    }

    // MARK: - Talk-back (parent)

    /// Press-and-hold: the mic is live only while the parent holds the button
    /// (decisions.md — nobody holds a hot mic in their bedroom all night).
    ///
    /// A release *mutes* the track, which stops the capture — recording
    /// indicator out, audio session back to playback — and a press unmutes.
    /// The publish itself (the one renegotiation) happens at session start via
    /// `prewarmTalkback`, not on the first press: on device the first press
    /// paid for track creation, renegotiation and the baby's subscribe, and a
    /// short first utterance vanished into that setup (found on TestFlight
    /// 2026-08-03 — "the first press doesn't work, the second does").
    func setTalkingBack(_ talking: Bool) {
        guard role == .parent, wantsTalkback != talking else { return }
        wantsTalkback = talking
        note(talking ? "talk-back held — mic live" : "talk-back released — mic muted")
        reconcileTalkback()
    }

    /// Parent, at session start (mic permission already granted): publish the
    /// mic now, muted, so the first press is an unmute like every other. The
    /// publication then lives as long as the room connection — Stop keeps it,
    /// muted and captureless, so the next session's first press is instant too.
    func prewarmTalkback() {
        guard role == .parent, !wantsMicPublished else { return }
        wantsMicPublished = true
        note("pre-publishing mic (muted) — first talk-back press must only unmute")
        reconcileTalkback()
    }

    private func reconcileTalkback() {
        guard role == .parent, micWork == nil else { return }
        let participant = room.localParticipant
        let hasMic = participant.audioTracks.contains { $0.source == .microphone }

        guard wantsTalkback || wantsMicPublished else {
            isTalkingBack = false
            return
        }
        if hasMic, participant.isMicrophoneEnabled() == wantsTalkback {
            isTalkingBack = wantsTalkback
            return
        }

        // No publication yet → enable regardless of the button: enabling is
        // what publishes, and it must happen now rather than under a press.
        // The re-reconcile below mutes it straight back if the button is up —
        // the SDK runs both on one serial queue, so the gap is milliseconds
        // and the baby's playout (its own subscribe) starts far later.
        let enable = wantsTalkback || !hasMic

        micWork = Task { [weak self] in
            guard let self else { return }
            do {
                try await participant.setMicrophone(enabled: enable)
            } catch {
                note("talk-back failed: \(error)")
                // A failed pre-publish must not retry forever from the poll —
                // give it up; the next press then publishes as it used to,
                // which is the old behaviour, not a new failure.
                if !hasMic { wantsMicPublished = false }
            }
            isTalkingBack = participant.isMicrophoneEnabled()
            micWork = nil
            // The button is often released before the publish finishes — a
            // half-second hold must not leave the mic open. This same re-run
            // is what mutes a fresh pre-publish back down.
            reconcileTalkback()
        }
    }

    // MARK: - Subscribing (parent)

    /// Parent intent, not an action: the poll subscribes whatever exists now and
    /// whatever appears later. Poll-don't-subscribe, same as the stats.
    func setWantsMedia(_ wanted: Bool) {
        guard wantsMedia != wanted else { return }
        wantsMedia = wanted
        note(wanted ? "subscribing to media" : "unsubscribing from media")
        reconcileSubscriptions()
    }

    /// Ladder intent, parent side: stop the SFU forwarding video while audio
    /// stays. A track *setting* (`set(enabled:)`), deliberately not an
    /// unsubscribe: unsubscribing removes the transceiver, which renegotiates
    /// the connection — and that renegotiation killed audio playout for good on
    /// device (bytes still arriving, engine dead, level 0.00). Disabling
    /// forwarding touches nothing but what the server sends. Local by design —
    /// no command crosses the failing link.
    func setWantsVideo(_ wanted: Bool) {
        guard wantsVideo != wanted else { return }
        wantsVideo = wanted
        note(wanted ? "asking SFU to forward video again" : "asking SFU to stop video — audio stays")
        reconcileSubscriptions()
    }

    /// Mutes the *stream*, never the alarm. This zeroes the remote track's playout
    /// gain; the alarm is a local player on the same held audio session and cannot
    /// be reached from here.
    func setStreamAudioMuted(_ muted: Bool) {
        isStreamAudioMuted = muted
        applyStreamVolume()
    }

    private func reconcileSubscriptions() {
        guard role == .parent, subscriptionWork == nil else { return }

        let wantsMediaNow = wantsMedia
        let wantsVideoNow = wantsVideo

        // Subscription follows the media intent alone, every kind — the ladder
        // never unsubscribes anything (see setWantsVideo). Forwarding follows
        // the video intent, video tracks only, and can only be set on a track
        // that is already subscribed (the SDK throws otherwise) — one just
        // subscribed is picked up by the next poll.
        let subscriptions = remotePublications.filter { $0.isSubscribed != wantsMediaNow }
        let forwarding = wantsMediaNow
            ? remotePublications.filter {
                $0.kind == .video && $0.isSubscribed && $0.isEnabled != wantsVideoNow
            }
            : []

        // Asked for on the poll rather than at the moment of subscribing: the
        // SDK refuses to set quality on a track that is not subscribed *yet*,
        // and right after asking to subscribe it never is. This retries until
        // it takes, once per track, and forgets a track that goes away — a
        // fresh subscription resets the SDK's settings back to `.low` and has
        // to be asked again.
        let subscribedVideo = remotePublications.filter { $0.kind == .video && $0.isSubscribed }
        qualityAsserted.formIntersection(Set(subscribedVideo.map(\.sid.stringValue)))
        let quality = wantsMediaNow
            ? subscribedVideo.filter { !qualityAsserted.contains($0.sid.stringValue) }
            : []

        guard !subscriptions.isEmpty || !forwarding.isEmpty || !quality.isEmpty else { return }

        subscriptionWork = Task { [weak self] in
            guard let self else { return }
            for publication in subscriptions {
                try? await publication.set(subscribed: wantsMediaNow)
            }
            for publication in forwarding {
                try? await publication.set(enabled: wantsVideoNow)
            }
            for publication in quality {
                await askForFullQuality(publication)
            }
            subscriptionWork = nil
        }
    }

    /// Tell the SFU this device can take the top simulcast layer.
    ///
    /// Not optional politeness — the SDK's `TrackSettings` default is
    /// `videoQuality: .low` (its own sources), and those settings are pushed to
    /// the server the first time *anything* touches them. The ladder toggling
    /// forwarding does exactly that, so one degradation event pinned this
    /// parent to the smallest layer for the rest of the session while the
    /// nursery went on publishing 480×640: the "Reduced video quality" chip
    /// that never cleared (measured on device 2026-08-02 — the baby's own
    /// outbound stats showed the full layer leaving while 180×240 arrived).
    ///
    /// It is a signalling message, not a renegotiation — nothing about the
    /// audio path is touched — and a cap rather than a demand: the server still
    /// drops to a lower layer when the link can't carry this one. The SDK
    /// no-ops it once it holds.
    private func askForFullQuality(_ publication: RemoteTrackPublication) async {
        do {
            try await publication.set(videoQuality: .high)
            qualityAsserted.insert(publication.sid.stringValue)
            didWarnAboutQuality = false
            note("asked the SFU for the full video layer")
        } catch {
            // Once, not once a second: this fails on every poll until the
            // subscription completes, and a log that scrolls itself is no log.
            guard !didWarnAboutQuality else { return }
            didWarnAboutQuality = true
            note("could not ask for full quality yet: \(error)")
        }
    }

    private func applyStreamVolume() {
        let volume: Double = isStreamAudioMuted ? 0 : 1
        for participant in room.remoteParticipants.values {
            (participant.firstAudioTrack as? RemoteAudioTrack)?.volume = volume
        }
    }

    private var remotePublications: [RemoteTrackPublication] {
        room.remoteParticipants.values
            .flatMap(\.trackPublications.values)
            .compactMap { $0 as? RemoteTrackPublication }
    }

    // MARK: - Data channel

    /// SPEC: the channel is ordered+reliable — every command must arrive.
    func send(_ message: ControlMessage) async throws {
        guard let data = message.encoded() else { return }
        try await room.localParticipant.publish(data: data, options: DataPublishOptions(reliable: true))
        note("sent \(message.logLabel)")
    }

    fileprivate func receive(_ data: Data, from sender: String) {
        guard let message = ControlMessage(data) else { return }
        note("recv \(message.logLabel)")
        onMessage?(message, sender)
    }

    fileprivate func noteSubscriberConfirmed() {
        guard !didConfirmSubscriber else { return }
        didConfirmSubscriber = true
        note("SFU: a remote subscribed to our track")
    }

    // MARK: - Polling
    //
    // The SDK refreshes `track.statistics` on its own 1s timer, so this reads rather
    // than subscribes — every reading in one place, no delegate hops off the main actor.

    func startPolling() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.poll()
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        // The sound graphic needs a faster clock than the stats do; a level that
        // steps twice a second reads as a broken animation, not as a quiet room.
        levelTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.levels.value = self?.levelMeter.takePeak() ?? 0
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
        levelTask?.cancel()
        levelTask = nil
    }

    private func poll() {
        let state = room.connectionState
        let label = Self.label(for: state)
        if label != connectionState {
            note("state → \(label)")
            connectionState = label
            // A room that just came back deserves one clean publish attempt:
            // whatever threw against the old connection says nothing about this
            // one, and the retry ladder is a slow way to rediscover that.
            if state == .connected {
                cameraPublishFailedAt = nil
                micPublishFailedAt = nil
            }
        }
        isConnected = state == .connected
        isReconnecting = state == .reconnecting
        isDisconnected = state == .disconnected
        isAudioEngineRunning = AudioManager.shared.isEngineRunning

        let session = AVAudioSession.sharedInstance()
        audioRoute = session.currentRoute.outputs.first?.portName ?? "none"
        audioCategory = session.category.rawValue
            .replacingOccurrences(of: "AVAudioSessionCategory", with: "")

        let identities = room.remoteParticipants.values
            .compactMap { $0.identity?.stringValue }
            .sorted()
        if identities != remoteIdentities {
            note(identities.isEmpty ? "room empty" : "in room: \(identities.joined(separator: ", "))")
            remoteIdentities = identities
        }

        let remote = room.remoteParticipants.values.first
        localTrack = room.localParticipant.firstCameraVideoTrack
        remoteTrack = remote?.firstCameraVideoTrack
        isPublishing = !room.localParticipant.trackPublications.isEmpty
        isSubscribed = remotePublications.contains(where: \.isSubscribed)

        // Read off the capture that is actually running rather than off the
        // intent: a republish hands back a capturer built from the room
        // defaults, and a label still claiming low-light while a fresh camera
        // runs at 15fps is exactly the kind of lie the indicators avoid
        // elsewhere. Frame rate is the tell — it is the half of low-light mode
        // that every camera supports.
        let capturer = cameraCapturer
        isUsingFrontCamera = capturer?.position == .front
        isNightMode = capturer?.options.fps == Self.nightModeFps

        // Either leg being poor degrades what this side experiences, so the
        // machine gets the worse of the two. Changes are logged — a degradation
        // chip that outlives a good connection is diagnosed from these lines.
        let own = Self.mapQuality(room.localParticipant.connectionQuality)
        if own != ownLinkQuality {
            note("own leg → \(own.label)")
            ownLinkQuality = own
        }
        let quality = Self.worseLink(
            own,
            Self.mapQuality(remote?.connectionQuality ?? .unknown)
        )
        if quality != linkQuality {
            note("quality → \(quality.label)")
            linkQuality = quality
        }

        reconcilePublishing()
        reconcileCapture()
        reconcileSubscriptions()
        reconcileTalkback()
        applyStreamVolume()
        if role == .baby { watchLocalCapture() }

        let audioTrack = remote?.firstAudioTrack
        meter(audioTrack)
        readAudioStats(audioTrack)
        readVideoStats(remoteTrack)
        captureLastFrame(remoteTrack)
        updateSilenceClock()
        watchdogAudioEngine()
        checkReclaim(now: Date())

        let isLevelLive = levelMeter.isLive()
        if isLevelLive != isReceivingAudioLevel { isReceivingAudioLevel = isLevelLive }
    }

    /// Bytes arriving on a live remote audio track while the engine is stopped,
    /// held 3s to skip transients, kicked at most every 10s. Availability
    /// off→on is the SDK's documented restart: pending playout requests are
    /// honored on re-enable. If the kick fails (a phone call owns the session),
    /// it logs and tries again — recovery must never need a tap.
    private func watchdogAudioEngine() {
        // A call owns the session; kicking the engine against it can only fail.
        // The reclaim path takes over the moment the interruption ends.
        guard !isCallInterrupted else {
            engineDeadSince = nil
            return
        }
        let isDead = meteredTrack != nil
            && audioBytesPerSecond > 0
            && !AudioManager.shared.isEngineRunning
        guard isDead else {
            engineDeadSince = nil
            return
        }

        let now = Date()
        guard let since = engineDeadSince else {
            engineDeadSince = now
            return
        }
        guard now.timeIntervalSince(since) >= 3,
              now.timeIntervalSince(lastEngineKickAt ?? .distantPast) >= 10
        else { return }

        lastEngineKickAt = now
        note("audio bytes flowing but engine stopped — restarting engine")
        do {
            try AudioManager.shared.setEngineAvailability(.none)
            try AudioManager.shared.setEngineAvailability(.default)
        } catch {
            note("engine restart failed: \(error)")
        }
    }

    // MARK: - Audio session interruptions + routes (slice 9)
    //
    // The SDK has no interruption handling of its own (verified against its
    // sources — it configures the session only on engine-state transitions),
    // so a phone call ends with the session deactivated and nothing to pick it
    // back up. This is that pickup.

    private func observeAudioSession() {
        let center = NotificationCenter.default
        center.addObserver(forName: AVAudioSession.interruptionNotification,
                           object: nil, queue: .main) { [weak self] notification in
            guard let info = notification.userInfo,
                  let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            Task { @MainActor in self?.handleInterruption(type) }
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification,
                           object: nil, queue: .main) { [weak self] notification in
            guard let info = notification.userInfo,
                  let raw = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
            Task { @MainActor in self?.handleRouteChange(reason) }
        }
    }

    private func handleInterruption(_ type: AVAudioSession.InterruptionType) {
        switch type {
        case .began:
            note("audio session taken — call or another app")
            isCallInterrupted = true
            didReclaimFail = false
            reclaimDeadline = nil
            engineDeadSince = nil
        case .ended:
            note("interruption ended — reclaiming the audio session")
            isCallInterrupted = false
            reclaimAudioSession()
            resumeCaptureAfterInterruption()
        @unknown default:
            break
        }
    }

    /// SPEC, baby side: on interruption-end reactivate the session, resume
    /// capture, republish — all automatic, because the device is unattended and
    /// recovery can never require a tap in the nursery. iOS also takes the
    /// *capture* session during a call, and hands neither back.
    ///
    /// Only the camera is restarted here. The mic rides its health watchdog
    /// three seconds behind, deliberately: the reclaim above may already have
    /// cycled the engine, and two engine restarts inside a second is how you
    /// turn a recovery into an outage.
    private func resumeCaptureAfterInterruption() {
        guard role == .baby, wantsPublish else { return }
        note("interruption ended — resuming nursery capture")
        restartCameraCapture(attempt: 0)
    }

    /// SPEC: call ends → reclaim the session and resume with no tap. iOS hands
    /// the session back deactivated; reactivate it, then cycle the engine so
    /// pending playout requests are honored — the watchdog's proven restart.
    /// Resumed regardless of the notification's shouldResume hint: a monitor
    /// that stays quiet because iOS didn't suggest resuming is a silent death.
    private func reclaimAudioSession() {
        guard playbackHold != nil else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            note("audio session reactivated")
        } catch {
            note("audio session reactivate failed: \(error)")
        }
        if !AudioManager.shared.isEngineRunning {
            do {
                try AudioManager.shared.setEngineAvailability(.none)
                try AudioManager.shared.setEngineAvailability(.default)
            } catch {
                note("engine restart failed: \(error)")
            }
        }
        reclaimDeadline = Date().addingTimeInterval(Self.reclaimGrace)
    }

    /// After an interruption the session is on probation: bytes arriving with
    /// the engine still stopped past the grace is a failed reclaim — audio is
    /// silently dead, exactly what the Mic failed treatment exists for. The
    /// watchdog keeps retrying behind it; success clears the flag.
    private func checkReclaim(now: Date) {
        guard !isCallInterrupted, reclaimDeadline != nil || didReclaimFail else { return }
        let isPlaybackDead = meteredTrack != nil
            && audioBytesPerSecond > 0
            && !AudioManager.shared.isEngineRunning

        if !isPlaybackDead {
            reclaimDeadline = nil
            if didReclaimFail {
                didReclaimFail = false
                note("audio playback recovered")
            }
        } else if let deadline = reclaimDeadline, now >= deadline, !didReclaimFail {
            didReclaimFail = true
            note("RECLAIM FAILED — can't play audio on this device")
        }
    }

    /// SPEC: AirPods die, headphones unplugged → continue on the loudest route,
    /// speaker included, never a silent pause. iOS falls back to the earpiece
    /// under `.playAndRecord`; a monitor whispering into nobody's ear is the
    /// silent pause by another name.
    private func handleRouteChange(_ reason: AVAudioSession.RouteChangeReason) {
        let session = AVAudioSession.sharedInstance()
        let outputs = session.currentRoute.outputs.map(\.portName).joined(separator: ", ")
        note("route change (\(Self.label(for: reason))): now \(outputs)")

        guard reason == .oldDeviceUnavailable else { return }
        if session.currentRoute.outputs.contains(where: { $0.portType == .builtInReceiver }) {
            do {
                try session.overrideOutputAudioPort(.speaker)
                note("route fell back to the earpiece — forced to speaker")
            } catch {
                note("speaker override failed: \(error)")
            }
        }
    }

    private static func label(for reason: AVAudioSession.RouteChangeReason) -> String {
        switch reason {
        case .newDeviceAvailable: "new device"
        case .oldDeviceUnavailable: "device gone"
        case .categoryChange: "category change"
        case .override: "override"
        case .wakeFromSleep: "wake"
        case .noSuitableRouteForCategory: "no suitable route"
        case .routeConfigurationChange: "config change"
        default: "unknown"
        }
    }

    private static func mapQuality(_ quality: ConnectionQuality) -> LinkQuality {
        switch quality {
        case .unknown: .unknown
        case .lost: .lost
        case .poor: .poor
        case .good: .good
        case .excellent: .excellent
        }
    }

    private static func worseLink(_ a: LinkQuality, _ b: LinkQuality) -> LinkQuality {
        if a == .unknown { return b }
        if b == .unknown { return a }
        return a.rank <= b.rank ? a : b
    }

    private static func label(for state: ConnectionState) -> String {
        switch state {
        case .disconnected: "disconnected"
        case .connecting: "connecting"
        case .reconnecting: "reconnecting"
        case .connected: "connected"
        case .disconnecting: "disconnecting"
        }
    }

    /// Follows the remote audio track across unpublish/republish cycles — a meter
    /// left attached to a dead track reads a flat zero and looks exactly like silence.
    private func meter(_ track: AudioTrack?) {
        guard let track else {
            if meteredTrack != nil {
                meteredTrack = nil
                levels.value = 0
                note("meter detached — no remote audio track")
            }
            return
        }

        guard meteredTrack !== track else { return }
        (meteredTrack as? AudioTrackProtocol)?.remove(audioRenderer: levelMeter)
        track.add(audioRenderer: levelMeter)
        meteredTrack = track
        note("meter attached to remote audio")
    }

    /// In a silent room Opus DTX stops sending speech; comfort-noise keepalives still
    /// nudge `bytesReceived` well inside the 3s interrupted window (measured 113 B/s).
    private func readAudioStats(_ track: AudioTrack?) {
        guard let stream = track?.statistics?.inboundRtpStream.first else { return }
        let bytes = stream.bytesReceived ?? 0
        audioPackets = stream.packetsReceived ?? 0

        let now = Date()
        if bytes < lastAudioBytes {
            // A fresh RTP stream — republished track after an outage, or an ICE
            // restart — counts from zero again. Without this, "bytes increased"
            // waits for the new counter to pass the old stream's total: measured
            // on device as minutes of "Connection lost" over moving video.
            lastAudioBytes = bytes
            lastAudioBytesAt = now
            audioBytesPerSecond = 0
            // A non-zero counter on a brand-new stream is real arrived audio; a
            // zero one is just an empty stream and proves nothing yet.
            if bytes > 0 { lastAudioIncrease = now }
        } else if bytes > lastAudioBytes {
            let elapsed = now.timeIntervalSince(lastAudioBytesAt)
            if elapsed > 0.1 {
                audioBytesPerSecond = Int(Double(bytes - lastAudioBytes) / elapsed)
            }
            lastAudioBytes = bytes
            lastAudioBytesAt = now
            lastAudioIncrease = now
        }
        audioBytes = bytes
    }

    /// Runs whether or not a remote audio track still exists. The participant vanishing
    /// is one of the ways media goes absent, so keeping this inside `readAudioStats`
    /// froze the clock at the exact moment the alarm needs it to keep counting.
    private func updateSilenceClock() {
        guard let last = lastAudioIncrease else { return }
        let elapsed = Date().timeIntervalSince(last)
        secondsSinceAudio = Int(elapsed)
        audioSilence = elapsed
    }

    /// Keeps `lastFrame` roughly a second behind live video, so the moment the
    /// stream dies there is an honest recent frame to dim. Never cleared when the
    /// track goes — that gap is exactly when it's needed.
    private func captureLastFrame(_ track: VideoTrack?) {
        if let track, frameStoreTrack !== track {
            (frameStoreTrack as? VideoTrack)?.remove(videoRenderer: frameStore)
            track.add(videoRenderer: frameStore)
            frameStoreTrack = track
        }

        let (buffer, revision) = frameStore.latest()
        guard revision != lastFrameRevision, let buffer else { return }
        lastFrameRevision = revision
        if let image = Self.image(from: buffer) {
            lastFrame = image
        }
    }

    private static let frameContext = CIContext()

    private static func image(from buffer: CVPixelBuffer) -> UIImage? {
        let ciImage = CIImage(cvPixelBuffer: buffer)
        guard let cgImage = frameContext.createCGImage(ciImage, from: ciImage.extent) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }

    private func readVideoStats(_ track: VideoTrack?) {
        guard let stream = track?.statistics?.inboundRtpStream.first else {
            videoFPS = 0
            videoResolution = "—"
            isVideoReduced = false
            return
        }
        videoBytes = stream.bytesReceived ?? 0
        videoFPS = stream.framesPerSecond ?? 0
        if let width = stream.frameWidth, let height = stream.frameHeight, width > 0 {
            videoResolution = "\(width)×\(height)"
        }

        // Live frames below the published 640×480 = the SFU lowered the layer.
        // The fps gate keeps a stale frame size from counting after forwarding
        // stops or the stream dies.
        let maxDimension = max(stream.frameWidth ?? 0, stream.frameHeight ?? 0)
        isVideoReduced = videoFPS > 0 && maxDimension > 0 && maxDimension <= 480
    }

    private func resetMediaTracking() {
        lastAudioBytes = 0
        lastAudioIncrease = nil
        secondsSinceAudio = nil
        audioSilence = nil
        audioBytes = 0
        audioPackets = 0
        audioBytesPerSecond = 0
        videoBytes = 0
        videoFPS = 0
        videoResolution = "—"
        levels.value = 0
        isSubscribed = false
        isPublishing = false
        isTalkingBack = false
        didConfirmSubscriber = false
        linkQuality = .unknown
        ownLinkQuality = .unknown
        isVideoReduced = false
        qualityAsserted.removeAll()
        didWarnAboutQuality = false
        isCapturingVideo = false
        isCapturingAudio = false
        cameraPublishFailedAt = nil
        micPublishFailedAt = nil
        localVideoSilence = nil
        localAudioSilence = nil
        localFrameWatch.reset()
        localAudioWatch.reset()
        // lastFrame survives on purpose — it's the "last frame, dimmed".
    }

    // MARK: - Video, handed out as opaque views so callers stay LiveKit-free

    var localPreview: AnyView? {
        localTrack.map { AnyView(SwiftUIVideoView($0, layoutMode: .fill)) }
    }

    var remotePreview: AnyView? {
        remoteTrack.map { AnyView(SwiftUIVideoView($0, layoutMode: .fill)) }
    }

    // MARK: - Event log
    //
    // On screen because the interesting behaviour happens with the phone locked; you
    // read back what happened after unlocking. Newest first so nothing needs scrolling.

    /// The session layer's way into the same on-device log. One log, one clock —
    /// correlating two of them on a phone you can't attach a debugger to is exactly
    /// the kind of thing that costs a test round.
    func log(_ message: String) {
        note(message)
    }

    private func note(_ message: String) {
        let stamp = Self.clock.string(from: Date())
        events.insert("\(stamp)  \(message)", at: 0)
        if events.count > 60 { events.removeLast() }
        print("[transport] \(stamp) \(message)")
    }

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
}

// MARK: - Room events

extension TransportService: RoomDelegate {
    nonisolated func room(_ room: Room, participant: RemoteParticipant?,
                          didReceiveData data: Data, forTopic topic: String,
                          encryptionType: EncryptionType)
    {
        let sender = participant?.identity?.stringValue ?? "unknown"
        Task { @MainActor in
            self.receive(data, from: sender)
        }
    }

    /// Fires when the SFU reports that someone subscribed to one of our published
    /// tracks. There is no matching unsubscribe signal and no participant identity
    /// attached, so this is evidence, not state.
    nonisolated func room(_ room: Room, participant: LocalParticipant,
                          remoteDidSubscribeTrack publication: LocalTrackPublication)
    {
        Task { @MainActor in
            self.noteSubscriberConfirmed()
        }
    }
}

// MARK: - Last video frame

/// Holds the newest decoded frame, throttled to one a second — the poll turns it
/// into the dimmed still the interrupted treatments show. Same off-main-thread,
/// lock-guarded shape as the audio level reader below.
private final class RemoteFrameStore: NSObject, VideoRenderer, @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: CVPixelBuffer?
    private var revision = 0
    private var lastStoredAt = Date.distantPast

    /// Invisible to AdaptiveStream on purpose: a bookkeeping renderer must never
    /// count as a viewer, or it could hold a video layer open on its own.
    @MainActor var isAdaptiveStreamEnabled: Bool { false }
    @MainActor var adaptiveStreamSize: CGSize { .zero }

    nonisolated func render(frame: VideoFrame) {
        let now = Date()
        lock.lock()
        let due = now.timeIntervalSince(lastStoredAt) >= 1
        if due { lastStoredAt = now }
        lock.unlock()
        guard due, let pixelBuffer = frame.toCVPixelBuffer() else { return }

        lock.lock()
        buffer = pixelBuffer
        revision += 1
        lock.unlock()
    }

    func latest() -> (CVPixelBuffer?, Int) {
        lock.lock()
        defer { lock.unlock() }
        return (buffer, revision)
    }
}

// MARK: - Local capture watch

/// Notices that something arrived, and when. Attached to this device's *own*
/// camera and mic tracks: the only trustworthy answer to "is the nursery
/// capturing?" is a frame or a buffer turning up, since every failure worth
/// recovering from leaves the SDK's own state looking healthy.
///
/// One class for both because the question is identical; only the protocol it
/// answers through differs.
private final class CaptureWatch: NSObject, VideoRenderer, AudioRenderer, @unchecked Sendable {
    private let lock = NSLock()
    private var lastArrivedAt: Date?

    /// Invisible to AdaptiveStream, like the frame store: a bookkeeping
    /// renderer must never count as a viewer.
    @MainActor var isAdaptiveStreamEnabled: Bool { false }
    @MainActor var adaptiveStreamSize: CGSize { .zero }

    /// `nil` until something has arrived at all — which the policy treats as a
    /// failure once the start grace has passed, because a camera that never
    /// opened is exactly as dead as one that stopped.
    func silence(at now: Date = Date()) -> TimeInterval? {
        lock.lock()
        defer { lock.unlock() }
        return lastArrivedAt.map { now.timeIntervalSince($0) }
    }

    func reset() {
        lock.lock()
        lastArrivedAt = nil
        lock.unlock()
    }

    private func arrived() {
        let now = Date()
        lock.lock()
        lastArrivedAt = now
        lock.unlock()
    }

    nonisolated func render(frame _: VideoFrame) {
        arrived()
    }

    func render(pcmBuffer: AVAudioPCMBuffer) {
        guard pcmBuffer.frameLength > 0 else { return }
        arrived()
    }
}

// MARK: - Low-light frame processing

/// SPEC's "contrast lift" — the part of low-light mode that no capture setting
/// can do. Dropping most of the colour goes with it: at maximum ISO the chroma
/// is sensor noise rather than information, and noise reads as motion to the
/// encoder and burns the bitrate audio needs (decisions.md).
///
/// **Lift, in that order, is the whole point.** A plain contrast increase is
/// wrong here and was wrong on device: Core Image pivots contrast around
/// mid-grey, so on a nearly black frame every pixel is pushed *down* — the
/// filter that was meant to reveal the room made it darker. Shadows are raised
/// first (exposure, then gamma), and only then is contrast touched, gently.
///
/// Attached to the capturer only while the mode is on, so the normal path costs
/// nothing at all. Three small filters on a 640×480 frame, five times a second.
private final class LowLightProcessor: NSObject, VideoProcessor, @unchecked Sendable {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let exposure = CIFilter.exposureAdjust()
    private let gamma = CIFilter.gammaAdjust()
    private let filter = CIFilter.colorControls()
    private let lock = NSLock()
    private var buffer: CVPixelBuffer?
    private var bufferSize = CGSize.zero
    private var isForeground = true
    private var didWarnAboutSize = false

    override init() {
        super.init()
        // Constant for the life of the mode — only the image changes per frame.
        exposure.ev = 1.0 // one stop: what the sensor couldn't gather in time
        gamma.power = 0.7 // raises shadows much more than highlights
        filter.contrast = 1.1 // gentle, and applied to an already-lifted image
        filter.saturation = 0.4

        // Core Image renders on the GPU, and GPU work from a backgrounded app
        // gets the app killed. The camera stops when iOS backgrounds this
        // device, but the capture queue can still be holding one more frame on
        // the way down — passing that one through unfiltered is free.
        let center = NotificationCenter.default
        for name in [UIApplication.didEnterBackgroundNotification,
                     UIApplication.willEnterForegroundNotification]
        {
            center.addObserver(forName: name, object: nil, queue: nil) { [weak self] notification in
                self?.setForeground(notification.name == UIApplication.willEnterForegroundNotification)
            }
        }
    }

    private func setForeground(_ value: Bool) {
        lock.lock()
        isForeground = value
        lock.unlock()
    }

    /// Called on the SDK's serial capture queue, never the main actor.
    func process(frame: VideoFrame) -> VideoFrame? {
        lock.lock()
        let canRender = isForeground
        lock.unlock()
        guard canRender, let input = frame.toCVPixelBuffer() else { return frame }

        // The SDK crops and scales before it reaches here, and a cropped
        // `CVPixelBuffer` is still the full sensor frame with the crop carried
        // beside it. Filtering that would silently publish the uncropped
        // picture, so when the two disagree the frame goes through untouched.
        let width = CVPixelBufferGetWidth(input)
        let height = CVPixelBufferGetHeight(input)
        guard width == Int(frame.dimensions.width), height == Int(frame.dimensions.height) else {
            warnOnceAboutSize(bufferSize: "\(width)×\(height)", frameSize: "\(frame.dimensions.width)×\(frame.dimensions.height)")
            return frame
        }

        exposure.inputImage = CIImage(cvPixelBuffer: input)
        gamma.inputImage = exposure.outputImage
        filter.inputImage = gamma.outputImage

        guard let output = filter.outputImage,
              let target = outputBuffer(width: width, height: height)
        else { return frame }

        context.render(output, to: target)

        return VideoFrame(dimensions: frame.dimensions,
                          rotation: frame.rotation,
                          timeStampNs: frame.timeStampNs,
                          buffer: CVPixelVideoBuffer(pixelBuffer: target))
    }

    /// One buffer, reused — same as the SDK's own processors. Allocating per
    /// frame in a night-long session is how you find out what memory pressure
    /// does to a background app.
    private func outputBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        let size = CGSize(width: width, height: height)
        guard bufferSize != size || buffer == nil else { return buffer }

        var created: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
                             kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary,
                            &created)
        buffer = created
        bufferSize = size
        return buffer
    }

    private func warnOnceAboutSize(bufferSize: String, frameSize: String) {
        guard !didWarnAboutSize else { return }
        didWarnAboutSize = true
        print("[transport] low-light: frame \(frameSize) in a \(bufferSize) buffer — contrast lift skipped")
    }
}

// MARK: - Received audio level

/// 0…1, from the PCM actually being played out.
@MainActor
final class AudioLevels: ObservableObject {
    @Published fileprivate(set) var value: Float = 0
}

/// Reads the level of the audio that is actually being played out, off the audio
/// thread. Peak-since-last-read rather than instantaneous: the UI samples at a fixed
/// cadence, and a short cry between two samples must not be missed.
private final class ReceivedAudioLevel: NSObject, AudioRenderer, @unchecked Sendable {
    private let lock = NSLock()
    private var peak: Float = 0
    private var lastRenderAt = Date.distantPast

    /// PCM reached this meter within the last second — playout is really
    /// rendering, not merely subscribed. In a quiet room the engine still
    /// renders continuously (zeros and comfort noise), so this stays true;
    /// it goes false when playout itself is suspended, which is how the
    /// call-suspension notice knows the graphic would be a lie.
    func isLive(at now: Date = Date()) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return now.timeIntervalSince(lastRenderAt) < 1
    }

    func render(pcmBuffer: AVAudioPCMBuffer) {
        let frames = Int(pcmBuffer.frameLength)
        guard frames > 0 else { return }

        var sum: Float = 0
        if let samples = pcmBuffer.floatChannelData?[0] {
            for index in 0 ..< frames {
                sum += samples[index] * samples[index]
            }
        } else if let samples = pcmBuffer.int16ChannelData?[0] {
            for index in 0 ..< frames {
                let value = Float(samples[index]) / 32768
                sum += value * value
            }
        } else {
            return
        }

        let rms = (sum / Float(frames)).squareRoot()
        lock.lock()
        peak = max(peak, rms)
        lastRenderAt = Date()
        lock.unlock()
    }

    /// Amplitude is logarithmic to the ear, so the raw RMS spends its whole life in
    /// the bottom tenth of the bar. −70 dB … −10 dB mapped onto 0 … 1 instead.
    ///
    /// The floor was −50 dB and that was wrong for this product: a nursery across a
    /// room sits below it, so the meter read flat zero and looked broken. It only
    /// ever looked right in a desk test, where two phones feeding each other's
    /// speakers are far louder than anything real.
    func takePeak() -> Float {
        lock.lock()
        let value = peak
        peak = 0
        lock.unlock()

        guard value > 0 else { return 0 }
        let decibels = 20 * log10(value)
        return min(1, max(0, (decibels + 70) / 60))
    }
}
