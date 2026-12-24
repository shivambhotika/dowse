import SwiftUI

/// Real Liquid Glass on macOS 26 and iOS 26. Older systems get a blurred material.
/// Reduce Transparency gets a solid panel. Use it only on controls, bars and panels, never on lists.
public struct DowseGlassBackground<S: InsettableShape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorScheme) private var scheme
    let shape: S
    let interactive: Bool

    public init(shape: S, interactive: Bool) { self.shape = shape; self.interactive = interactive }

    private var panel: Color { scheme == .dark ? Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255) : .white }
    private var edge: Color { scheme == .dark ? .white.opacity(0.14) : .black.opacity(0.10) }

    public func body(content: Content) -> some View {
        if solid {
            content.background(panel, in: shape).overlay(shape.strokeBorder(edge))
        } else if #available(macOS 26, iOS 26, *) {
            content.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape).overlay(shape.strokeBorder(edge))
        }
    }
}

public extension View {
    func dowseGlass<S: InsettableShape>(in shape: S, interactive: Bool = false) -> some View {
        modifier(DowseGlassBackground(shape: shape, interactive: interactive))
    }
}

/// Glass shapes that sit near each other share one group, so they are drawn together and can join.
public struct DowseGlassGroup<Content: View>: View {
    let spacing: CGFloat
    let content: Content
    public init(spacing: CGFloat = 10, @ViewBuilder content: () -> Content) { self.spacing = spacing; self.content = content() }
    public var body: some View {
        if #available(macOS 26, iOS 26, *) { GlassEffectContainer(spacing: spacing) { content } } else { content }
    }
}
