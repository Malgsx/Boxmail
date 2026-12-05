import Foundation
import ImageIO
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// The picture the person chose for each of their accounts, shown where the account's letter
/// would be. Kept on this iPhone only (a small JPEG per account); nothing is sent to the Mac or
/// to anyone the person writes to.
@MainActor @Observable
public final class ProfilePictures {
    public static let shared = ProfilePictures()
    public static let title = "Profile pictures"

    private var version = 0
    @ObservationIgnored private var images: [AccountID: Image] = [:]
    @ObservationIgnored private var missing: Set<AccountID> = []
    @ObservationIgnored private let folder: URL

    public init(folder: URL? = nil) {
        self.folder = folder ?? (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory).appendingPathComponent("ProfilePictures", isDirectory: true)
    }

    private func file(_ account: AccountID) -> URL {
        let safe = account.rawValue.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : "_" }.joined()
        return folder.appendingPathComponent(safe + ".jpg")
    }

    /// The account's picture, if one was chosen.
    public func image(for account: AccountID) -> Image? {
        _ = version
        if let known = images[account] { return known }
        guard !missing.contains(account) else { return nil }
        guard let data = try? Data(contentsOf: file(account)), let cg = Self.decode(data, side: 256) else {
            missing.insert(account)
            return nil
        }
        let image = Image(decorative: cg, scale: 1)
        images[account] = image
        return image
    }

    /// Keeps a picture (any image file's bytes), cut down to a small square-ish JPEG. False when
    /// the bytes aren't a picture.
    @discardableResult
    public func set(_ data: Data, for account: AccountID) -> Bool {
        guard let cg = Self.decode(data, side: 512), let jpeg = Self.jpeg(cg) else { return false }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard (try? jpeg.write(to: file(account), options: .atomic)) != nil else { return false }
        missing.remove(account)
        images[account] = Image(decorative: cg, scale: 1)
        version &+= 1
        return true
    }

    public func remove(for account: AccountID) {
        try? FileManager.default.removeItem(at: file(account))
        images[account] = nil
        missing.insert(account)
        version &+= 1
    }

    static func decode(_ data: Data, side: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: side]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func jpeg(_ image: CGImage) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }
}

/// An account's picture in a circle, or nothing when it has none.
public struct ProfilePictureView: View {
    let account: AccountID
    let side: CGFloat
    public init(account: AccountID, side: CGFloat) {
        self.account = account
        self.side = side
    }

    public var body: some View {
        if let image = ProfilePictures.shared.image(for: account) {
            image.resizable().scaledToFill().frame(width: side, height: side).clipShape(Circle()).accessibilityHidden(true)
        }
    }
}
