import XCTest

final class SceneResolutionPolicyTests: XCTestCase {
    func testOnlySustainedSlowFramesTriggerReduction() {
        var policy = SceneResolutionPolicy(ceiling: 6_000_000)
        for duration in [0.028, 0.017, 0.025, 0.014, 0.026, 0.015, 0.025, 0.014] {
            XCTAssertFalse(policy.isSustainedLoad(gpuTime: duration, frameRate: 30))
        }
        for duration in [0.025, 0.014, 0.023, 0.023, 0.016, 0.024, 0.026] {
            XCTAssertFalse(policy.isSustainedLoad(gpuTime: duration, frameRate: 30))
        }
        XCTAssertTrue(policy.isSustainedLoad(gpuTime: 0.025, frameRate: 30))
        XCTAssertTrue(policy.reduce())
        XCTAssertEqual(policy.budget, 4_320_000)
        XCTAssertFalse(policy.isSustainedLoad(gpuTime: 0.025, frameRate: 30))
    }

    func testBudgetUsesActualPixelsBelowTheSelectedQualityCeiling() {
        for ceiling: Double in [1_600_000, 6_000_000, 16_600_000] {
            var policy = SceneResolutionPolicy(ceiling: ceiling)
            let first = min(ceiling, 4_000_000) * 0.72
            XCTAssertTrue(policy.reduce(renderedPixels: 4_000_000))
            XCTAssertEqual(policy.budget, first)
            XCTAssertTrue(policy.reduce())
            XCTAssertTrue(policy.reduce())
            XCTAssertEqual(policy.budget, first * 0.72 * 0.72)
            XCTAssertFalse(policy.reduce())
        }
    }

    func testMemoryPressureIgnoresRepeatedEventsWhileSceneAlreadyUnloaded() {
        var policy = SceneResolutionPolicy(ceiling: 6_000_000)
        // First warning while hidden releases scene without consuming a quality reduction step.
        XCTAssertEqual(
            policy.handleMemoryPressure(isCritical: false, isActive: false, hasLoadedScene: true, renderedPixels: 4_000_000, now: 10),
            .releaseUntilActive
        )
        XCTAssertEqual(policy.budget, 6_000_000)

        // Subsequent warnings while unloaded must be ignored instead of draining reductions or failing permanently.
        for t in [12.0, 20.0, 40.0, 60.0] {
            XCTAssertEqual(
                policy.handleMemoryPressure(isCritical: false, isActive: false, hasLoadedScene: false, renderedPixels: nil, now: t),
                .ignore
            )
            XCTAssertEqual(
                policy.handleMemoryPressure(isCritical: true, isActive: false, hasLoadedScene: false, renderedPixels: nil, now: t + 1),
                .ignore
            )
        }
        XCTAssertTrue(policy.canReduce)
        XCTAssertEqual(policy.budget, 6_000_000)
    }

    func testActiveMemoryPressureCooldownAndCriticalRecovery() {
        var policy = SceneResolutionPolicy(ceiling: 6_000_000)
        XCTAssertEqual(
            policy.handleMemoryPressure(isCritical: false, isActive: true, hasLoadedScene: true, renderedPixels: 4_000_000, now: 100),
            .reloadReduced
        )
        // Burst warning within cooldown does not immediately drop another step.
        XCTAssertEqual(
            policy.handleMemoryPressure(isCritical: false, isActive: true, hasLoadedScene: true, renderedPixels: 2_880_000, now: 105),
            .ignore
        )
        // After cooldown, remaining two reductions can step down, then warning stays alive at minimum floor.
        XCTAssertEqual(
            policy.handleMemoryPressure(isCritical: false, isActive: true, hasLoadedScene: true, renderedPixels: 2_880_000, now: 120),
            .reloadReduced
        )
        XCTAssertEqual(
            policy.handleMemoryPressure(isCritical: false, isActive: true, hasLoadedScene: true, renderedPixels: 2_073_600, now: 140),
            .reloadReduced
        )
        XCTAssertFalse(policy.canReduce)
        XCTAssertEqual(
            policy.handleMemoryPressure(isCritical: false, isActive: true, hasLoadedScene: true, renderedPixels: 1_492_992, now: 160),
            .ignore
        )
        // Critical pressure at minimum floor suspends until `.normal` rather than failing permanently.
        XCTAssertEqual(
            policy.handleMemoryPressure(isCritical: true, isActive: true, hasLoadedScene: true, renderedPixels: 1_492_992, now: 165),
            .releaseUntilNormal
        )
    }
}
