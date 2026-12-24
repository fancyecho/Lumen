import CoreGraphics
import XCTest

final class ArtworkPlacementTests: XCTestCase {
    private let card = CGSize(width: 160, height: 90)

    /// Regression: square Workshop previews lost the subject's head in a 16:9 card.
    func testSquareInWideCardKeepsSubjectNearTheTop() {
        let head = CGPoint(x: 0.5, y: 0.15)
        let rect = ArtworkPlacement.fill(CGSize(width: 960, height: 960), in: card, focus: head)
        XCTAssertEqual(rect.size, CGSize(width: 160, height: 160))
        let shown = head.y * rect.height + rect.minY
        XCTAssertTrue((0...card.height).contains(shown))
        XCTAssertEqual(rect.minY, 0, "The top edge is reached before the head can be centred")
    }

    func testFocusIsCentredWhenThereIsRoom() {
        let rect = ArtworkPlacement.fill(CGSize(width: 100, height: 100), in: card, focus: CGPoint(x: 0.5, y: 0.5))
        XCTAssertEqual(rect.midY, card.height / 2, accuracy: 0.001)
    }

    func testNeverLeavesAGapAtAnyEdge() {
        let sizes = [CGSize(width: 960, height: 960), CGSize(width: 3528, height: 1440), CGSize(width: 540, height: 960), CGSize(width: 160, height: 90)]
        for size in sizes {
            for frame in [card, CGSize(width: 300, height: 540), CGSize(width: 62, height: 38)] {
                for point in [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0.3, y: 0.8)] {
                    let rect = ArtworkPlacement.fill(size, in: frame, focus: point)
                    XCTAssertLessThanOrEqual(rect.minX, 0.001)
                    XCTAssertLessThanOrEqual(rect.minY, 0.001)
                    XCTAssertGreaterThanOrEqual(rect.maxX, frame.width - 0.001)
                    XCTAssertGreaterThanOrEqual(rect.maxY, frame.height - 0.001)
                    XCTAssertEqual(rect.width / rect.height, size.width / size.height, accuracy: 0.001)
                }
            }
        }
    }

    func testEmptySizesDoNotProduceNaN() {
        XCTAssertEqual(ArtworkPlacement.fill(.zero, in: card, focus: .zero), CGRect(origin: .zero, size: card))
    }

    func testFocusOfAFlatImageStaysInsideIt() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let focus = ArtworkFocus.find(in: try XCTUnwrap(context.makeImage()))
        XCTAssertTrue((0...1).contains(focus.x) && (0...1).contains(focus.y))
    }
}
