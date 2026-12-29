import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

public extension SignatureImage {
    /// Decode only the first frame. ImageIO handles orientation and subsamples large camera images.
    static func prepare(from rawData: Data, maxDisplayWidth: Int = 140, alt: String = "",
                        linkURL: String? = nil) -> SignatureImage? {
        guard maxDisplayWidth > 0,
              let source = CGImageSourceCreateWithData(rawData as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int,
              let h = info[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { return nil }
        let rotated = (5...8).contains(info[kCGImagePropertyOrientation] as? Int ?? 1)
        let width = rotated ? h : w
        let longest = Double(max(w, h))
        let scale = min(1, Double(maxDisplayWidth) * 2 / Double(width))
        var limit = Int(min(4096, longest * scale).rounded(.down))

        while limit > 0 {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: limit
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            for quality in [nil, 0.9, 0.75, 0.55, 0.35] as [Double?] {
                let type: UTType = quality == nil ? .png : .jpeg
                let bytes = NSMutableData()
                guard let destination = CGImageDestinationCreateWithData(bytes, type.identifier as CFString, 1, nil)
                else { continue }
                let properties = quality.map { [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary }
                CGImageDestinationAddImage(destination, image, properties)
                guard CGImageDestinationFinalize(destination), bytes.length <= 256 * 1024 else { continue }
                return SignatureImage(mime: quality == nil ? "image/png" : "image/jpeg", data: bytes as Data,
                                      width: max(1, (image.width + 1) / 2), height: max(1, (image.height + 1) / 2),
                                      alt: alt, linkURL: linkURL)
            }
            limit /= 2
        }
        return nil
    }
}
