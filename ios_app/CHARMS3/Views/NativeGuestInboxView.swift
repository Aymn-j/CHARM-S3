import SwiftUI
import UIKit

/// Native iOS 26 Liquid Glass Visitor / Guest Chat Log Sheet.
/// Displays every message left by visitors through CHARM's automatic Wi-Fi Welcome Portal,
/// with one-tap Live Intercom reply and clear history.
struct NativeGuestInboxView: View {
    @ObservedObject var store: CharmNativeStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                Color(red: 0.024, green: 0.036, blue: 0.072).ignoresSafeArea()

                if store.guestMessages.isEmpty {
                    VStack(spacing: 14) {
                        Image(systemName: "bubble.left.and.bubble.right.fill")
                            .font(.system(size: 44, weight: .light))
                            .foregroundStyle(.white.opacity(0.35))
                        Text("No Visitor Messages Yet")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.white)
                        Text("When someone connects to CHARM's Wi-Fi, a Guest Welcome screen pops up automatically so they can ring your doorbell or leave you a note right here.")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.65))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                } else {
                    ScrollView {
                        VStack(spacing: 10) {
                            ForEach(store.guestMessages) { msg in
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Label(msg.sender, systemImage: "person.crop.circle.fill")
                                            .font(.subheadline.weight(.bold))
                                            .foregroundStyle(Color(red: 0.376, green: 0.722, blue: 1.0))
                                        Spacer()
                                        Text("#\(msg.id)")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.white.opacity(0.45))
                                    }

                                    Text(msg.text)
                                        .font(.body)
                                        .foregroundStyle(.white)
                                        .fixedSize(horizontal: false, vertical: true)

                                    HStack {
                                        Spacer()
                                        Button {
                                            CharmHaptics.shared.medium()
                                            dismiss()
                                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                                                store.onRequestOpenIntercom?()
                                            }
                                        } label: {
                                            Label("Talk Live", systemImage: "phone.fill")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 12)
                                                .frame(height: 30)
                                                .charmCapsuleGlass(tint: .green.opacity(0.32), interactive: true)
                                        }
                                        .buttonStyle(CharmInteractiveButtonStyle())
                                    }
                                }
                                .padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .charmRectGlass(cornerRadius: 20)
                            }
                        }
                        .padding(16)
                    }
                }
            }
            .navigationTitle("Guest Messages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !store.guestMessages.isEmpty {
                        Button("Clear", role: .destructive) {
                            CharmHaptics.shared.warning()
                            store.clearGuestMessages()
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        CharmHaptics.shared.light()
                        dismiss()
                    }
                }
            }
            .onAppear {
                store.markGuestsRead()
            }
        }
        .preferredColorScheme(.dark)
    }
}
