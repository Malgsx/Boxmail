import SwiftUI

/// Type roles, each traceable to the mockup's CSS (size/line height, weight). System face only.
/// Sizes scale with Dynamic Type through @ScaledMetric relative to a text style.
public enum TypeRole: Sendable {
    /// Rows, fold lines' preview, controls: 15/20 (body default in the mockup).
    case row
    /// The fold line: 14.5.
    case fold
    /// A conversation's message count beside the sender: 12.5.
    case count
    /// Times, headings, meta: 13/18.
    case meta
    /// Secondary lines: 14 ("to me", the address, the meta line).
    case small
    /// Tabs: 15/20.
    case tab
    /// The band's title and sheet titles: 17.
    case bandTitle
    /// Message text and the composer: 16/24.
    case body
    /// Connect's steps: 15.5/21.
    case step
    /// Connect's lead paragraph: 16/23.
    case lead
    /// The conversation's subject: 24/29.
    case subject
    /// Connect's heading: 30/35.
    case display
    /// The account letter in a row: 10.5.
    case chipSmall
    /// The account letter in the drawer: 12.
    case chip

    var size: CGFloat {
        switch self {
        case .row, .tab: 15
        case .fold: 14.5
        case .count: 12.5
        case .meta: 13
        case .small: 14
        case .bandTitle: 17
        case .body, .lead: 16
        case .step: 15.5
        case .subject: 24
        case .display: 30
        case .chipSmall: 10.5
        case .chip: 12
        }
    }

    var lineHeight: CGFloat? {
        switch self {
        case .row, .tab: 20
        case .meta: 18
        case .body: 24
        case .lead: 23
        case .step: 21
        case .subject: 29
        case .display: 35
        default: nil
        }
    }

    var textStyle: Font.TextStyle {
        switch self {
        case .row, .fold, .tab, .step: .body
        case .count, .chipSmall, .chip: .caption
        case .meta, .small: .footnote
        case .bandTitle: .headline
        case .body, .lead: .body
        case .subject: .title2
        case .display: .largeTitle
        }
    }

    var tracking: CGFloat {
        switch self {
        case .subject: -0.015 * 24
        case .display: -0.02 * 30
        default: 0
        }
    }
}

/// CSS weights onto the system's steps: 450 reads as regular, 500 medium, 600–650 semibold,
/// 680 and up bold. (SwiftUI offers no in-between weights; see the report.)
func cssWeight(_ w: Int) -> Font.Weight {
    switch w {
    case ..<475: .regular
    case ..<575: .medium
    case ..<675: .semibold
    default: .bold
    }
}

struct InboxFontModifier: ViewModifier {
    @ScaledMetric private var size: CGFloat
    @ScaledMetric private var lineHeight: CGFloat
    let weight: Font.Weight
    let tabular: Bool
    let tracking: CGFloat
    let hasLineHeight: Bool

    init(_ role: TypeRole, weight: Font.Weight, tabular: Bool) {
        _size = ScaledMetric(wrappedValue: role.size, relativeTo: role.textStyle)
        _lineHeight = ScaledMetric(wrappedValue: role.lineHeight ?? role.size * 1.25, relativeTo: role.textStyle)
        hasLineHeight = role.lineHeight != nil
        self.weight = weight
        self.tabular = tabular
        self.tracking = role.tracking
    }

    func body(content: Content) -> some View {
        let font = Font.system(size: size, weight: weight)
        // The system face's natural line is about 1.19 × size; the CSS line height adds the rest.
        let spacing = hasLineHeight ? max(0, lineHeight - size * 1.19) : 0
        content
            .font(tabular ? font.monospacedDigit() : font)
            .lineSpacing(spacing)
            .tracking(tracking)
    }
}

extension View {
    func inboxFont(_ role: TypeRole, weight: Int = 400, tabular: Bool = false) -> some View {
        modifier(InboxFontModifier(role, weight: cssWeight(weight), tabular: tabular))
    }
}
