import SwiftUI

/// The mockup's line glyphs (22 pt box, 1.5 stroke), drawn with SF Symbols at a light weight
/// so they follow Dynamic Type and Bold Text.
public enum Glyph: String, Sendable {
    case menu = "line.3.horizontal"
    case search = "magnifyingglass"
    case pen = "pencil"
    case back = "chevron.left"
    case archive = "archivebox"
    case trash = "trash"
    case more = "ellipsis"
    case reply = "arrowshape.turn.up.left"
    case forward = "arrowshape.turn.up.right"
    case replyAll = "arrowshape.turn.up.left.2"
    case star = "star"
    case starFilled = "star.fill"
    case clip = "paperclip"
    case inbox = "tray"
    case draft = "doc"
    case sent = "paperplane"
    case allMail = "envelope"
    case spam = "exclamationmark.octagon"
    case settings = "slider.horizontal.3"
    case file = "doc.text"
    case photo = "photo"
    case close = "xmark"
    case envelopeOpen = "envelope.open"
}

struct GlyphView: View {
    let glyph: Glyph
    var size: CGFloat = 19
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    var body: some View {
        Image(systemName: glyph.rawValue)
            .font(.system(size: size * scale, weight: .light))
            .accessibilityHidden(true)
    }
}

/// A band control: the mockup's 40 pt button grown to the 44 pt minimum target.
struct BandButton: View {
    let glyph: Glyph
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            GlyphView(glyph: glyph)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// The account's letter: neutral fill, muted letter, never a colour. With a picture chosen for
/// the account (ProfilePictures), the picture instead.
struct AccountChip: View {
    let letter: String
    var large = false
    var account: AccountID? = nil
    @Environment(\.palette) private var palette
    @ScaledMetric(relativeTo: .caption) private var side: CGFloat = 17
    @ScaledMetric(relativeTo: .caption) private var largeSide: CGFloat = 22

    var body: some View {
        let size = large ? largeSide : side
        if let account, ProfilePictures.shared.image(for: account) != nil {
            ProfilePictureView(account: account, side: size + (large ? 6 : 3))
        } else {
            chip
        }
    }

    private var chip: some View {
        Text(letter)
            .inboxFont(large ? .chip : .chipSmall, weight: 650)
            .foregroundStyle(palette.muted)
            .frame(width: large ? largeSide : side, height: large ? largeSide : side)
            .background(palette.fill, in: RoundedRectangle(cornerRadius: large ? 6 : 4.5, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A hairline: 1 pt in the hairline colour.
struct Hairline: View {
    @Environment(\.palette) private var palette
    var body: some View {
        Rectangle().fill(palette.hairline).frame(height: 1).accessibilityHidden(true)
    }
}
