import CoreGraphics
import Foundation
import Testing
@testable import InboxUI

@MainActor
@Suite struct ProfilePictureTests {
    private func picture(_ side: Int) -> Data {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ProfilePictures.jpeg(ctx.makeImage()!)!
    }

    /// A chosen picture is kept small, per account, survives a new launch, and can be taken off.
    @Test func keptPerAccountAndRemoved() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let a = AccountID("jchlabs"), b = AccountID("gmail")
        let pictures = ProfilePictures(folder: folder)
        #expect(pictures.image(for: a) == nil)
        #expect(pictures.set(picture(2000), for: a))
        #expect(pictures.image(for: a) != nil)
        #expect(pictures.image(for: b) == nil)
        let kept = try Data(contentsOf: folder.appendingPathComponent("jchlabs.jpg"))
        let stored = try #require(ProfilePictures.decode(kept, side: 4000))
        #expect(max(stored.width, stored.height) <= 512)
        #expect(ProfilePictures(folder: folder).image(for: a) != nil)
        #expect(!pictures.set(Data("not a picture".utf8), for: b))
        pictures.remove(for: a)
        #expect(pictures.image(for: a) == nil)
        #expect(ProfilePictures(folder: folder).image(for: a) == nil)
    }
}
