import XCTest

final class MotionEaseTests: XCTestCase {
    private func run(_ ease: inout MotionEase, seconds: Double) -> [Double] {
        (0..<Int(seconds * 60)).map { _ in ease.advance(by: 1.0 / 60) * 60 }
    }

    func testStartsAtFullSpeedWhenNotEased() {
        var ease = MotionEase()
        ease.set(running: true, eased: false)
        XCTAssertEqual(ease.advance(by: 0.016), 0.016, accuracy: 1e-9)
    }

    func testGlidesToAStopWithoutJumping() {
        var ease = MotionEase()
        ease.set(running: true, eased: false)
        ease.set(running: false, eased: true)
        XCTAssertTrue(ease.isCoasting)
        let speeds = run(&ease, seconds: 1)
        XCTAssertGreaterThan(speeds[0], 0.95)
        XCTAssertTrue(zip(speeds, speeds.dropFirst()).allSatisfy { $0 - $1 > -1e-9 && $0 - $1 < 0.06 })
        XCTAssertFalse(ease.isCoasting)
        XCTAssertEqual(ease.advance(by: 0.5), 0)
    }

    /// Changing one's mind halfway continues from the current speed.
    func testResumingWhileCoastingContinuesFromThere() {
        var ease = MotionEase()
        ease.set(running: true, eased: false)
        ease.set(running: false, eased: true)
        let slowed = run(&ease, seconds: 0.35).last ?? 0
        ease.set(running: true, eased: true)
        XCTAssertFalse(ease.isCoasting)
        XCTAssertEqual(run(&ease, seconds: 0.02).first ?? 0, slowed, accuracy: 0.08)
        XCTAssertEqual(run(&ease, seconds: 1).last ?? 0, 1, accuracy: 1e-9)
    }

    func testImmediateStopForSleepAndLock() {
        var ease = MotionEase()
        ease.set(running: true, eased: false)
        ease.set(running: false, eased: false)
        XCTAssertFalse(ease.isCoasting)
        XCTAssertEqual(ease.advance(by: 0.1), 0)
    }
}
