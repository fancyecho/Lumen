import XCTest

final class GridNavigationTests: XCTestCase {
    private func move(_ index: Int?, _ key: PageKey, count: Int = 10, columns: Int = 4) -> Int? {
        GridNavigation.index(after: index, key: key, count: count, columns: columns)
    }

    func testStartsAtTheFirstPicture() {
        XCTAssertEqual(move(nil, .down), 0)
        XCTAssertNil(move(nil, .down, count: 0))
    }

    func testStopsAtTheEdges() {
        XCTAssertEqual(move(0, .left), 0)
        XCTAssertEqual(move(9, .right), 9)
        XCTAssertEqual(move(2, .up), 2)
        XCTAssertEqual(move(9, .down), 9)
    }

    /// Ten pictures in rows of four: the last row has two.
    func testMovesDownIntoAShorterLastRow() {
        XCTAssertEqual(move(1, .down), 5)
        XCTAssertEqual(move(5, .down), 9)
        XCTAssertEqual(move(7, .down), 9)
        XCTAssertEqual(move(9, .up), 5)
    }

    func testColumnsMatchTheAdaptiveGrid() {
        XCTAssertEqual(GridNavigation.columns(in: 1200, minimum: 280, spacing: 24), 4)
        XCTAssertEqual(GridNavigation.columns(in: 1192, minimum: 280, spacing: 24), 4)
        XCTAssertEqual(GridNavigation.columns(in: 1191, minimum: 280, spacing: 24), 3)
        XCTAssertEqual(GridNavigation.columns(in: 100, minimum: 280, spacing: 24), 1)
    }
}
