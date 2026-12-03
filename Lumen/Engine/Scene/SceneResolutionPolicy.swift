/// A scene may step down from its selected quality ceiling until the renderer is recreated
/// or the user explicitly selects a different quality.
struct SceneResolutionPolicy {
    enum MemoryPressureAction: Equatable {
        /// Scene is already unloaded, on cooldown, or already at minimum budget under warning pressure.
        case ignore
        /// Desktop is inactive/occluded: release GPU/RAM without consuming a quality step and reload when visible.
        case releaseUntilActive
        /// Active scene stepped down its pixel budget: release and reload at the lower resolution.
        case reloadReduced
        /// Active scene hit critical pressure at minimum budget: release temporarily and recover on `.normal`.
        case releaseUntilNormal
    }

    private static let samplesPerWindow = 8
    private static let warningCooldownSeconds: Double = 15
    private var sampleCount = 0
    private var slowSamples = 0
    private var remainingReductions = 3
    private var lastWarningReduction: Double?
    private(set) var budget: Double

    init(ceiling: Double) {
        budget = ceiling
    }

    var canReduce: Bool { remainingReductions > 0 }

    mutating func resetSamples() {
        sampleCount = 0
        slowSamples = 0
    }

    mutating func isSustainedLoad(gpuTime: Double, frameRate: Int) -> Bool {
        guard gpuTime.isFinite, gpuTime > 0 else { return false }
        // A 30 fps desktop probe dropped presents at 22–27 ms; 15 ms maintained its cadence.
        let limit = 0.65 / Double(max(frameRate, 1))
        sampleCount += 1
        if gpuTime > limit { slowSamples += 1 }
        guard sampleCount == Self.samplesPerWindow else { return false }
        let overloaded = slowSamples >= 6
        resetSamples()
        return overloaded
    }

    @discardableResult
    mutating func reduce(renderedPixels: Double? = nil) -> Bool {
        guard canReduce else { return false }
        // A small canvas can start far below the selected ceiling, even at Native quality.
        budget = min(budget, renderedPixels ?? budget) * 0.72
        remainingReductions -= 1
        resetSamples()
        return true
    }

    /// Decides how a scene should respond to an OS memory-pressure notification without
    /// permanently killing playback during transient warnings from other apps.
    mutating func handleMemoryPressure(
        isCritical: Bool,
        isActive: Bool,
        hasLoadedScene: Bool,
        renderedPixels: Double?,
        now: Double
    ) -> MemoryPressureAction {
        guard hasLoadedScene else { return .ignore }
        guard isActive else { return .releaseUntilActive }
        if !isCritical, let last = lastWarningReduction, now - last < Self.warningCooldownSeconds {
            return .ignore
        }
        if reduce(renderedPixels: renderedPixels) {
            if !isCritical { lastWarningReduction = now }
            return .reloadReduced
        }
        return isCritical ? .releaseUntilNormal : .ignore
    }
}
