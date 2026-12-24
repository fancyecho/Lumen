import CoreGraphics
import XCTest

final class BackdropPainterTests: XCTestCase {
    private func bytes(_ image: CGImage) -> [UInt8] {
        [UInt8](image.dataProvider?.data as Data? ?? Data())
    }

    /// Regression: a gradient of a few levels across the window showed as wide flat bands.
    func testSlowGradientHasNoWideFlatBands() throws {
        let width = 1200, height = 4
        var pixels = [Float](repeating: 1, count: width * height * 4)
        for row in 0..<height {
            for column in 0..<width {
                let value = (40 + 4 * Float(column) / Float(width)) / 255
                for channel in 0..<3 { pixels[(row * width + column) * 4 + channel] = value }
            }
        }
        let output = bytes(try XCTUnwrap(BackdropPainter.finish(pixels, width: width, height: height, style: .plain)))
        var longest = 0, run = 1
        for column in 1..<width {
            run = output[column * 4] == output[(column - 1) * 4] ? run + 1 : 1
            longest = max(longest, run)
        }
        XCTAssertLessThan(longest, 24, "300 px per level without noise")
        let left = (0..<200).reduce(0) { $0 + Int(output[$1 * 4]) }, right = (1000..<1200).reduce(0) { $0 + Int(output[$1 * 4]) }
        XCTAssertEqual(Double(right - left) / 200, 3.33, accuracy: 0.35, "Noise must not shift the tone")
    }

    /// Regression: the shading started with a corner, a crease across the window at 72 % height.
    func testRoomShadingHasNoCrease() {
        let light = (0...1000).map { BackdropPainter.roomLight(x: 0.5, y: Float($0) / 1000) }
        let slopes = zip(light.dropFirst(), light).map { $0 - $1 }
        let bends = zip(slopes.dropFirst(), slopes).map { abs($0 - $1) }
        XCTAssertLessThan(bends.max() ?? 1, 0.0001)
        XCTAssertLessThan(light[0], 0.7)
        XCTAssertLessThan(light[1000], 0.65)
        XCTAssertGreaterThan(light[400], 0.95)
    }

    func testRejectsShortInput() {
        XCTAssertNil(BackdropPainter.finish([0, 0, 0, 1], width: 2, height: 2, style: .plain))
    }
}
