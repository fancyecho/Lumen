import XCTest

final class ShaderPalettesTests: XCTestCase {
    private func luminance(_ hex: UInt32) -> Double {
        let r = Double((hex >> 16) & 0xFF), g = Double((hex >> 8) & 0xFF), b = Double(hex & 0xFF)
        return (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255
    }

    /// Every shader reads the four colours as ground, two tones and a highlight.
    func testPalettesRunFromDarkToLight() {
        for palette in ShaderPalettes.all {
            XCTAssertEqual(palette.count, 4)
            XCTAssertLessThan(luminance(palette[0]), 0.1)
            XCTAssertLessThan(luminance(palette[0]), luminance(palette[1]))
            XCTAssertGreaterThan(luminance(palette[3]), luminance(palette[1]))
        }
    }

    func testDeckDealsEveryPaletteBeforeRepeatingAndNeverTwiceInARow() {
        var deck = PaletteDeck()
        let dealt = (0..<ShaderPalettes.all.count * 6).map { _ in deck.next() }
        XCTAssertEqual(Set(dealt.prefix(ShaderPalettes.all.count)).count, ShaderPalettes.all.count)
        XCTAssertFalse(zip(dealt, dealt.dropFirst()).contains { $0 == $1 })
    }
}
