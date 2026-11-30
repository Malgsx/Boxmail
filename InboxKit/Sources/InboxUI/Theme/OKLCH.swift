import Foundation

/// A colour in OKLCH (lightness 0…1, chroma, hue in degrees), the space style.md writes its
/// accents and page tones in.
///
/// Conversion (Björn Ottosson, "A perceptual color space for image processing", 2020):
///
///     a = C·cos(h), b = C·sin(h)
///     l' = L + 0.3963377774a + 0.2158037573b
///     m' = L − 0.1055613458a − 0.0638541728b
///     s' = L − 0.0894841775a − 1.2914855480b
///     (l, m, s) = (l'³, m'³, s'³)
///     linear sRGB = [ 4.0767416621 −3.3077115913  0.2309699292
///                    −1.2684380046  2.6097574011 −0.3413193965
///                    −0.0041960863 −0.7034186147  1.7076147010 ] · (l, m, s)
///     sRGB = 12.92·x            for x ≤ 0.0031308
///            1.055·x^(1/2.4) − 0.055 otherwise
///
/// Display P3 shares sRGB's transfer curve and white point; its linear values come from linear
/// sRGB through CIE XYZ (D65): linear sRGB → XYZ (IEC 61966-2-1) → linear P3 (SMPTE EG 432-1).
///
/// The accents this build ships, worked through (gamma-encoded, 0…1; all inside sRGB, so the
/// sRGB value is exact and P3 is given for reference):
///
///     Indigo light  oklch(0.515 0.15 268) → sRGB (0.2621, 0.3741, 0.7396) #435FBD
///                                          P3   (0.2858, 0.3710, 0.7155)
///     Indigo dark   oklch(0.72 0.12 268)  → sRGB (0.5187, 0.6321, 0.9415) #84A1F0
///                                          P3   (0.5411, 0.6287, 0.9182)
///     Paper light   oklch(0.988 0.0015 95) → sRGB #FBFBFA (the mockup's --page)
///     Paper dark    oklch(0.178 0.003 285) → sRGB #111112
public struct OKLCH: Sendable, Hashable {
    public var lightness: Double
    public var chroma: Double
    public var hue: Double

    public init(_ lightness: Double, _ chroma: Double, _ hue: Double) {
        self.lightness = lightness
        self.chroma = chroma
        self.hue = hue
    }

    public struct RGB: Sendable, Hashable {
        public var red: Double
        public var green: Double
        public var blue: Double
        public init(_ red: Double, _ green: Double, _ blue: Double) {
            self.red = red
            self.green = green
            self.blue = blue
        }
        func map(_ f: (Double) -> Double) -> RGB { RGB(f(red), f(green), f(blue)) }
        /// Inside 0…1 on every channel, with a hair of tolerance for rounding.
        public var inGamut: Bool { [red, green, blue].allSatisfy { $0 >= -1e-4 && $0 <= 1 + 1e-4 } }
        public var clamped: RGB { map { min(1, max(0, $0)) } }
    }

    /// Linear-light sRGB, unclamped.
    public var linearSRGB: RGB {
        let radians = hue * .pi / 180
        let a = chroma * cos(radians), b = chroma * sin(radians)
        let l_ = lightness + 0.3963377774 * a + 0.2158037573 * b
        let m_ = lightness - 0.1055613458 * a - 0.0638541728 * b
        let s_ = lightness - 0.0894841775 * a - 1.2914855480 * b
        let l = l_ * l_ * l_, m = m_ * m_ * m_, s = s_ * s_ * s_
        return RGB(
            4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
            -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
            -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
        )
    }

    /// Gamma-encoded sRGB, unclamped (check `inGamut`).
    public var sRGB: RGB { linearSRGB.map(OKLCH.encode) }

    /// Gamma-encoded Display P3, unclamped.
    public var displayP3: RGB {
        let c = linearSRGB
        let x = 0.4123907993 * c.red + 0.3575843394 * c.green + 0.1804807884 * c.blue
        let y = 0.2126390059 * c.red + 0.7151686788 * c.green + 0.0721923054 * c.blue
        let z = 0.0193308187 * c.red + 0.1191947798 * c.green + 0.9505321522 * c.blue
        return RGB(
            2.4934969119 * x - 0.9313836179 * y - 0.4027107845 * z,
            -0.8294889696 * x + 1.7626640603 * y + 0.0236246858 * z,
            0.0358458302 * x - 0.0761723893 * y + 0.9568845240 * z
        ).map(OKLCH.encode)
    }

    /// The same hue and chroma, lighter or darker by `delta` (style.md's "page + 0.025").
    public func adding(lightness delta: Double) -> OKLCH { OKLCH(lightness + delta, chroma, hue) }

    static func encode(_ x: Double) -> Double {
        let v = abs(x)
        let e = v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
        return x < 0 ? -e : e
    }
}
