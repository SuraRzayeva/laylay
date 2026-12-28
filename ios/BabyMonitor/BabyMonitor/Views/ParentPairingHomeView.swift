//
//  ParentPairingHomeView.swift
//  BabyMonitor
//
//  The unpaired Home: one job, one button.
//
//  Slice 11a: the Pulse is *breathing* here rather than still, and that is deliberate.
//  Nothing is arriving because nothing has been paired yet — which is not a failure, so
//  it must not borrow the visual language of one. Stillness is reserved for a
//  connection that died.
//

import SwiftUI

struct ParentPairingHomeView: View {
    let parentID: String
    /// True when this device *had* a pairing and the server no longer knows it —
    /// its pairing was replaced by another phone.
    let lostPairing: Bool
    /// Back to the role picker. No confirmation and no server call: nothing is
    /// paired here, so there is nothing a role change could strand. This is how
    /// the second phone of a role swap gets out — the first phone's change
    /// unpaired both, which is what landed this one here.
    var onSwitchRole: (() -> Void)?
    var onPaired: () async -> Void

    @State private var isScanning = false
    /// Distinguishes "the scanner closed because it worked" from "…because the
    /// parent tapped Cancel" once the cover is already gone.
    @State private var didPair = false

    var body: some View {
        VStack(spacing: 0) {
            Spacer()

            VStack(spacing: Space.lg) {
                Pulse(levels: AudioLevels(),
                      tone: .resting,
                      isStill: false,
                      respondsToLevel: false,
                      diameter: 210)
                    .overlay {
                        Image(systemName: "qrcode.viewfinder")
                            .font(.system(size: 44, weight: .light))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(Night.lavender)
                    }

                VStack(spacing: Space.sm) {
                    Text(lostPairing ? "No longer paired" : "Not paired yet")
                        .font(NightType.status)
                        .multilineTextAlignment(.center)

                    Text(lostPairing
                        ? "This device is no longer paired — scan the baby device again."
                        : "Open the app on the baby device and scan the code it shows.")
                        .font(NightType.guidance)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(Night.inkDim)
                        .padding(.horizontal, Space.xl)
                }
            }

            Spacer()

            VStack(spacing: Space.md) {
                PrimaryCircle(
                    systemName: "qrcode.viewfinder",
                    label: "Pair with the baby device",
                    diameter: 82
                ) {
                    isScanning = true
                }

                Text("Scan the code")
                    .font(NightType.meta)
                    .foregroundStyle(Night.inkDim)

                if let onSwitchRole {
                    Button("Change this device's role", action: onSwitchRole)
                        .font(NightType.meta)
                        .foregroundStyle(Night.inkFaint)
                        .buttonStyle(.plain)
                        .padding(.top, Space.md)
                }
            }
            .padding(.bottom, Space.xxl)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Night.ground)
        // Refreshing happens in `onDismiss`, never alongside the dismissal.
        // Re-checking the pairing replaces this whole view — and a view that
        // disappears while it is still presenting a cover takes the presentation
        // context with it, leaving the camera stuck on screen.
        .fullScreenCover(isPresented: $isScanning, onDismiss: {
            guard didPair else { return }
            didPair = false
            Task { await onPaired() }
        }) {
            PairingScanView(
                parentID: parentID,
                onPaired: {
                    didPair = true
                    isScanning = false
                },
                onCancel: { isScanning = false }
            )
        }
    }
}
