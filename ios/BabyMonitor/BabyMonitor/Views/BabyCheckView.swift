//
//  BabyCheckView.swift
//  BabyMonitor
//
//  SPEC 3, the step between pairing and Standby: local camera preview + a live
//  mic level, rear camera by default, this device's own volume checked because
//  talk-back comes out of *this* speaker. Permission denied → explain and link
//  to iOS Settings. Confirm → Standby.
//
//  Plain AVFoundation, exactly like the QR scanner — no LiveKit, and no room
//  connection: the point of this screen is that the phone in the nursery is
//  proven before anything is published, and a check that went through the
//  session would be checking the session instead of the hardware.
//

import AVFoundation
import SwiftUI
import UIKit

// MARK: - Capture

/// Camera preview and a microphone meter on one capture session. The meter
/// comes from `AVCaptureAudioChannel`'s own power reading rather than from PCM
/// we sum ourselves: it is the same number, and nothing about this screen
/// should look like it is recording anything.
final class CameraMicCheckController: UIViewController {
    /// Set by the representable on every update so the callback never goes stale.
    var onLevel: ((Float) -> Void)?

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.vaipo.babymonitor.check-session")
    private let audioQueue = DispatchQueue(label: "com.vaipo.babymonitor.check-audio")
    private var previewLayer: AVCaptureVideoPreviewLayer?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        configureSession()
    }

    private func configureSession() {
        session.beginConfiguration()

        // SPEC: rear camera default. It is the better sensor, and a nursery
        // phone is propped facing the cot.
        if let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
           let input = try? AVCaptureDeviceInput(device: camera),
           session.canAddInput(input)
        {
            session.addInput(input)
        }

        if let microphone = AVCaptureDevice.default(for: .audio),
           let input = try? AVCaptureDeviceInput(device: microphone),
           session.canAddInput(input)
        {
            session.addInput(input)

            let output = AVCaptureAudioDataOutput()
            if session.canAddOutput(output) {
                session.addOutput(output)
                output.setSampleBufferDelegate(self, queue: audioQueue)
            }
        }

        session.commitConfiguration()
    }

    /// Built on the way in rather than once in `viewDidLoad`, because the
    /// teardown below deliberately destroys it: a screen that comes back has to
    /// come back with a picture.
    private func attachPreview() {
        guard previewLayer == nil else { return }
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        previewLayer = layer
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        attachPreview()
        // startRunning blocks; never on the main thread.
        sessionQueue.async { [session] in
            if !session.isRunning { session.startRunning() }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        releaseCapture()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Called from both, on purpose: `viewWillDisappear` is the one that
        // hands the camera back before the transport starts publishing, and
        // this is the backstop for any way off the screen that skips it.
        // `releaseCapture` is idempotent.
        releaseCapture()
    }

    /// Hands the camera and the audio session straight back: the transport
    /// starts publishing seconds after this screen is confirmed, and two
    /// capture sessions fighting over one microphone is a silent monitor.
    ///
    /// **The order is the whole point** (TestFlight crash 2026-08-03). Left to
    /// die on its own, the preview layer runs a session configuration change
    /// from its `dealloc` — main thread, inside the CATransaction commit a frame
    /// after this — and AVFoundation *raises* if `stopRunning` lands inside a
    /// configuration block. An Objective-C exception cannot be caught from
    /// Swift, so it is an abort, and on the nursery phone an abort is
    /// monitoring stopping. The layer is therefore detached here,
    /// synchronously, and the stop is enqueued only once that has finished.
    private func releaseCapture() {
        previewLayer?.session = nil
        previewLayer?.removeFromSuperlayer()
        previewLayer = nil
        sessionQueue.async { [session] in
            if session.isRunning { session.stopRunning() }
        }
    }
}

extension CameraMicCheckController: AVCaptureAudioDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(_ output: AVCaptureOutput,
                                   didOutput sampleBuffer: CMSampleBuffer,
                                   from connection: AVCaptureConnection)
    {
        // Read from the samples themselves. `AVCaptureAudioChannel`'s own power
        // meter was the first attempt and it sat at zero on device — the same
        // RMS the parent's graphic uses works, and it cannot quietly report
        // silence for a microphone that is plainly delivering.
        let level = Self.level(of: sampleBuffer)
            ?? connection.audioChannels.first.map { Self.scaled(decibels: $0.averagePowerLevel) }
        guard let level else { return }
        Task { @MainActor [weak self] in
            self?.onLevel?(level)
        }
    }

    /// RMS of one buffer, 0 … 1. `nil` only when the buffer can't be read at
    /// all, which is the caller's cue to fall back rather than to draw silence.
    private nonisolated static func level(of sampleBuffer: CMSampleBuffer) -> Float? {
        guard let description = CMSampleBufferGetFormatDescription(sampleBuffer),
              let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee
        else { return nil }

        var blockBuffer: CMBlockBuffer?
        var list = AudioBufferList()
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: &list,
            bufferListSize: MemoryLayout<AudioBufferList>.size,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        // `blockBuffer` owns the memory the list points at: it has to outlive
        // the sums below, which is the whole reason it is a named local.
        guard status == noErr, blockBuffer != nil else { return nil }

        let isFloat = format.mFormatFlags & kAudioFormatFlagIsFloat != 0
        var sum: Double = 0
        var count = 0

        for buffer in UnsafeMutableAudioBufferListPointer(&list) {
            guard let data = buffer.mData else { continue }
            let bytes = Int(buffer.mDataByteSize)
            if isFloat {
                let samples = data.assumingMemoryBound(to: Float.self)
                let frames = bytes / MemoryLayout<Float>.size
                for index in 0 ..< frames {
                    let value = Double(samples[index])
                    sum += value * value
                }
                count += frames
            } else {
                let samples = data.assumingMemoryBound(to: Int16.self)
                let frames = bytes / MemoryLayout<Int16>.size
                for index in 0 ..< frames {
                    let value = Double(samples[index]) / 32768
                    sum += value * value
                }
                count += frames
            }
        }

        guard count > 0 else { return nil }
        let rms = (sum / Double(count)).squareRoot()
        guard rms > 0 else { return 0 }
        return scaled(decibels: Float(20 * log10(rms)))
    }

    /// Same mapping as the parent's sound graphic: amplitude is logarithmic to
    /// the ear, so −70 dB … −10 dB becomes 0 … 1 rather than leaving every real
    /// sound in the bottom tenth of the bar.
    private nonisolated static func scaled(decibels: Float) -> Float {
        guard decibels.isFinite else { return 0 }
        return min(1, max(0, (decibels + 70) / 60))
    }
}

struct CameraMicCheckPreview: UIViewControllerRepresentable {
    var onLevel: (Float) -> Void

    func makeUIViewController(context: Context) -> CameraMicCheckController {
        let controller = CameraMicCheckController()
        controller.onLevel = onLevel
        return controller
    }

    func updateUIViewController(_ controller: CameraMicCheckController, context: Context) {
        controller.onLevel = onLevel
    }
}

// MARK: - Screen

struct BabyCheckView: View {
    /// The pairing this check belongs to. A new pairing mints a new id (SPEC),
    /// so re-pairing a nursery phone asks for the check again, while a relaunch
    /// of a phone that has already been checked walks straight into Standby —
    /// an unattended device must never need a tap to come back after a reboot.
    let room: String
    var onConfirm: () -> Void

    private enum Access: Equatable {
        case unknown
        case granted
        case denied
    }

    @State private var camera: Access = .unknown
    @State private var microphone: Access = .unknown
    @State private var level: Float = 0
    @State private var isVolumeTooLow = false
    /// When a buffer last reached the meter. A flat meter has to be able to say
    /// *why* it is flat — "quiet room" and "no audio arriving at all" look
    /// identical otherwise, which is how the first version of this screen shipped
    /// a meter that never moved and said nothing about it.
    @State private var lastLevelAt: Date?
    @State private var isMicSilent = false
    /// Read live like the volume, for the same reason: switching it on in iOS
    /// Settings and coming back should change the screen you were looking at.
    @State private var isGuidedAccessOn = GuidedAccess.isOn
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: Space.md) {
            VStack(spacing: Space.sm) {
                Text("Camera and microphone")
                    .font(NightType.status)

                // The second sentence is not decoration: this screen owns the
                // camera and the microphone, so the device is out of its room
                // while it is open, and a parent tapping Start would otherwise get
                // "Baby device is offline" with no idea why (seen on device).
                Text("This is what the parent device will see and hear. "
                    + "Point the camera at the cot before you continue — "
                    + "the parent device can't watch while this screen is open.")
                    .font(NightType.meta)
                    .foregroundStyle(Night.inkDim)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, Space.lg)
            }

            if camera == .unknown || microphone == .unknown {
                Spacer()
                ProgressView().tint(Night.lavender)
                Spacer()
            } else {
                cameraPane
                microphonePane
                // Reserved rather than conditional, so turning the volume up while
                // looking at the screen doesn't make everything below it jump.
                volumeWarning
                    .opacity(isVolumeTooLow ? 1 : 0)
                guidedAccessPane
                Spacer(minLength: 0)
                actions
            }
        }
        .padding(.vertical, Space.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Night.ground)
        .task {
            await requestAccess()
            // Kept live rather than read once: turning the volume up with the
            // buttons should make the warning go away while you are looking at
            // it, which is the only way to know you fixed the right thing.
            while !Task.isCancelled {
                isVolumeTooLow = MediaVolume.isBelowFloor
                isMicSilent = Date().timeIntervalSince(lastLevelAt ?? .distantPast) > 2
                isGuidedAccessOn = GuidedAccess.isOn
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    // MARK: - Panes

    /// One capture session carries both halves of the check, and it stays
    /// mounted whatever the camera permission says: with the camera denied it
    /// runs the microphone alone, which is exactly the case that most needs a
    /// working meter.
    private var cameraPane: some View {
        ZStack {
            CameraMicCheckPreview { value in
                level = value
                lastLevelAt = Date()
            }
            .opacity(camera == .granted ? 1 : 0)

            if camera != .granted {
                deniedPane(
                    icon: "camera.fill",
                    title: "Camera access is off",
                    detail: "Without it this device can send sound but no picture. "
                        + "Turn Camera on for Laylay in Settings."
                )
            }
        }
        .frame(height: 280)
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(alignment: .bottomLeading) {
            if camera == .granted {
                Label("Rear camera", systemImage: "camera.fill")
                    .font(NightType.meta)
                    .foregroundStyle(Night.onVideoInk)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(12)
            }
        }
        .padding(.horizontal, Space.md)
    }

    @ViewBuilder private var microphonePane: some View {
        if microphone == .granted {
            VStack(spacing: Space.sm) {
                MicLevelBar(level: level)
                if isMicSilent {
                    // A flat meter that says nothing is the failure this whole
                    // screen exists to catch, so it is never allowed to be the
                    // quiet option.
                    Label("No sound reaching the microphone", systemImage: "waveform.slash")
                        .font(NightType.meta)
                        .foregroundStyle(Night.peach)
                } else {
                    Text("Say something — the bars should move.")
                        .font(NightType.meta)
                        .foregroundStyle(Night.inkDim)
                }
            }
            .padding(.horizontal, Space.md)
        } else {
            deniedPane(
                icon: "mic.slash.fill",
                title: "Microphone access is off",
                detail: "Sound is what this monitor is for. Turn Microphone on "
                    + "for Laylay in Settings, then come back."
            )
        }
    }

    private func deniedPane(icon: String, title: String, detail: String) -> some View {
        VStack(spacing: Space.md) {
            Image(systemName: icon)
                .font(.system(size: 34, weight: .light))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Night.peach)
            Text(title)
                .font(NightType.statusSmall)
            Text(detail)
                .font(NightType.meta)
                .foregroundStyle(Night.inkDim)
                .multilineTextAlignment(.center)
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            .font(NightType.meta.weight(.semibold))
            .foregroundStyle(Night.ink)
            .padding(.horizontal, Space.lg)
            .padding(.vertical, 12)
            .background(.ultraThinMaterial, in: Capsule())
            .buttonStyle(.plain)
        }
        .padding(.horizontal, Space.lg)
    }

    /// SPEC: talk-back comes out of *this* phone's speaker, so the baby device
    /// has the same volume floor as the parent — the same 25%.
    private var volumeWarning: some View {
        Label("Volume too low to hear the parent", systemImage: "speaker.slash.fill")
            .font(NightType.meta)
            .foregroundStyle(Night.peach)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Night.peach.opacity(0.25), lineWidth: 0.5))
    }

    /// iOS's single-app lock, explained once at the moment it becomes relevant —
    /// this is the screen a person is standing over just before they leave the
    /// room, which is the only time anybody is going to set this up.
    ///
    /// Nothing here switches it on; the app cannot (see `GuidedAccess`). It is
    /// deliberately below the camera and the microphone, which decide whether
    /// there is a product at all, and it never blocks Confirm — a nursery phone
    /// that refuses to start monitoring until an accessibility setting is right
    /// is a worse failure than an unlocked one.
    ///
    /// The instruction here is the *one-off* half — turning the feature on in
    /// iOS Settings. The triple-click that actually locks the phone belongs on
    /// Standby, because doing it here would trap the device on a screen that
    /// holds the camera and mic, with the parent unable to watch.
    private var guidedAccessPane: some View {
        HStack(spacing: Space.md) {
            // Centred against the text rather than pinned to the first line, and
            // given real size — at 15pt beside two lines of footnote it read as a
            // bullet point, which is not what a padlock is for.
            Image(systemName: isGuidedAccessOn ? "lock.fill" : "lock.open")
                .font(.system(size: 26, weight: .light))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(isGuidedAccessOn ? Night.mint : Night.inkDim)
                .frame(width: 36)

            VStack(alignment: .leading, spacing: 5) {
                Text(isGuidedAccessOn ? "Locked to this app" : "Lock this phone to the app")
                    .font(NightType.meta.weight(.semibold))
                    .foregroundStyle(isGuidedAccessOn ? Night.mint : Night.inkDim)

                // One short sentence each. The longer version named the benefit
                // and called itself optional, which is three lines of reassurance
                // on a screen whose actual job is the camera and the microphone.
                Text(isGuidedAccessOn
                    ? "Triple-click the side button to unlock."
                    : "Turn on Guided Access in iOS Settings › Accessibility.")
                    .font(NightType.meta)
                    .foregroundStyle(Night.inkFaint)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        // Fixed, not reserved-by-opacity: both states have something to say, and
        // the off state wraps to two lines on a narrow phone. Same rule as the
        // volume warning — nothing below may jump when it flips while you watch.
        .frame(height: 58)
        .padding(.horizontal, Space.md)
    }

    @ViewBuilder private var actions: some View {
        VStack(spacing: Space.sm) {
            Button {
                Haptics.committed()
                CameraMicCheck.confirm(room: room)
                onConfirm()
            } label: {
                Text(camera == .granted ? "Looks right — continue" : "Continue with sound only")
                    .font(NightType.guidance.weight(.semibold))
                    .foregroundStyle(microphone == .granted ? Night.ground : Night.inkFaint)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(
                        microphone == .granted ? AnyShapeStyle(Night.lavender)
                            : AnyShapeStyle(.ultraThinMaterial),
                        in: Capsule()
                    )
            }
            .buttonStyle(.plain)
            // Sound is the product: a baby device with no microphone has
            // nothing to offer, so that one really does block.
            .disabled(microphone != .granted)

            // Reserved, so granting the microphone doesn't shove the button.
            Text("Grant the microphone in Settings, then reopen the app.")
                .font(NightType.meta)
                .foregroundStyle(Night.inkFaint)
                .frame(height: 18)
                .opacity(microphone == .granted ? 0 : 1)
        }
        .padding(.horizontal, Space.md)
    }

    // MARK: - Permissions

    /// Camera first, then microphone: two prompts in a row is fine here — this
    /// is the setup step, with somebody standing over the phone. It is exactly
    /// the moment SPEC reserves for asking.
    private func requestAccess() async {
        camera = await access(for: .video)
        microphone = await access(for: .audio)
    }

    private func access(for type: AVMediaType) async -> Access {
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .authorized:
            return .granted
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: type) ? .granted : .denied
        default:
            return .denied
        }
    }
}

/// The check screen's own meter. Bigger and plainer than the parent's sound
/// graphic on purpose: this one answers "is this microphone working", not "is
/// the baby crying".
private struct MicLevelBar: View {
    let level: Float

    private static let bars = 16

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0 ..< Self.bars, id: \.self) { index in
                Capsule()
                    .fill(isLit(index) ? Night.lavender : Night.hair)
                    .frame(height: 20)
            }
        }
        .animation(.linear(duration: 0.1), value: level)
        .accessibilityLabel("Microphone level")
        .accessibilityValue("\(Int(level * 100)) percent")
    }

    private func isLit(_ index: Int) -> Bool {
        Float(index) / Float(Self.bars) < level
    }
}

// MARK: - Record

/// Whether this device has already been checked for the pairing it holds.
/// UserDefaults, like the settings: a preference-shaped fact, and losing it to
/// a reinstall costs one confirmation tap.
enum CameraMicCheck {
    private static let key = "baby.check.confirmedRoom"

    static func isConfirmed(room: String) -> Bool {
        UserDefaults.standard.string(forKey: key) == room
    }

    static func confirm(room: String) {
        UserDefaults.standard.set(room, forKey: key)
    }
}
