import SwiftUI
import UIKit

// MARK: - iOS 16 Compatibility Helpers

extension View {
    /// Replaces iOS 26's `.glassEffect(...)` with an iOS 16 frosted or tinted
    /// surface that matches Type4Me's visual hierarchy.
    @ViewBuilder
    func t4GlassSurface<S: InsettableShape>(
        in shape: S,
        tint: Color? = nil,
        solidTint: Bool = false,
        clear: Bool = false
    ) -> some View {
        if solidTint, let tint {
            self
                .background(tint, in: shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75))
        } else if clear {
            self
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75))
        } else if let tint {
            self
                .background(.ultraThinMaterial, in: shape)
                .background(tint, in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75))
        } else {
            self
                .background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75))
        }
    }

    /// Replaces iOS 26's `.buttonStyle(.glass)` and `.buttonStyle(.glassProminent)`.
    @ViewBuilder
    func t4GlassButtonStyle(prominent: Bool = false) -> some View {
        if prominent {
            self
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
        } else {
            self
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
        }
    }

    /// iOS 16-compatible two-argument `.onChange` with optional `initial`.
    func t4OnChange<V: Equatable>(
        of value: V,
        initial: Bool = false,
        _ action: @escaping (_ oldValue: V, _ newValue: V) -> Void
    ) -> some View {
        modifier(T4OnChangeModifier(value: value, initial: initial, action: action))
    }

    /// iOS 16-compatible replacement for `.contentTransition(.symbolEffect(.replace))`.
    @ViewBuilder
    func t4SymbolReplace() -> some View {
        if #available(iOS 17.0, *) {
            self.contentTransition(.symbolEffect(.replace))
        } else {
            self.contentTransition(.opacity)
        }
    }

    /// iOS 16-compatible replacement for `.scrollClipDisabled()`.
    @ViewBuilder
    func t4ScrollClipDisabled() -> some View {
        if #available(iOS 17.0, *) {
            self.scrollClipDisabled()
        } else {
            self
        }
    }

    /// iOS 16-compatible replacement for `.transition(.blurReplace)`.
    func t4BlurReplaceTransition() -> some View {
        self.transition(.opacity.combined(with: .scale(scale: 0.94)))
    }

    /// Reports the view's width whenever it changes (replaces `.onGeometryChange`).
    func t4OnWidthChange(_ action: @escaping (CGFloat) -> Void) -> some View {
        self.background(
            GeometryReader { proxy in
                Color.clear
                    .preference(key: T4WidthPreferenceKey.self, value: proxy.size.width)
            }
        )
        .onPreferenceChange(T4WidthPreferenceKey.self, perform: action)
    }

    /// Reports the view's height whenever it changes (replaces `.onGeometryChange`).
    func t4OnHeightChange(_ action: @escaping (CGFloat) -> Void) -> some View {
        self.background(
            GeometryReader { proxy in
                Color.clear
                    .preference(key: T4HeightPreferenceKey.self, value: proxy.size.height)
            }
        )
        .onPreferenceChange(T4HeightPreferenceKey.self, perform: action)
    }
}

/// Drop-in wrapper replacing iOS 26's `GlassEffectContainer`.
struct T4GlassContainer<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
    }
}

private struct T4OnChangeModifier<V: Equatable>: ViewModifier {
    let value: V
    let initial: Bool
    let action: (V, V) -> Void

    @State private var previous: V?

    func body(content: Content) -> some View {
        content
            .onAppear {
                if previous == nil {
                    previous = value
                    if initial { action(value, value) }
                }
            }
            .onChange(of: value) { newValue in
                let oldValue = previous ?? newValue
                previous = newValue
                action(oldValue, newValue)
            }
    }
}

private struct T4WidthPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct T4HeightPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
