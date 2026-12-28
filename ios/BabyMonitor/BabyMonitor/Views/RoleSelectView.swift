//
//  RoleSelectView.swift
//  BabyMonitor
//
//  The first screen anyone ever sees, and the only one whose answer is permanent —
//  the role goes in the Keychain and outlives both the pairing and a reinstall.
//
//  Slice 11a: on the Quiet Design system. This is the one screen where the words carry
//  as much weight as the glyphs: "which phone is this" is a question a person answers
//  once, in daylight, and getting it wrong means walking to the other room. So each
//  choice keeps a title and a line saying what that phone will do.
//

import SwiftUI

struct RoleSelectView: View {
    @ObservedObject var identity: IdentityStore

    var body: some View {
        VStack(spacing: 0) {
            Spacer()

            VStack(spacing: Space.sm) {
                Text("This phone is the…")
                    .font(NightType.status)
                Text("You can change this later in Settings.")
                    .font(NightType.meta)
                    .foregroundStyle(Night.inkFaint)
            }

            Spacer()

            VStack(spacing: Space.md) {
                RoleCard(
                    systemName: "video.fill",
                    title: "Baby device",
                    detail: "Stays in the room. Sends camera and sound.",
                    tint: Night.mint
                ) {
                    choose(.baby)
                }

                RoleCard(
                    systemName: "waveform",
                    title: "Parent device",
                    detail: "Comes with you. Watches and listens.",
                    tint: Night.lavender
                ) {
                    choose(.parent)
                }
            }
            .padding(.horizontal, Space.lg)

            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Night.ground)
    }

    private func choose(_ role: AppRole) {
        Haptics.committed()
        identity.choose(role)
    }
}

/// Soft-edged material rather than a bordered box — the same reason nothing else in the
/// app is a rigid card. Large enough that neither choice is the accidental one.
private struct RoleCard: View {
    let systemName: String
    let title: String
    let detail: String
    let tint: Color
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPressed = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.md) {
                ZStack {
                    Circle().fill(tint.opacity(0.16))
                    Image(systemName: systemName)
                        .font(.system(size: 26, weight: .medium))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(tint)
                }
                .frame(width: 62, height: 62)

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(NightType.statusSmall)
                        .foregroundStyle(Night.ink)
                    Text(detail)
                        .font(NightType.meta)
                        .foregroundStyle(Night.inkDim)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)
            }
            .padding(Space.md)
            .frame(maxWidth: .infinity)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(tint.opacity(0.22), lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .scaleEffect(isPressed ? 0.975 : 1)
        .animation(Motion.spring(reduceMotion: reduceMotion), value: isPressed)
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in isPressed = true }
                .onEnded { _ in isPressed = false }
        )
        .accessibilityLabel(title)
        .accessibilityHint(detail)
    }
}
