import AVKit
import SwiftUI
import UIKit

/// Pre-warmed Apple Taptic Engine helper (< 2 ms latency across all native iOS 26 screens).
@MainActor
final class CharmHaptics {
    static let shared = CharmHaptics()

    private let selectionGen = UISelectionFeedbackGenerator()
    private let lightGen = UIImpactFeedbackGenerator(style: .light)
    private let mediumGen = UIImpactFeedbackGenerator(style: .medium)
    private let heavyGen = UIImpactFeedbackGenerator(style: .heavy)
    private let rigidGen = UIImpactFeedbackGenerator(style: .rigid)
    private let notifyGen = UINotificationFeedbackGenerator()

    private init() {
        selectionGen.prepare()
        lightGen.prepare()
        mediumGen.prepare()
    }

    func selection() {
        selectionGen.selectionChanged()
        selectionGen.prepare()
    }

    func light() {
        lightGen.impactOccurred()
        lightGen.prepare()
    }

    func medium() {
        mediumGen.impactOccurred()
        mediumGen.prepare()
    }

    func heavy() {
        heavyGen.impactOccurred()
        heavyGen.prepare()
    }

    func rigid() {
        rigidGen.impactOccurred()
        rigidGen.prepare()
    }

    func success() {
        notifyGen.notificationOccurred(.success)
        notifyGen.prepare()
    }

    func warning() {
        notifyGen.notificationOccurred(.warning)
        notifyGen.prepare()
    }

    func error() {
        notifyGen.notificationOccurred(.error)
        notifyGen.prepare()
    }
}

/// Groups sibling Liquid Glass controls into a single Apple iOS 26 GPU refraction & morphing pass.
struct CharmGlassContainer<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat = 16, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

/// Fallback press button style for pre-iOS 26 devices; on iOS 26 `.interactive()` Liquid Glass
/// handles Apple's authentic touch-swell and specular highlight natively without fighting it.
struct CharmInteractiveButtonStyle: ButtonStyle {
    var pressScale: CGFloat = 0.96

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        if #available(iOS 26.0, *) {
            configuration.label
        } else {
            configuration.label
                .scaleEffect(configuration.isPressed ? pressScale : 1.0)
                .brightness(configuration.isPressed ? 0.08 : 0.0)
                .animation(.spring(duration: 0.22, bounce: 0.35), value: configuration.isPressed)
        }
    }
}

/// Shutter-style physical spring press style used on hero capture buttons.
struct CharmShutterButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.90 : 1.0)
            .animation(.spring(duration: 0.22, bounce: 0.32), value: configuration.isPressed)
    }
}

extension View {
    @ViewBuilder
    func charmCapsuleGlass(
        tint: Color? = nil,
        interactive: Bool = false,
        clear: Bool = false
    ) -> some View {
        if #available(iOS 26.0, *) {
            let base: Glass = clear ? .clear : .regular
            let tinted: Glass = tint != nil ? base.tint(tint!) : base
            let finalGlass: Glass = interactive ? tinted.interactive() : tinted
            self.glassEffect(finalGlass, in: Capsule())
        } else {
            self
                .background {
                    Capsule()
                        .fill(.ultraThinMaterial)
                        .overlay {
                            if let tint {
                                Capsule().fill(tint.opacity(0.24))
                            }
                        }
                        .overlay {
                            Capsule()
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [.white.opacity(0.32), .white.opacity(0.08)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    ),
                                    lineWidth: 0.75
                                )
                        }
                }
        }
    }

    @ViewBuilder
    func charmCircleGlass(
        tint: Color? = nil,
        interactive: Bool = false,
        clear: Bool = false
    ) -> some View {
        if #available(iOS 26.0, *) {
            let base: Glass = clear ? .clear : .regular
            let tinted: Glass = tint != nil ? base.tint(tint!) : base
            let finalGlass: Glass = interactive ? tinted.interactive() : tinted
            self.glassEffect(finalGlass, in: Circle())
        } else {
            self
                .background {
                    Circle()
                        .fill(.ultraThinMaterial)
                        .overlay {
                            if let tint {
                                Circle().fill(tint.opacity(0.24))
                            }
                        }
                        .overlay {
                            Circle()
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [.white.opacity(0.32), .white.opacity(0.08)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    ),
                                    lineWidth: 0.75
                                )
                        }
                }
        }
    }

    @ViewBuilder
    func charmRectGlass(
        cornerRadius: CGFloat = 24,
        tint: Color? = nil,
        interactive: Bool = false,
        clear: Bool = false
    ) -> some View {
        if #available(iOS 26.0, *) {
            let base: Glass = clear ? .clear : .regular
            let tinted: Glass = tint != nil ? base.tint(tint!) : base
            let finalGlass: Glass = interactive ? tinted.interactive() : tinted
            self.glassEffect(finalGlass, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            self
                .background {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(.ultraThinMaterial)
                        .overlay {
                            if let tint {
                                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                    .fill(tint.opacity(0.22))
                            }
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [.white.opacity(0.28), .white.opacity(0.08)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    ),
                                    lineWidth: 0.75
                                )
                        }
                }
        }
    }

    @ViewBuilder
    func charmGlassID<ID: Hashable & Sendable>(_ id: ID, in namespace: Namespace.ID) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffectID(id, in: namespace)
        } else {
            self
        }
    }

    @ViewBuilder
    func charmGlassMorph() -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffectTransition(.matchedGeometry)
        } else {
            self.transition(.scale(scale: 0.92).combined(with: .opacity))
        }
    }

    @ViewBuilder
    func charmGlassMaterialize() -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffectTransition(.materialize)
        } else {
            self.transition(.opacity.combined(with: .scale(scale: 0.95)))
        }
    }

    @ViewBuilder
    func charmGlassButton(prominent: Bool = false, tint: Color? = nil) -> some View {
        if #available(iOS 26.0, *) {
            if prominent {
                if let tint {
                    self.buttonStyle(.glassProminent).tint(tint)
                } else {
                    self.buttonStyle(.glassProminent)
                }
            } else {
                if let tint {
                    self.buttonStyle(.glass).tint(tint)
                } else {
                    self.buttonStyle(.glass)
                }
            }
        } else {
            if prominent {
                if let tint {
                    self.buttonStyle(.borderedProminent).tint(tint)
                } else {
                    self.buttonStyle(.borderedProminent)
                }
            } else {
                if let tint {
                    self.buttonStyle(.bordered).tint(tint)
                } else {
                    self.buttonStyle(.bordered)
                }
            }
        }
    }
}

/// Apple Music / iOS 26 Control Center tactile slider with a full 44pt touch target,
/// expanding track on drag, and crisp edge-detent haptics.
struct CharmGlassSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var tint: Color = .white
    var trackBackground: Color = .white.opacity(0.24)
    var onEditingChanged: (Bool) -> Void = { _ in }

    @State private var isDragging = false
    @State private var hitEdge: Int = 0 // -1 min, 1 max, 0 middle
    @GestureState private var gestureActive = false

    private var fraction: Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return min(1, max(0, (value - range.lowerBound) / span))
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let trackH: CGFloat = isDragging ? 11 : 6
            let fillW = max(trackH, width * CGFloat(fraction))

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(trackBackground)
                    .frame(height: trackH)

                Capsule()
                    .fill(tint)
                    .frame(width: min(width, fillW), height: trackH)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($gestureActive) { _, state, _ in
                        state = true
                    }
                    .onChanged { gesture in
                        if !isDragging {
                            withAnimation(.spring(duration: 0.22, bounce: 0.3)) {
                                isDragging = true
                            }
                            CharmHaptics.shared.light()
                            onEditingChanged(true)
                        }
                        let pct = min(1.0, max(0.0, Double(gesture.location.x / width)))
                        let nextVal = range.lowerBound + pct * (range.upperBound - range.lowerBound)
                        value = nextVal
                        if pct <= 0.005 && hitEdge != -1 {
                            hitEdge = -1
                            CharmHaptics.shared.rigid()
                        } else if pct >= 0.995 && hitEdge != 1 {
                            hitEdge = 1
                            CharmHaptics.shared.rigid()
                        } else if pct > 0.03 && pct < 0.97 {
                            hitEdge = 0
                        }
                    }
                    .onEnded { _ in
                        finishDraggingIfNeeded()
                    }
            )
            .onChange(of: gestureActive) { _, active in
                // Recover cleanly if a parent ScrollView cancels the drag without calling .onEnded!
                if !active && isDragging {
                    finishDraggingIfNeeded()
                }
            }
            .animation(.spring(duration: 0.22, bounce: 0.25), value: isDragging)
        }
        .frame(height: 44)
    }

    private func finishDraggingIfNeeded() {
        guard isDragging else { return }
        withAnimation(.spring(duration: 0.28, bounce: 0.25)) {
            isDragging = false
        }
        hitEdge = 0
        onEditingChanged(false)
    }
}

/// Identifiable share-sheet payload so first-tap `.sheet(item:)` never renders an empty sheet.
struct CharmSharePayload: Identifiable {
    let id = UUID()
    let items: [Any]
}

extension View {
    /// Unified floating Liquid Glass toast banner used across every tab and modal screen.
    func charmToastOverlay(_ message: String?, topPadding: CGFloat = 66) -> some View {
        self.overlay(alignment: .top) {
            if let msg = message, !msg.isEmpty {
                Text(msg)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .charmCapsuleGlass(tint: Color(red: 0.16, green: 0.22, blue: 0.34).opacity(0.65))
                    .padding(.horizontal, 20)
                    .padding(.top, topPadding)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .animation(.snappy, value: message)
    }
}

/// Native Apple Bluetooth / AirPlay audio output picker (lets you tap straight into JBL Go 3, AirPods, HomePod, or iPhone!).
struct CharmAirPlayRouteButton: UIViewRepresentable {
    var tint: Color = .white

    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.backgroundColor = .clear
        v.prioritizesVideoDevices = false
        v.tintColor = UIColor(tint)
        v.activeTintColor = UIColor(red: 0.376, green: 0.722, blue: 1.0, alpha: 1.0)
        return v
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.tintColor = UIColor(tint)
    }
}
