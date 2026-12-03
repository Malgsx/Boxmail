import SwiftUI

/// Liquid Glass where the system has it (iOS 26 and later), the palette's own fill before that.
extension View {
    /// The view on glass of this shape. `interactive` glass answers a touch (controls).
    @ViewBuilder
    func glass<S: Shape>(in shape: S, fallback: Color, interactive: Bool = false) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            background(fallback, in: shape)
        }
    }
}

/// The app's motion: quick springs, and none at all with Reduce Motion.
enum Motion {
    static func place(_ reduce: Bool) -> Animation? { reduce ? nil : .snappy(duration: 0.32, extraBounce: 0) }
    static func drawer(_ reduce: Bool) -> Animation? { reduce ? nil : .snappy(duration: 0.3, extraBounce: 0.04) }
    static func fade(_ reduce: Bool) -> Animation? { reduce ? nil : .smooth(duration: 0.2) }
    static func rows(_ reduce: Bool) -> Animation? { reduce ? nil : .snappy(duration: 0.26, extraBounce: 0) }
}
