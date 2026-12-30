import SwiftUI
import UIKit

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xff) / 255,
            green: Double((hex >> 8) & 0xff) / 255,
            blue: Double(hex & 0xff) / 255,
            opacity: alpha
        )
    }

    private static func dynamic(light: UIColor, dark: UIColor) -> Color {
        Color(UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }

    static let csBackground = dynamic(light: UIColor(red: 0.949, green: 0.949, blue: 0.969, alpha: 1),
                                      dark: UIColor.black)
    static let csCard = dynamic(light: UIColor.white,
                                dark: UIColor(red: 0.110, green: 0.110, blue: 0.118, alpha: 1))
    static let csSecondaryButton = dynamic(light: UIColor(red: 0.949, green: 0.949, blue: 0.965, alpha: 1),
                                           dark: UIColor(red: 0.173, green: 0.173, blue: 0.180, alpha: 1))
    static let csCardStroke = dynamic(light: UIColor.black.withAlphaComponent(0.04),
                                      dark: UIColor.white.withAlphaComponent(0.09))
    static let csMuted = dynamic(light: UIColor(red: 0.50, green: 0.52, blue: 0.56, alpha: 1),
                                 dark: UIColor(red: 0.58, green: 0.60, blue: 0.65, alpha: 1))
    static let csAccent = Color(red: 0.0, green: 0.478, blue: 1.0)
    static let csTeal = Color(red: 0.04, green: 0.65, blue: 0.64)
    static let csOrange = Color(red: 0.95, green: 0.54, blue: 0.12)
    static let csGreen = Color(red: 0.12, green: 0.62, blue: 0.34)
    static let csPurple = Color(red: 0.43, green: 0.31, blue: 0.90)
}

/// Runtime-bridged iOS 26/27 Liquid Glass (`UIGlassEffect`) surface that compiles cleanly
/// against iOS 18 SDKs and falls back seamlessly to crisp grouped cards on iOS 15-18.
struct LiquidGlassSurface: UIViewRepresentable {
    var cornerRadius: CGFloat = 20
    var tintColor: UIColor? = nil
    var interactive: Bool = false

    static var isNativeGlassAvailable: Bool {
        NSClassFromString("UIGlassEffect") != nil
    }

    private static func makeVisualEffect(tintColor: UIColor?, interactive: Bool) -> UIVisualEffect {
        if let glassClass = NSClassFromString("UIGlassEffect") as? NSObject.Type,
           let effect = glassClass.init() as? UIVisualEffect {
            if interactive, effect.responds(to: NSSelectorFromString("setInteractive:")) {
                effect.setValue(true, forKey: "interactive")
            }
            if let tintColor, effect.responds(to: NSSelectorFromString("setTintColor:")) {
                effect.setValue(tintColor, forKey: "tintColor")
            }
            return effect
        }
        return UIBlurEffect(style: .systemUltraThinMaterial)
    }

    func makeUIView(context: Context) -> UIVisualEffectView {
        let view = UIVisualEffectView(effect: Self.makeVisualEffect(tintColor: tintColor, interactive: interactive))
        view.isUserInteractionEnabled = false
        view.clipsToBounds = true
        view.layer.cornerRadius = cornerRadius
        view.layer.cornerCurve = .continuous
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: UIVisualEffectView, context: Context) {
        if uiView.layer.cornerRadius != cornerRadius {
            uiView.layer.cornerRadius = cornerRadius
        }
        uiView.effect = Self.makeVisualEffect(tintColor: tintColor, interactive: interactive)
    }
}

struct LiquidGlassCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    let cornerRadius: CGFloat
    let tint: Color?
    let interactive: Bool
    let strokeAccent: Color?
    let strokeWidth: CGFloat

    private var rimGradient: LinearGradient {
        if let strokeAccent {
            return LinearGradient(
                colors: [
                    strokeAccent.opacity(colorScheme == .dark ? 0.85 : 0.75),
                    strokeAccent.opacity(colorScheme == .dark ? 0.35 : 0.30)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        if colorScheme == .dark {
            return LinearGradient(
                colors: [
                    Color.white.opacity(0.18),
                    Color.white.opacity(0.05)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        } else {
            return LinearGradient(
                colors: [
                    Color.white.opacity(0.95),
                    Color.black.opacity(0.04)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    func body(content: Content) -> some View {
        let glassTint: UIColor? = tint.map { UIColor($0).withAlphaComponent(colorScheme == .dark ? 0.14 : 0.08) }
        content
            .background(
                ZStack {
                    if LiquidGlassSurface.isNativeGlassAvailable {
                        LiquidGlassSurface(cornerRadius: cornerRadius, tintColor: glassTint, interactive: interactive)
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(Color.csCard.opacity(colorScheme == .dark ? 0.55 : 0.82))
                    } else {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(Color.csCard)
                    }
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(rimGradient, lineWidth: strokeWidth)
            )
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0 : 0.03),
                    radius: 10, x: 0, y: 3)
    }
}

extension View {
    func csLiquidGlass(cornerRadius: CGFloat = 20,
                       tint: Color? = nil,
                       interactive: Bool = false,
                       strokeAccent: Color? = nil,
                       strokeWidth: CGFloat = 0.8) -> some View {
        modifier(LiquidGlassCardModifier(cornerRadius: cornerRadius,
                                         tint: tint,
                                         interactive: interactive,
                                         strokeAccent: strokeAccent,
                                         strokeWidth: strokeWidth))
    }
}

struct AppBackground: View {
    var body: some View {
        Color.csBackground.ignoresSafeArea()
    }
}

struct Card<Content: View>: View {
    let padding: CGFloat
    let content: Content

    init(padding: CGFloat = 18, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .csLiquidGlass(cornerRadius: 20)
    }
}

struct SectionHeading: View {
    let title: String
    let subtitle: String?

    init(_ title: String, subtitle: String? = nil) {
        self.title = title
        self.subtitle = subtitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundColor(.primary)
            if let subtitle {
                Text(subtitle)
                    .font(.footnote)
                    .foregroundColor(Color.csMuted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct StatusDot: View {
    let color: Color
    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 9, height: 9)
    }
}

extension View {
    func csPressable() -> some View {
        buttonStyle(CSPlainButtonStyle())
    }
}

struct CSPlainButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.72 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
