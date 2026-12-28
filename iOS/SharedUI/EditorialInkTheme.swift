import SwiftUI
import UIKit

/// Airy Flagship Design System (Typeless × Apple-native minimalist clarity).
///
/// Pure white canvas (`#FFFFFF`) with soft mist cards (`#F4F5F7`) in Light Mode;
/// deep OLED black (`#000000`) with charcoal mist (`#161618`) in Dark Mode.
/// Zero heavy borders, crisp SF Pro Display typography, calm matte-black primary CTAs.
enum Ink {
    // Surfaces
    static let paper = Color(light: 0xFFFFFF, dark: 0x000000)
    static let surface = Color(light: 0xF4F5F7, dark: 0x161618)
    static let surfaceElevated = Color(light: 0xFFFFFF, dark: 0x202024)
    static let surfaceMuted = Color(light: 0xECEEF2, dark: 0x26262A)
    static let dock = Color(light: 0xFFFFFF, dark: 0x1A1A1E)
    static let dockActivePill = Color(light: 0xECEEF2, dark: 0x2C2C32)
    static let dockForeground = Color(light: 0x111214, dark: 0xF5F5F7)

    // Typography & Hairlines
    static let primary = Color(light: 0x111214, dark: 0xF5F5F7)
    static let secondary = Color(light: 0x5C6068, dark: 0x9C9FA6)
    static let tertiary = Color(light: 0x8E939D, dark: 0x6E7178)
    static let hairline = Color(light: 0xE6E8EC, dark: 0x26262A)
    static let hairlineStrong = Color(light: 0xD4D8DF, dark: 0x38383E)

    // Semantic Accents (used with extreme restraint)
    static let forest = Color(light: 0x16A34A, dark: 0x34D399)
    static let forestSoft = Color(light: 0x16A34A, dark: 0x34D399, lightAlpha: 0.11, darkAlpha: 0.18)
    static let vermilion = Color(light: 0xDC2626, dark: 0xF87171)
    static let vermilionSoft = Color(light: 0xDC2626, dark: 0xF87171, lightAlpha: 0.10, darkAlpha: 0.18)
    static let amber = Color(light: 0xD97706, dark: 0xFBBF24)
    static let amberSoft = Color(light: 0xD97706, dark: 0xFBBF24, lightAlpha: 0.12, darkAlpha: 0.18)
    static let cobalt = Color(light: 0x2563EB, dark: 0x60A5FA)
    static let cobaltSoft = Color(light: 0x2563EB, dark: 0x60A5FA, lightAlpha: 0.10, darkAlpha: 0.18)

    // Radii
    static let cardRadius: CGFloat = 20
    static let keyRadius: CGFloat = 10

    // Typography Helpers (Crisp Apple SF Pro Display / PingFang SC)
    static func display(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .default)
    }

    static func serif(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .default)
    }

    static func mono(_ size: CGFloat, weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

// MARK: - Core Surface & Button Primitives

struct Hairline: View {
    var color: Color = Ink.hairline

    var body: some View {
        Rectangle()
            .fill(color)
            .frame(height: 0.5)
    }
}

/// Airy borderless soft-mist card matching flagship iOS productivity apps.
struct EditorialCardModifier: ViewModifier {
    var padding: CGFloat = 16
    var fill: Color = Ink.surface

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Ink.cardRadius, style: .continuous)
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(fill, in: shape)
    }
}

extension View {
    func editorialCard(padding: CGFloat = 16, fill: Color = Ink.surface) -> some View {
        modifier(EditorialCardModifier(padding: padding, fill: fill))
    }

    func editorialPage(title: String) -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(Ink.paper.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }
}

struct PrimaryInkButtonStyle: ButtonStyle {
    var accent: Color = Ink.primary
    var foreground: Color = Ink.paper

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(accent, in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

struct SecondaryPaperButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Ink.primary)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(Ink.surface, in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

struct EditorialSectionHeader<Trailing: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Ink.secondary)
                if let detail {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(Ink.tertiary)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 4)
        .padding(.top, 6)
    }
}

extension EditorialSectionHeader where Trailing == EmptyView {
    init(title: String, detail: String? = nil) {
        self.init(title: title, detail: detail) { EmptyView() }
    }
}

struct T4IconBadge: View {
    let symbol: String
    var tint: Color = Ink.primary
    var background: Color = Ink.surfaceElevated
    var size: CGFloat = 34

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.45, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(background, in: RoundedRectangle(cornerRadius: size * 0.30, style: .continuous))
    }
}

struct T4Badge: View {
    let text: String
    var tint: Color = Ink.secondary
    var fill: Color = Ink.surfaceMuted

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(fill, in: Capsule())
    }
}
