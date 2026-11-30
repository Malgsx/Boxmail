import SwiftUI

/// Pulling a screen from its left edge to the right goes back, as on the rest of the phone. The
/// screen follows the finger; let go past a third of the way (or with a flick) and it goes back,
/// else it settles where it was. With Reduce Motion it doesn't follow: the pull alone decides.
struct EdgeSwipeBack: ViewModifier {
    let back: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction
    @GestureState private var pull: CGFloat = 0

    /// How far from the edge a pull may begin.
    static let edge: CGFloat = 28

    /// Whether a pull that ended here goes back.
    static func goesBack(translation: CGFloat, predicted: CGFloat, width: CGFloat) -> Bool {
        translation > max(90, width / 3) || (translation > 30 && predicted > width * 0.6)
    }

    func body(content: Content) -> some View {
        GeometryReader { geo in
            let rtl = direction == .rightToLeft
            content
                .offset(x: reduceMotion ? 0 : pull)
                // Alongside the screen's own touches: a tap or a scroll that begins at the edge
                // still works; only a sideways pull from the edge is ours.
                .simultaneousGesture(
                    DragGesture(minimumDistance: 12, coordinateSpace: .local)
                        .updating($pull) { value, state, _ in
                            guard Self.begins(atEdge: value.startLocation.x, width: geo.size.width, rtl: rtl) else { return }
                            let x = rtl ? -value.translation.width : value.translation.width
                            guard x > 0, abs(value.translation.height) < max(60, x) else { return }
                            state = rtl ? -x : x
                        }
                        .onEnded { value in
                            guard Self.begins(atEdge: value.startLocation.x, width: geo.size.width, rtl: rtl) else { return }
                            let sign: CGFloat = rtl ? -1 : 1
                            guard abs(value.translation.height) < max(60, value.translation.width * sign) else { return }
                            if Self.goesBack(translation: value.translation.width * sign,
                                             predicted: value.predictedEndTranslation.width * sign,
                                             width: geo.size.width) {
                                back()
                            }
                        }
                )
        }
    }

    /// Whether a touch that began at x is at the leading edge.
    static func begins(atEdge x: CGFloat, width: CGFloat, rtl: Bool) -> Bool {
        rtl ? x > width - edge : x < edge
    }
}

extension View {
    /// Pull from the left edge to go back.
    func edgeSwipeBack(_ back: @escaping () -> Void) -> some View {
        modifier(EdgeSwipeBack(back: back))
    }
}
