import Testing
@testable import InboxUI

@Suite struct OKLCHTests {
    func close(_ a: OKLCH.RGB, _ r: Double, _ g: Double, _ b: Double, _ tol: Double = 5e-4) -> Bool {
        abs(a.red - r) < tol && abs(a.green - g) < tol && abs(a.blue - b) < tol
    }

    @Test func indigoLightIsTheDocumentedSRGB() {
        let c = AccentHue.indigo.oklch(dark: false).sRGB
        #expect(close(c, 0.2621, 0.3741, 0.7396))
        #expect(c.inGamut)
    }

    @Test func indigoDarkIsTheDocumentedSRGB() {
        let c = AccentHue.indigo.oklch(dark: true).sRGB
        #expect(close(c, 0.5187, 0.6321, 0.9415))
        #expect(c.inGamut)
    }

    @Test func indigoInDisplayP3() {
        #expect(close(AccentHue.indigo.oklch(dark: false).displayP3, 0.2858, 0.3710, 0.7155))
        #expect(close(AccentHue.indigo.oklch(dark: true).displayP3, 0.5411, 0.6287, 0.9182))
    }

    @Test func paperPagesMatchTheMockup() {
        let light = PageTone.paper.page(dark: false).sRGB.clamped
        #expect(Int((light.red * 255).rounded()) == 0xFB)
        #expect(Int((light.green * 255).rounded()) == 0xFB)
        #expect(Int((light.blue * 255).rounded()) == 0xFA)
        let dark = PageTone.paper.page(dark: true).sRGB.clamped
        #expect(Int((dark.red * 255).rounded()) == 0x11)
        #expect(Int((dark.blue * 255).rounded()) == 0x12)
    }

    @Test func whiteAndBlackRoundTrip() {
        #expect(close(OKLCH(1, 0, 0).sRGB, 1, 1, 1, 1e-3))
        #expect(close(OKLCH(0, 0, 0).sRGB, 0, 0, 0, 1e-6))
    }

    @Test func increaseContrastStepsAwayFromThePage() {
        #expect(AccentHue.indigo.oklch(dark: false, increaseContrast: true).lightness < AccentHue.indigo.oklch(dark: false).lightness)
        #expect(AccentHue.indigo.oklch(dark: true, increaseContrast: true).lightness > AccentHue.indigo.oklch(dark: true).lightness)
        #expect(AccentHue.indigo.oklch(dark: false, increaseContrast: true).sRGB.inGamut)
        #expect(AccentHue.indigo.oklch(dark: true, increaseContrast: true).sRGB.inGamut)
    }

    @Test func outOfGamutIsReported() {
        #expect(!OKLCH(0.7, 0.4, 150).sRGB.inGamut)
    }
}
