import SwiftUI

/// Where things are in the mailbox, for moves to travel between: rows, tabs, the tab strip and
/// the folders button. Kept in screen coordinates: a named space doesn't reach into a List's
/// rows, and the flight layer subtracts its own place on screen.

struct RowFramesKey: PreferenceKey {
    static let defaultValue: [ConversationID: CGRect] = [:]
    static func reduce(value: inout [ConversationID: CGRect], nextValue: () -> [ConversationID: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

struct MailboxFramesKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

struct TabFramesKey: PreferenceKey {
    static let defaultValue: [ListTab: CGRect] = [:]
    static func reduce(value: inout [ListTab: CGRect], nextValue: () -> [ListTab: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    /// Reports this view's frame on screen through `key`.
    func reportsFrame<K: PreferenceKey>(_ key: K.Type, _ value: @escaping (CGRect) -> K.Value) -> some View {
        background(GeometryReader { g in
            Color.clear.preference(key: key, value: value(g.frame(in: .global)))
        })
    }
}

/// The move under way, drawn over the list: copies of the rows that left, each travelling into the
/// folder's tab in turn. It takes no touches and hides from VoiceOver; the list underneath is
/// already as it now is.
struct MoveFlightLayer: View {
    let model: InboxModel

    var body: some View {
        GeometryReader { geo in
            let origin = geo.frame(in: .global).origin
            ZStack(alignment: .topLeading) {
                if let flight = model.flight {
                    flightView(flight, origin: origin)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func flightView(_ flight: MoveFlight, origin: CGPoint) -> some View {
        let delays = MoveStagger.delays(count: flight.rows.count, flight: MoveAnimation.flight, gap: MoveAnimation.gap)
        let onScreen = destinationPoint(flight.destination)
        let target = CGPoint(x: onScreen.x - origin.x, y: onScreen.y - origin.y)
        ForEach(Array(flight.rows.enumerated()), id: \.element.id) { i, row in
            if let frame = flight.frames[row.id] {
                let start = frame.offsetBy(dx: -origin.x, dy: -origin.y)
                MoveGhost(row: row, start: start, target: target, delay: delays[i],
                                  date: model.clock.rowDate(row.date), showsAccount: model.showsAccountLetters) {
                    model.landed(row, flight: flight.id)
                }
            }
        }
        .id(flight.id)
    }

    /// The tab's count when the tab is in view; its edge of the strip when it's scrolled out of
    /// it; the folders button when the folder isn't a tab at all.
    private func destinationPoint(_ tab: ListTab) -> CGPoint {
        let strip = model.tabStripFrame
        if let frame = model.tabFrames[tab], frame.width > 0, strip.width > 0 {
            if strip.insetBy(dx: 12, dy: -4).contains(CGPoint(x: frame.midX, y: frame.midY)) {
                return CGPoint(x: frame.maxX - 10, y: frame.midY)
            }
            return CGPoint(x: frame.midX > strip.midX ? strip.maxX - 8 : strip.minX + 8, y: strip.midY)
        }
        let folders = model.foldersFrame
        return folders.width > 0 ? CGPoint(x: folders.midX, y: folders.midY) : CGPoint(x: 28, y: 24)
    }
}

/// One row on its way. Its progress runs 0 to 1 after its delay.
private struct MoveGhost: View {
    let row: ListRow
    let start: CGRect
    let target: CGPoint
    let delay: Double
    let date: String
    let showsAccount: Bool
    let landed: () -> Void
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var t: CGFloat = 0

    var body: some View {
        Group {
            if reduceMotion {
                // A plain fade where the row was.
                rowCopy
                    .frame(width: start.width, height: start.height)
                    .opacity(1 - t)
                    .position(x: start.midX, y: start.midY)
            } else {
                rowCopy.modifier(FlyEffect(t: t, start: start, target: target, palette: palette))
            }
        }
        .onAppear {
            let duration = reduceMotion ? 0.25 : MoveAnimation.flight
            let curve: Animation = .timingCurve(0.32, 0, 0.18, 1, duration: duration)
            withAnimation(reduceMotion ? .easeOut(duration: duration).delay(delay) : curve.delay(reduceMotion ? 0 : delay)) { t = 1 }
            Task {
                try? await Task.sleep(for: .seconds((reduceMotion ? 0 : delay) + duration * 0.92))
                if !reduceMotion { landed() }
            }
        }
    }

    private var rowCopy: some View {
        ListRowView(row: row, date: date, showsAccount: showsAccount, selecting: false, selection: nil)
            .frame(width: start.width, height: start.height)
            .background(palette.page)
    }
}

/// A point on the quadratic curve from `a` to `b` bowed through `c`.
private func curve(_ a: CGPoint, _ c: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
    let u = 1 - t
    return CGPoint(x: u * u * a.x + 2 * u * t * c.x + t * t * b.x, y: u * u * a.y + 2 * u * t * c.y + t * t * b.y)
}

private func ease(_ t: CGFloat, from: CGFloat, to: CGFloat) -> CGFloat {
    guard to > from else { return t >= to ? 1 : 0 }
    return min(1, max(0, (t - from) / (to - from)))
}

/// The row lifts, rounds into a small glass card and arcs up into the tab.
private struct FlyEffect: ViewModifier, Animatable {
    var t: CGFloat
    let start: CGRect
    let target: CGPoint
    let palette: Palette
    nonisolated var animatableData: CGFloat {
        get { t }
        set { t = newValue }
    }

    func body(content: Content) -> some View {
        let from = CGPoint(x: start.midX, y: start.midY)
        // Bowed out to the side the tab is on, up high, so it reads as a throw rather than a slide.
        let bow = CGPoint(x: from.x + (target.x - from.x) * 0.85, y: from.y + (target.y - from.y) * 0.25)
        let at = curve(from, bow, target, t)
        let lift = ease(t, from: 0, to: 0.18)
        let shrink = ease(t, from: 0.08, to: 1)
        let scale = 1 + 0.03 * lift - 0.9 * shrink
        let radius = 4 + 60 * shrink
        return content
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .background(palette.page, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .glass(in: RoundedRectangle(cornerRadius: radius, style: .continuous), fallback: palette.raised)
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(palette.muted.opacity(0.25 * lift), lineWidth: 1))
            .shadow(color: .black.opacity(0.16 * lift), radius: 14 * lift, y: 6 * lift)
            .scaleEffect(scale)
            .opacity(1 - ease(t, from: 0.82, to: 1))
            .position(at)
    }
}
