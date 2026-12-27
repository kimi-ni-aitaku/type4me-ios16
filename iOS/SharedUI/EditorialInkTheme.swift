import SwiftUI
import UIKit

/// Editorial Ink Design System — Monocle / Apple Newsroom / iA Writer craft.
///
/// Warm archival ivory paper in Light Mode (`#FAF8F4`), deep charcoal paper in
/// Dark Mode (`#121210`), crisp `0.5pt` hairlines, New York serif display figures,
/// forest emerald live status (`#1B6B4A`), and vermilion seal recording accent (`#C83E2B`).
enum Ink {
    // Surfaces
    static let paper = Color(light: 0xFAF8F4, dark: 0x121210)
    static let surface = Color(light: 0xFFFFFF, dark: 0x1B1A17)
    static let surfaceMuted = Color(light: 0xF3EFE7, dark: 0x24221E)
    static let dock = Color(light: 0x161513, dark: 0x22201C)
    static let dockForeground = Color(light: 0xFAF8F4, dark: 0xF2EFE9)

    // Typography & Hairlines
    static let primary = Color(light: 0x161513, dark: 0xF2EFE9)
    static let secondary = Color(light: 0x5E5951, dark: 0xA8A298)
    static let tertiary = Color(light: 0x8D877C, dark: 0x767067)
    static let hairline = Color(light: 0xE5E0D6, dark: 0x2C2A25)
    static let hairlineStrong = Color(light: 0xD5CEC2, dark: 0x3D3A33)

    // Semantic Accents
    static let forest = Color(light: 0x1B6B4A, dark: 0x38B27B)
    static let forestSoft = Color(light: 0x1B6B4A, dark: 0x38B27B, lightAlpha: 0.11, darkAlpha: 0.18)
    static let vermilion = Color(light: 0xC83E2B, dark: 0xE55D4B)
    static let vermilionSoft = Color(light: 0xC83E2B, dark: 0xE55D4B, lightAlpha: 0.10, darkAlpha: 0.18)
    static let amber = Color(light: 0xB5721E, dark: 0xE09D42)
    static let amberSoft = Color(light: 0xB5721E, dark: 0xE09D42, lightAlpha: 0.12, darkAlpha: 0.18)

    // Radii
    static let cardRadius: CGFloat = 16
    static let keyRadius: CGFloat = 10

    // Typography Helpers
    static func serif(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }

    static func mono(_ size: CGFloat, weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

// MARK: - Editorial Components

/// Crisp 0.5pt architectural hairline divider.
struct Hairline: View {
    var color: Color = Ink.hairline

    var body: some View {
        Rectangle()
            .fill(color)
            .frame(height: 0.5)
    }
}

/// Editorial paper card with subtle 0.75pt archival hairline border.
struct EditorialCardModifier: ViewModifier {
    var padding: CGFloat = 16
    var fill: Color = Ink.surface

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Ink.cardRadius, style: .continuous)
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(fill, in: shape)
            .overlay(shape.strokeBorder(Ink.hairline, lineWidth: 0.75))
    }
}

extension View {
    func editorialCard(padding: CGFloat = 16, fill: Color = Ink.surface) -> some View {
        modifier(EditorialCardModifier(padding: padding, fill: fill))
    }

    /// Standard Editorial Ink page canvas for pushed Settings/subpages.
    func editorialPage(title: String) -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(Ink.paper.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// Full-width primary ink CTA capsule.
struct PrimaryInkButtonStyle: ButtonStyle {
    var accent: Color = Ink.primary
    var foreground: Color = Ink.paper

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(accent, in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

/// Full-width secondary archival paper CTA capsule with hairline border.
struct SecondaryPaperButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(Ink.primary)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(Ink.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(Ink.hairlineStrong, lineWidth: 0.75))
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

/// Subtle uppercase editorial section header with optional trailing control.
struct EditorialSectionHeader<Trailing: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Ink.tertiary)
                    .tracking(0.6)
                    .textCase(.uppercase)
                if let detail {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(Ink.secondary)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 4)
        .padding(.top, 8)
    }
}

extension EditorialSectionHeader where Trailing == EmptyView {
    init(title: String, detail: String? = nil) {
        self.init(title: title, detail: detail) { EmptyView() }
    }
}

/// Unified icon badge used across Settings, Modes, Vocabulary, and Onboarding.
struct T4IconBadge: View {
    let symbol: String
    var tint: Color = Ink.primary
    var background: Color = Ink.surfaceMuted
    var size: CGFloat = 34

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.44, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(background, in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .strokeBorder(Ink.hairline, lineWidth: 0.5)
            )
    }
}

/// Compact inline editorial pill badge (e.g. "内置", "豆包 2.0").
struct T4Badge: View {
    let text: String
    var tint: Color = Ink.secondary
    var fill: Color = Ink.surfaceMuted

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(fill, in: Capsule())
    }
}
