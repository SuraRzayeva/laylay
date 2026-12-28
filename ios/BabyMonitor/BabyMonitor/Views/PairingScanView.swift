//
//  PairingScanView.swift
//  BabyMonitor
//
//  The parent phone's viewfinder. Plain AVFoundation metadata capture — no new
//  dependency, and it is the same camera permission the app already asks for.
//

import AVFoundation
import SwiftUI
import UIKit

// MARK: - Camera

final class QRScannerViewController: UIViewController {
    /// Set by the representable on every update so the callback never goes stale.
    var onCode: ((String) -> Void)?

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.vaipo.babymonitor.qr-session")
    private let metadataQueue = DispatchQueue(label: "com.vaipo.babymonitor.qr-metadata")
    private var previewLayer: AVCaptureVideoPreviewLayer?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        configureSession()
    }

    private func configureSession() {
        // Rear camera: better sensor, and the parent is pointing it away from
        // themselves at the nursery phone.
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input)
        else { return }

        session.beginConfiguration()
        session.addInput(input)

        let output = AVCaptureMetadataOutput()
        if session.canAddOutput(output) {
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: metadataQueue)
            output.metadataObjectTypes = [.qr]
        }
        session.commitConfiguration()
    }

    /// Built on the way in rather than once in `viewDidLoad`, because the
    /// teardown below deliberately destroys it: a viewfinder that comes back has
    /// to come back with a picture.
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
        // Backstop for any way off the screen that skips `viewWillDisappear`.
        // `releaseCapture` is idempotent.
        releaseCapture()
    }

    /// **The order is the whole point** (TestFlight crash 2026-08-03, on the
    /// baby's identically-shaped check screen). Left to die on its own, the
    /// preview layer runs a session configuration change from its `dealloc` —
    /// main thread, inside the CATransaction commit a frame after this — and
    /// AVFoundation *raises* if `stopRunning` lands inside a configuration
    /// block. An Objective-C exception cannot be caught from Swift, so it is an
    /// abort. The layer is therefore detached here, synchronously, and the stop
    /// is enqueued only once that has finished.
    private func releaseCapture() {
        previewLayer?.session = nil
        previewLayer?.removeFromSuperlayer()
        previewLayer = nil
        sessionQueue.async { [session] in
            if session.isRunning { session.stopRunning() }
        }
    }
}

extension QRScannerViewController: AVCaptureMetadataOutputObjectsDelegate {
    nonisolated func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        // Pull the string out here so only a String crosses to the main actor.
        let scanned = metadataObjects
            .compactMap { ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }
            .first
        guard let scanned else { return }

        Task { @MainActor [weak self] in
            self?.onCode?(scanned)
        }
    }
}

struct QRScannerView: UIViewControllerRepresentable {
    var onCode: (String) -> Void

    func makeUIViewController(context: Context) -> QRScannerViewController {
        let controller = QRScannerViewController()
        controller.onCode = onCode
        return controller
    }

    func updateUIViewController(_ controller: QRScannerViewController, context: Context) {
        controller.onCode = onCode
    }
}

// MARK: - Screen

struct PairingScanView: View {
    let parentID: String
    /// Reports success and nothing more — dismissal, and anything that follows
    /// it, belongs to whoever presented this screen.
    var onPaired: () -> Void
    var onCancel: () -> Void

    private enum Phase: Equatable {
        case checkingPermission
        case denied
        case scanning
        case pairing
        /// `canRescan` false means the scan itself is fine but the server isn't.
        case failed(String, canRescan: Bool)
    }

    @State private var phase: Phase = .checkingPermission
    @Environment(\.openURL) private var openURL

    private let service = PairingService()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            switch phase {
            case .checkingPermission:
                ProgressView()
            case .denied:
                denied
            case .scanning, .pairing:
                viewfinder
            case let .failed(message, canRescan):
                failed(message, canRescan: canRescan)
            }

            VStack {
                HStack {
                    Button("Cancel") { onCancel() }
                        .padding()
                    Spacer()
                }
                Spacer()
            }
        }
        // Load-bearing here: this is presented as a full-screen cover, which is its own
        // presentation and does not reliably inherit the root's forced dark.
        .environment(\.colorScheme, .dark)
        .task { await requestPermissionIfNeeded() }
    }

    // MARK: - States

    private var viewfinder: some View {
        ZStack {
            QRScannerView { scanned in
                handle(scanned)
            }
            .ignoresSafeArea()

            VStack {
                Spacer()
                // Lavender rather than white: the reticle is the interactive part of
                // this screen, and lavender is what interactive means everywhere else.
                RoundedRectangle(cornerRadius: 32, style: .continuous)
                    .strokeBorder(Night.lavender.opacity(0.9), lineWidth: 3)
                    .frame(width: 250, height: 250)
                    .shadow(color: Night.lavender.opacity(0.35), radius: 24)
                Spacer()
                label(phase == .pairing ? "Pairing…" : "Point at the code on the baby device")
            }
            .padding(.bottom, Space.xl)
        }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(NightType.guidance)
            .foregroundStyle(Night.onVideoInk)
            .padding(.horizontal, Space.md)
            .padding(.vertical, 12)
            .background(.ultraThinMaterial, in: Capsule())
    }

    private var denied: some View {
        VStack(spacing: Space.lg) {
            Image(systemName: "camera.fill")
                .font(.system(size: 44, weight: .light))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Night.peach)
            Text("Camera access is off")
                .font(NightType.status)
            Text("This device needs the camera to read the pairing code on the baby device.")
                .font(NightType.guidance)
                .multilineTextAlignment(.center)
                .foregroundStyle(Night.onVideoDim)
            softButton("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
        }
        .padding(Space.xl)
    }

    private func failed(_ message: String, canRescan: Bool) -> some View {
        VStack(spacing: Space.lg) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 44, weight: .light))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Night.peach)
            Text(message)
                .font(NightType.guidance)
                .multilineTextAlignment(.center)
            softButton(canRescan ? "Scan again" : "Try again") { phase = .scanning }
        }
        .padding(Space.xl)
    }

    private func softButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(NightType.guidance.weight(.semibold))
                .foregroundStyle(Night.onVideoInk)
                .padding(.horizontal, Space.xl)
                .padding(.vertical, 14)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Night.lavender.opacity(0.3), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Behaviour

    private func requestPermissionIfNeeded() async {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            phase = .scanning
        case .notDetermined:
            phase = await AVCaptureDevice.requestAccess(for: .video) ? .scanning : .denied
        default:
            phase = .denied
        }
    }

    private func handle(_ scanned: String) {
        // The camera keeps delivering the same code many times a second.
        guard phase == .scanning else { return }

        guard let code = PairingCode.parse(scanned) else {
            phase = .failed(PairingError.notAPairingCode.localizedDescription, canRescan: true)
            return
        }

        phase = .pairing
        Task {
            do {
                try await service.pair(token: code.token, parentID: parentID)
                onPaired()
            } catch let error as PairingError {
                phase = .failed(
                    error.localizedDescription,
                    canRescan: error == .codeExpired || error == .notAPairingCode
                )
            } catch {
                phase = .failed(PairingError.serverUnreachable.localizedDescription, canRescan: false)
            }
        }
    }
}
