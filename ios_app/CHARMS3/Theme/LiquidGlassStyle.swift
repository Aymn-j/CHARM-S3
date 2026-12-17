import SwiftUI

/// Adaptive Apple Liquid Glass surface:
/// - Uses native iOS 26+ `.glassEffect()` when compiled with Xcode 26+ SDK
/// - Falls back to a high-craft translucent specular glass surface on iOS 17–18 / Xcode 16
struct LiquidGlassCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 22
    var tint: Color? = nil

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            if let tint {
                content
                    .glassEffect(.regular.tint(tint), in: .rect(cornerRadius: cornerRadius))
            } else {
                content
                    .glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
            }
        } else {
            fallbackGlass(content)
        }
        #else
        fallbackGlass(content)
        #endif
    }

    @ViewBuilder
    private func fallbackGlass(_ content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay {
                        if let tint {
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .fill(tint.opacity(0.14))
                        }
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        .white.opacity(0.32),
                                        .white.opacity(0.10),
                                        .white.opacity(0.05)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 1
                            )
                    }
                    .shadow(color: .black.opacity(0.42), radius: 18, x: 0, y: 10)
            }
    }
}

struct LiquidGlassPillButtonStyle: ButtonStyle {
    var prominent: Bool = false
    var tint: Color = Color(red: 0.376, green: 0.722, blue: 1.0)

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(prominent ? .black : .white)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background {
                Capsule(style: .continuous)
                    .fill(
                        prominent
                            ? AnyShapeStyle(LinearGradient(colors: [.white, Color(white: 0.88)], startPoint: .top, endPoint: .bottom))
                            : AnyShapeStyle(tint.opacity(configuration.isPressed ? 0.28 : 0.16))
                    )
                    .overlay {
                        Capsule(style: .continuous)
                            .strokeBorder(.white.opacity(prominent ? 0.8 : 0.22), lineWidth: 1)
                    }
            }
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.72), value: configuration.isPressed)
    }
}

extension View {
    func liquidGlassCard(cornerRadius: CGFloat = 22, tint: Color? = nil) -> some View {
        modifier(LiquidGlassCardModifier(cornerRadius: cornerRadius, tint: tint))
    }
}

struct LiquidBackdrop: View {
    var body: some View {
        ZStack {
            Color(red: 0.024, green: 0.047, blue: 0.102)
                .ignoresSafeArea()
            RadialGradient(
                colors: [Color(red: 0.23, green: 0.47, blue: 1.0).opacity(0.30), .clear],
                center: .topLeading,
                startRadius: 20,
                endRadius: 380
            )
            .ignoresSafeArea()
            RadialGradient(
                colors: [Color(red: 0.55, green: 0.24, blue: 0.94).opacity(0.24), .clear],
                center: .topTrailing,
                startRadius: 20,
                endRadius: 340
            )
            .ignoresSafeArea()
            RadialGradient(
                colors: [Color(red: 0.08, green: 0.63, blue: 0.78).opacity(0.20), .clear],
                center: .bottom,
                startRadius: 10,
                endRadius: 420
            )
            .ignoresSafeArea()
        }
    }
}
