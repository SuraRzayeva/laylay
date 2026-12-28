//
//  BabyPairingView.swift
//  BabyMonitor
//
//  The nursery phone's pairing screen: a full-screen rotating QR, and a poll that
//  notices the moment a parent has scanned it.
//

import Combine
import SwiftUI

@MainActor
final class BabyPairingModel: ObservableObject {
    enum Phase: Equatable {
        case starting
        case showing(PairingCode)
        case paired(replacedPrevious: Bool)
        case problem(String)
    }

    /// SPEC: a new token every 30s, each valid 60s. The 60s is the backstop for the
    /// code still on screen once rotation stops — backgrounded, or network gone.
    private static let rotateAfterSeconds: TimeInterval = 30
    private static let pollSeconds: TimeInterval = 2
    /// One dropped poll shouldn't throw away a perfectly good code on screen.
    private static let pollFailuresBeforeGivingUp = 3

    @Published private(set) var phase: Phase = .starting

    private let deviceID: String
    private let service: PairingService
    private var loop: Task<Void, Never>?

    init(deviceID: String) {
        self.deviceID = deviceID
        service = PairingService()
    }

    func start() {
        guard loop == nil else { return }
        loop = Task { await run() }
    }

    func stop() {
        loop?.cancel()
        loop = nil
    }

    func retry() {
        stop()
        phase = .starting
        start()
    }

    private func run() async {
        var pollFailures = 0

        // Which pairing this device holds *before* anyone scans. Re-pairing from
        // the nursery starts from an already-paired device, so "a pairing exists"
        // proves nothing — only a pairing that differs from this one does.
        // Reading it here also clears any stale replacement flag.
        let pairingAtStart: String?
        do {
            pairingAtStart = try await service.pairingStatus(deviceID: deviceID).pairingID
        } catch {
            phase = .problem(Self.message(for: error))
            return
        }

        while !Task.isCancelled {
            do {
                // Issuing is what supersedes every older code — including the one a
                // photograph of this screen might still be carrying.
                let issued = try await service.issuePairingToken(deviceID: deviceID)
                phase = .showing(PairingCode(token: issued.token))
                pollFailures = 0
            } catch {
                phase = .problem(Self.message(for: error))
                return
            }

            let rotateAt = Date().addingTimeInterval(Self.rotateAfterSeconds)
            while !Task.isCancelled, Date() < rotateAt {
                do {
                    try await Task.sleep(for: .seconds(Self.pollSeconds))
                } catch {
                    return // cancelled
                }

                do {
                    let status = try await service.pairingStatus(deviceID: deviceID)
                    pollFailures = 0
                    if let pairing = status.pairingID, pairing != pairingAtStart {
                        phase = .paired(replacedPrevious: status.replacedPrevious)
                        return
                    }
                } catch {
                    pollFailures += 1
                    if pollFailures >= Self.pollFailuresBeforeGivingUp {
                        phase = .problem(Self.message(for: error))
                        return
                    }
                }
            }
        }
    }

    private static func message(for error: Error) -> String {
        (error as? PairingError)?.localizedDescription
            ?? PairingError.serverUnreachable.localizedDescription
    }
}

struct BabyPairingView: View {
    let deviceID: String
    /// Back to the role picker. Only passed when this screen is the *unpaired*
    /// state — nothing exists for a role change to strand, so no confirmation
    /// and no server call. The "show the code again" presentation of this same
    /// view is a paired device, and its role change lives in Settings, behind
    /// the unpair.
    var onSwitchRole: (() -> Void)?
    /// The way out, passed only by the "show the code again" presentation — a
    /// paired device that came here from Settings and has a Standby screen to
    /// go back to. Without it that route was a dead end: the screen only left
    /// when somebody scanned the code, so a person who opened it to look at it
    /// had to force-quit the app, and the nursery phone is not monitoring while
    /// it is up. A screen that can strand the device in the room is the failure
    /// this product exists to prevent.
    ///
    /// `nil` when this screen *is* the unpaired state, where there is genuinely
    /// nowhere to go back to and the role link below is the escape instead.
    var onBack: (() -> Void)?
    var onPaired: () async -> Void

    @StateObject private var model: BabyPairingModel

    init(deviceID: String,
         onSwitchRole: (() -> Void)? = nil,
         onBack: (() -> Void)? = nil,
         onPaired: @escaping () async -> Void)
    {
        self.deviceID = deviceID
        self.onSwitchRole = onSwitchRole
        self.onBack = onBack
        self.onPaired = onPaired
        _model = StateObject(wrappedValue: BabyPairingModel(deviceID: deviceID))
    }

    var body: some View {
        VStack(spacing: Space.lg) {
            switch model.phase {
            case .starting:
                loading
            case let .showing(code):
                codeScreen(code)
            case let .paired(replacedPrevious):
                paired(replacedPrevious: replacedPrevious)
            case let .problem(message):
                problem(message)
            }
        }
        .padding(Space.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Night.ground)
        // Under the code, not among the states: it applies while the code is up
        // or the server is unreachable, and disappears the moment a scan lands.
        .overlay(alignment: .bottom) {
            if let onSwitchRole, !isPairedPhase {
                Button("Change this device's role", action: onSwitchRole)
                    .font(NightType.meta)
                    .foregroundStyle(Night.inkFaint)
                    .buttonStyle(.plain)
                    .padding(.bottom, Space.lg)
            }
        }
        // Top left, like the parent scanner's Cancel, rather than the foot: this
        // is the escape from a screen the nursery phone should not be left on,
        // so it is the one control here that must be found without looking. The
        // content is vertically centred, so it never collides with the title.
        // Gone once a scan lands — that phase advances on its own.
        .overlay(alignment: .topLeading) {
            if let onBack, !isPairedPhase {
                Button("Done", action: onBack)
                    .font(NightType.guidance)
                    .foregroundStyle(Night.lavender)
                    .buttonStyle(.plain)
                    .padding(Space.sm)
            }
        }
        .onAppear { model.start() }
        .onDisappear { model.stop() }
        .onChange(of: model.phase) { phase in
            guard case .paired = phase else { return }
            Haptics.paired()
            // Long enough to read "Paired", short enough that nobody wonders
            // whether the phone has hung. SPEC: paired advances automatically.
            Task {
                try? await Task.sleep(for: .seconds(1.6))
                await onPaired()
            }
        }
    }

    private var isPairedPhase: Bool {
        if case .paired = model.phase { return true }
        return false
    }

    // MARK: - States

    /// "Getting a pairing code", not "Registering this device" — registration already
    /// happened, and the old copy was left over from when this model called `/register`.
    /// It also takes a few seconds here (four server round trips, possibly against a
    /// cold container), so it is the copy someone actually reads.
    private var loading: some View {
        VStack(spacing: Space.md) {
            ProgressView()
                .tint(Night.lavender)
            Text("Getting a pairing code…")
                .font(NightType.guidance)
                .foregroundStyle(Night.inkDim)
        }
    }

    private func codeScreen(_ code: PairingCode) -> some View {
        VStack(spacing: Space.lg) {
            Text("Pair the parent device")
                .font(NightType.status)

            // The QR sits on white with a quiet zone around it, in either
            // appearance — a code drawn straight onto the page does not scan.
            Group {
                if let image = QRCodeImage.make(from: code.payload) {
                    Image(uiImage: image)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                } else {
                    Text("Couldn't draw the code")
                        .foregroundStyle(.black)
                }
            }
            .padding(Space.lg)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .frame(maxWidth: 340)
            .shadow(color: Night.lavender.opacity(0.18), radius: 30)

            VStack(spacing: Space.sm) {
                Text("On the parent device, tap **Pair with baby device** and point it here.")
                    .font(NightType.guidance)
                    .foregroundStyle(Night.inkDim)
                    .multilineTextAlignment(.center)
                Text("The code refreshes every 30 seconds.")
                    .font(NightType.meta)
                    .foregroundStyle(Night.inkFaint)
            }
            .padding(.horizontal, Space.md)
        }
    }

    private func paired(replacedPrevious: Bool) -> some View {
        VStack(spacing: Space.lg) {
            ZStack {
                Circle()
                    .fill(RadialGradient(
                        colors: [Night.mint.opacity(0.28), .clear],
                        center: .center, startRadius: 10, endRadius: 110
                    ))
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 64, weight: .light))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Night.mint)
            }
            .frame(width: 200, height: 200)

            Text("Paired")
                .font(NightType.status)

            if replacedPrevious {
                Text("The previous parent device was disconnected.")
                    .font(NightType.meta)
                    .foregroundStyle(Night.inkDim)
                    .multilineTextAlignment(.center)
            }
        }
    }

    private func problem(_ message: String) -> some View {
        VStack(spacing: Space.lg) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 44, weight: .light))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Night.peach)
            Text(message)
                .font(NightType.guidance)
                .multilineTextAlignment(.center)
            Button("Try again") { model.retry() }
                .font(NightType.guidance.weight(.semibold))
                .foregroundStyle(Night.ink)
                .padding(.horizontal, Space.lg)
                .padding(.vertical, 12)
                .background(.ultraThinMaterial, in: Capsule())
                .buttonStyle(.plain)
        }
    }
}
