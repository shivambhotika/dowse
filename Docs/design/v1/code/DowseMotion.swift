import SwiftUI

/// Every timing in Dowse. Use these names, never a number in a view.
public enum DowseMotion {
    /// Pressing a button, card or row.
    public static let press = Animation.spring(duration: 0.18, bounce: 0)
    /// Hover, selection, chips, ticks and other small changes in place.
    public static let quick = Animation.spring(duration: 0.22, bounce: 0)
    /// Papers rising out of a folder. The only timing with a visible bounce.
    public static let lift = Animation.spring(duration: 0.30, bounce: 0.20)
    /// Rows and panels arriving, closing up or changing size.
    public static let move = Animation.spring(duration: 0.32, bounce: 0.08)
    /// A folder opening into its page, and the way back.
    public static let open = Animation.spring(duration: 0.40, bounce: 0.06)
    /// Anything going away. Always quicker than it came.
    public static let leave = Animation.easeIn(duration: 0.14)
    /// Used for everything above when Reduce Motion is on: a short fade, nothing travels.
    public static let calm = Animation.easeInOut(duration: 0.16)

    /// Delay for item `index` the first time a list or grid appears. Items after the eighth arrive together.
    public static func step(_ index: Int) -> Double { Double(min(index, 8)) * 0.03 }

    public static func pick(_ animation: Animation, reduced: Bool) -> Animation { reduced ? calm : animation }
}

public extension AnyTransition {
    /// Rows and cards: fade while rising 8 points. Only fades with Reduce Motion.
    static func dowseArrive(reduced: Bool) -> AnyTransition {
        reduced ? .opacity : .asymmetric(insertion: .opacity.combined(with: .offset(y: 8)), removal: .opacity)
    }
    /// Panels that belong to a control: they grow from it.
    static func dowseGrow(from anchor: UnitPoint, reduced: Bool) -> AnyTransition {
        reduced ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: anchor))
    }
}

/// Buttons, cards and folders shrink a little under the finger or pointer.
public struct DowsePressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduced
    let scale: CGFloat
    public init(scale: CGFloat = 0.97) { self.scale = scale }
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduced ? scale : 1)
            .opacity(configuration.isPressed && reduced ? 0.7 : 1)
            .animation(DowseMotion.pick(DowseMotion.press, reduced: reduced), value: configuration.isPressed)
    }
}
