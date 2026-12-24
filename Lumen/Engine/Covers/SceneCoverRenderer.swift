import CoreGraphics
import CoreMedia
import Foundation
import Metal

/// Renders a Wallpaper Engine scene offscreen into its gallery cover: a still of the whole scene
/// and a short silent loop that starts on exactly that still.
///
/// The only picture a scene ships with is its Workshop preview, nearly always a square and often
/// 160–256 px. Cropped into a wide card it lost the top and bottom of the artwork — on portraits,
/// the head — and looked blurred. Lumen can draw the scene itself, so it does, once.
///
/// Cost: one load plus about 200 small frames, so a second or two of GPU time per scene in its lifetime.
enum SceneCoverRenderer {
    enum Failure: LocalizedError {
        case metal(String)
        case blank

        var errorDescription: String? {
            switch self {
            case .metal(let step): "Cover rendering failed: \(step)"
            case .blank: "The scene stayed blank."
            }
        }
    }

    /// Covers a 1920×1080 area: sharp on Home's stage and in the menu bar panel at 2×.
    static let stillSize = SIMD2<Float>(1920, 1080)
    private static let pixelBudget = 3_200_000.0
    private static let clipHeight = 540.0
    private static let clipMaxWidth = 1280.0
    private static let clipFrameRate = 24
    private static let clipSeconds = 5.0
    private static let clipFadeSeconds = 0.8
    private static let clipBitRate = 2_500_000

    /// Intros, fades and particle systems have settled by then. Simulated in coarser steps than
    /// the desktop's frame rate, which particles and scripts tolerate and which halves the work.
    private static let settleSeconds = 4.0
    private static let settleStep = 1.0 / 15
    /// Scenes that open on black get this many more settle periods before Lumen gives up.
    private static let blankRetries = 3

    static func render(_ source: SceneLoopRecorder.Source, stillTo stillURL: URL, clipTo clipURL: URL) throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw Failure.metal("no device")
        }
        let instance = try SceneLoader.load(SceneLoader.Request(
            folder: source.folder, entry: source.entry, assets: source.assets, values: source.values,
            displaySize: stillSize, pixelBudget: pixelBudget, device: device, queue: queue
        ))
        // Video textures follow the wall clock; everything else renders as fast as the GPU allows.
        let videos = instance.textures.videoTextures
        videos.forEach { $0.setPlaying(true) }
        defer { videos.forEach { $0.setPlaying(false) } }
        var stage = Stage(instance: instance, queue: queue, isRealTime: !videos.isEmpty)

        var still: CGImage?
        for _ in 0...blankRetries where still == nil {
            for _ in 0..<Int(settleSeconds / settleStep) { try stage.advance(by: settleStep) }
            let image = try readBack(instance.outputTexture, device: device, queue: queue)
            if !isBlank(image) { still = image }
        }
        guard let still else { throw Failure.blank }
        try MediaInspector.writeJPEG(still, to: stillURL, quality: 0.86)
        try recordClip(&stage, device: device, queue: queue, to: clipURL)
    }

    /// Steps a scene through time with nobody at the pointer, at midday.
    private struct Stage {
        let instance: SceneInstance
        let queue: MTLCommandQueue
        let isRealTime: Bool
        private var time = 0.0
        private let started = Date()

        init(instance: SceneInstance, queue: MTLCommandQueue, isRealTime: Bool) {
            self.instance = instance
            self.queue = queue
            self.isRealTime = isRealTime
        }

        mutating func advance(by step: Double) throws {
            time += step
            if isRealTime {
                let wait = started.addingTimeInterval(time).timeIntervalSinceNow
                if wait > 0 { Thread.sleep(forTimeInterval: wait) }
            }
            try autoreleasepool {
                guard let buffer = queue.makeCommandBuffer() else { throw Failure.metal("command buffer") }
                let centre = SIMD2<Float>(0.5, 0.5)
                instance.encode(into: buffer, frame: SceneInstance.Frame(
                    time: Float(time), delta: Float(step), pointerCanvas: nil, daytime: 0.5,
                    pointer: centre, pointerLast: centre, cameraOffset: .zero, parallax: centre
                ))
                buffer.commit()
                buffer.waitUntilCompleted()
                guard buffer.status == .completed else { throw Failure.metal("frame") }
            }
        }
    }

    // MARK: Still

    private static func readBack(_ texture: MTLTexture, device: MTLDevice, queue: MTLCommandQueue) throws -> CGImage {
        let width = texture.width, height = texture.height, bytesPerRow = width * 4
        guard let shared = SceneLoopRecorder.makeTexture(device, width, height, format: texture.pixelFormat, usage: .shaderRead, shared: true),
              let buffer = queue.makeCommandBuffer(), let blit = buffer.makeBlitCommandEncoder()
        else { throw Failure.metal("read back") }
        blit.copy(from: texture, to: shared)
        blit.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()
        var bytes = Data(count: bytesPerRow * height)
        bytes.withUnsafeMutableBytes { pointer in
            guard let base = pointer.baseAddress else { return }
            shared.getBytes(base, bytesPerRow: bytesPerRow, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        // RGBA; a scene's alpha means nothing on the desktop, so it is ignored here too.
        guard let provider = CGDataProvider(data: bytes as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                                  space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw Failure.metal("image") }
        return image
    }

    /// One flat tone: an intro still on black, or a scene whose parts are missing.
    static func isBlank(_ image: CGImage) -> Bool {
        let width = 48, height = 27
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn, let low = pixels.min(), let high = pixels.max() else { return false }
        return high - low < 10
    }

    // MARK: Clip

    private static func recordClip(_ stage: inout Stage, device: MTLDevice, queue: MTLCommandQueue, to url: URL) throws {
        let source = stage.instance.outputTexture
        let aspect = Double(source.width) / Double(max(source.height, 1))
        let scale = min(1, clipMaxWidth / (clipHeight * aspect))
        let width = Int(clipHeight * aspect * scale / 2) * 2, height = Int(clipHeight * scale / 2) * 2
        guard width > 0, height > 0,
              let target = SceneLoopRecorder.makeTexture(device, width, height, usage: [.renderTarget, .shaderRead], shared: true),
              let first = SceneLoopRecorder.makeTexture(device, width, height, usage: [.renderTarget, .shaderRead], shared: false)
        else { throw Failure.metal("clip target") }
        let present = try SceneUtilityPipelines.shared(device: device).present
        let fade = try SceneLoopRecorder.fadePipeline(device: device)
        let sampler = stage.instance.textures.samplers.state(nearest: false, clamp: true)
        let writer = try LoopVideoWriter(url: url, width: width, height: height, frameRate: clipFrameRate, bitRate: clipBitRate)

        let frames = Int(clipSeconds * Double(clipFrameRate))
        let fadeStart = frames - Int(clipFadeSeconds * Double(clipFrameRate))
        var full = SIMD4<Float>(-1, -1, 2, 2)
        for frame in 0..<frames {
            // Frame 0 is the still itself, so a card turns live without a jump.
            if frame > 0 { try stage.advance(by: 1 / Double(clipFrameRate)) }
            guard let buffer = queue.makeCommandBuffer() else { throw Failure.metal("clip buffer") }
            SceneLoopRecorder.draw(source, into: target, pipeline: present, rect: &full, sampler: sampler, buffer: buffer, clear: true, alpha: 1)
            if frame == 0, let blit = buffer.makeBlitCommandEncoder() {
                blit.copy(from: target, to: first)
                blit.endEncoding()
            } else if frame >= fadeStart {
                let weight = Float(frame - fadeStart + 1) / Float(frames - fadeStart)
                SceneLoopRecorder.draw(first, into: target, pipeline: fade, rect: &full, sampler: sampler, buffer: buffer, clear: false, alpha: weight)
            }
            buffer.commit()
            buffer.waitUntilCompleted()
            try writer.append(target, at: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(clipFrameRate)))
        }
        try writer.finish()
    }
}
