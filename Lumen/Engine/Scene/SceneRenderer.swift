import AppKit
import MetalKit
import simd

struct SceneRenderSettings: Equatable {
    var frameRate: Int
    /// Upper bound on pixels the scene is rendered at; the result is scaled to the display.
    var pixelBudget: Double
    var scaling: VideoScaling
    var muted = true
    var volume: Double = 1
    /// Follow the music the Mac is playing (needs the System Audio Recording permission).
    var audioReactive = false

    var showsNoticeInView = false

    static let preview = SceneRenderSettings(frameRate: 30, pixelBudget: 1_600_000, scaling: .fill, showsNoticeInView: true)
}

/// Draws a Wallpaper Engine scene with Metal.
@MainActor
final class SceneRenderer: NSObject, WallpaperRenderer, PointerAwareRenderer, PropertyAwareRenderer, FrameCapturingRenderer, MTKViewDelegate {
    struct Source {
        let id: UUID
        let folder: URL
        let entry: String
        let assets: URL?
        let preview: URL?
    }

    enum State: Equatable {
        case loading
        case ready
        case failed(String)
    }

    enum Notice: Equatable {
        case gpuLoad
        case memoryPressure
        case allocation
        case preview(String)
        case unavailable(String)

        var message: String {
            switch self {
            case .gpuLoad: String(localized: "Scene resolution reduced to keep playback smooth.")
            case .memoryPressure: String(localized: "Scene resolution reduced due to memory pressure.")
            case .allocation: String(localized: "Scene resolution reduced after a render target could not be allocated.")
            case .preview(let reason): String(localized: "Showing the preview image. \(reason)")
            case .unavailable(let reason): reason
            }
        }
    }

    var view: NSView { container }
    private(set) var state: State = .loading
    private(set) var notice: Notice? {
        didSet {
            guard notice != oldValue else { return }
            if settings.showsNoticeInView { updateNoticeLabel() }
            onNoticeChange?()
        }
    }
    var onNoticeChange: (() -> Void)?
    /// Scene features Lumen skipped (particles, text…), for the details page.
    private(set) var skippedFeatures: [String] = []

    private let source: Source
    private let container = WindowTrackingView()
    private let metalView: BudgetedMetalView
    private let fallbackView = NSView()
    private var noticeLabel: NSTextField?
    private let commandQueue: MTLCommandQueue
    private let device: MTLDevice
    private var instance: SceneInstance?
    private var settings: SceneRenderSettings
    private var framing: WallpaperFraming
    private var values: [String: PropertyValue]
    private var loadTask: Task<Void, Never>?
    private var loadGeneration = 0
    private var resolution: SceneResolutionPolicy
    private var memoryPressure: DispatchSourceMemoryPressure?
    private var occlusionObserver: NSObjectProtocol?
    private var closeObserver: NSObjectProtocol?
    private var pendingPressureReload = false
    private var isCriticalMemoryPressure = false
    private var framesUntilSample = 0
    private var samplingGeneration = 0

    private var isActive = false
    private var isWindowVisible = true
    private var isEffectivelyActive: Bool { isActive && isWindowVisible && !isTornDown }
    private var isReady = false
    private var isTornDown = false
    /// The Metal layer has presented a frame. It keeps showing that frame after the scene is released.
    private var hasPresentedFrame = false
    /// Loaded and drawing, but the first frame hasn't reached the screen; `whenReady` waits for it.
    private var awaitsFirstFrame = false
    private var readyHandlers: [@MainActor () -> Void] = []
    private var clock: Double = 0
    private var ease = MotionEase()
    private var lastFrame: CFTimeInterval?
    private var pointer = SIMD2<Float>(0.5, 0.5)
    private var pointerTarget: SIMD2<Float>?
    private var cursorInput = SceneCursorInput()
    private var pointerLast = SIMD2<Float>(0.5, 0.5)
    private var parallax = SIMD2<Float>(0, 0)
    /// Smoothed `[0, 1]` Y-up pointer position for `g_ParallaxPosition` (centered at `0.5, 0.5`).
    private var parallaxPosition = SIMD2<Float>(0.5, 0.5)
    private var presentRect = SIMD4<Float>(-1, -1, 2, 2)

    var needsPointer: Bool { instance?.usesPointer == true }
    var onPointerNeedChange: (() -> Void)?

    init(source: Source, values: [String: PropertyValue], settings: SceneRenderSettings, framing: WallpaperFraming) throws {
        guard let device = MetalContext.shared.device, let queue = MetalContext.shared.commandQueue else { throw ShaderError.noDevice }
        self.source = source
        self.values = values
        self.settings = settings
        resolution = SceneResolutionPolicy(ceiling: settings.pixelBudget)
        self.framing = framing
        self.device = device
        commandQueue = queue
        metalView = BudgetedMetalView(frame: .zero, device: device)
        super.init()

        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.cgColor
        fallbackView.wantsLayer = true
        fallbackView.layer?.masksToBounds = true
        fallbackView.autoresizingMask = [.width, .height]
        fallbackView.isHidden = true
        updateFallbackScaling()
        container.addSubview(fallbackView)

        metalView.colorPixelFormat = .bgra8Unorm
        metalView.framebufferOnly = true
        metalView.autoResizeDrawable = false
        metalView.enableSetNeedsDisplay = false
        metalView.isPaused = true
        metalView.preferredFramesPerSecond = settings.frameRate
        metalView.pixelBudget = settings.pixelBudget * 1.5
        metalView.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        metalView.autoresizingMask = [.width, .height]
        if let layer = metalView.layer as? CAMetalLayer {
            layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            layer.maximumDrawableCount = 2
            layer.magnificationFilter = .linear
            layer.isOpaque = true
        }
        metalView.delegate = self
        metalView.isHidden = true
        container.addSubview(metalView)
        container.onWindowChange = { [weak self] window in
            self?.attachWindowObservers(to: window)
        }
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        pressure.setEventHandler { [weak self, weak pressure] in
            guard let pressure else { return }
            let event = pressure.data
            MainActor.assumeIsolated { self?.handleMemoryPressureEvent(event) }
        }
        memoryPressure = pressure
        pressure.activate()
        load()
    }

    private func attachWindowObservers(to window: NSWindow?) {
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        occlusionObserver = nil
        closeObserver = nil
        guard let window, !isTornDown else {
            setWindowVisible(false)
            return
        }
        setWindowVisible(window.isVisible && window.occlusionState.contains(.visible))
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                guard let self, let window else { return }
                self.setWindowVisible(window.isVisible && window.occlusionState.contains(.visible))
            }
        }
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.setWindowVisible(false) }
        }
    }

    private func setWindowVisible(_ visible: Bool) {
        guard visible != isWindowVisible else { return }
        isWindowVisible = visible
        resetSampling()
        if visible, isActive, pendingPressureReload, !isCriticalMemoryPressure {
            pendingPressureReload = false
            load()
        }
        applyPlaybackState()
    }

    private func applyPlaybackState() {
        // Drawing on for a moment after a pause, while motion glides to a stop.
        let playing = isEffectivelyActive || isCoasting
        if !playing {
            lastFrame = nil
            cursorInput = SceneCursorInput(reset: true)
        }
        metalView.isPaused = !playing || instance == nil
        instance?.setPlaying(playing)
        updateAudioCapture()
    }

    private var isCoasting: Bool { ease.isCoasting && isWindowVisible && !isTornDown && instance != nil }

    // MARK: Loading

    private func load() {
        loadGeneration += 1
        resetSampling()
        let generation = loadGeneration
        let display = NSScreen.screens.map(\.pixelSize).max { $0.width * $0.height < $1.width * $1.height } ?? CGSize(width: 3840, height: 2160)
        let request = SceneLoader.Request(
            folder: source.folder, entry: source.entry, assets: source.assets, values: values,
            displaySize: SIMD2(Float(display.width), Float(display.height)),
            pixelBudget: resolution.budget, device: device, queue: commandQueue
        )
        let previous = loadTask
        previous?.cancel()
        loadTask = Task { [weak self] in
            // The detached loader uses Metal and decoders synchronously. Wait for its allocations
            // to settle before starting any superseding request.
            await previous?.value
            guard !Task.isCancelled else { return }
            let result: Result<SceneInstance, Error> = await Task.detached(priority: .userInitiated) {
                Result { try SceneLoader.load(request) }
            }.value
            guard let self, !self.isTornDown, generation == self.loadGeneration else { return }
            self.loadTask = nil
            switch result {
            case .success(let instance):
                self.instance?.setPlaying(false)
                self.instance = instance
                self.lastFrame = nil
                self.cursorInput = SceneCursorInput(reset: true)
                self.skippedFeatures = instance.unsupported
                self.state = .ready
                self.fallbackView.isHidden = true
                self.fallbackView.layer?.contents = nil
                if case .preview = self.notice { self.notice = nil }
                if case .unavailable = self.notice { self.notice = nil }
                self.metalView.isHidden = false
                self.metalView.pixelBudget = self.resolution.budget * 1.5
                self.layoutScene()
                instance.sounds?.configure(muted: self.settings.muted, volume: Float(self.settings.volume))
                self.applyPlaybackState()
                self.onPointerNeedChange?()
                let waits = !self.isReady && self.isWindowVisible
                if waits { self.awaitFirstFrame() }
                if !self.isEffectivelyActive, !self.isReady || self.isWindowVisible { self.metalView.draw() }
                if waits { return }
            case .failure(let error):
                Log.engine.error("Scene failed to load: \(error.localizedDescription, privacy: .public)")
                if (error as? SceneLoadError)?.canRetryAtLowerResolution == true,
                   self.resolution.reduce() {
                    self.releaseScene(keepingLastFrame: true)
                    self.notice = .allocation
                    self.load()
                    return
                }
                self.useFallback(reason: error.localizedDescription)
            }
            self.markReady()
        }
    }

    /// `keepingLastFrame` is for freeing memory while the scene stays on screen (paused,
    /// or reloading smaller): a paused Metal layer keeps its last frame, which is exactly what
    /// the user was looking at. The project's preview image is smaller and framed differently,
    /// so it only stands in for scenes that never drew or failed to load.
    private func releaseScene(keepingLastFrame: Bool = false) {
        let neededPointer = needsPointer
        let keepsFrame = keepingLastFrame && hasPresentedFrame && !metalView.isHidden
        instance?.setPlaying(false)
        instance = nil
        lastFrame = nil
        metalView.isPaused = true
        if keepsFrame {
            fallbackView.isHidden = true
        } else {
            metalView.isHidden = true
            if fallbackView.layer?.contents == nil, let preview = source.preview,
               let cgImage = NSImage(contentsOf: preview)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                fallbackView.layer?.contents = cgImage
            }
            updateFallbackScaling()
            fallbackView.frame = container.bounds
            fallbackView.isHidden = fallbackView.layer?.contents == nil
        }
        updateAudioCapture()
        if neededPointer { onPointerNeedChange?() }
    }

    private func updateFallbackScaling() {
        switch settings.scaling {
        case .fill: fallbackView.layer?.contentsGravity = .resizeAspectFill
        case .fit: fallbackView.layer?.contentsGravity = .resizeAspect
        case .stretch: fallbackView.layer?.contentsGravity = .resize
        }
    }

    private func useFallback(reason: String) {
        state = .failed(reason)
        releaseScene()
        skippedFeatures = []
        notice = fallbackView.isHidden ? .unavailable(reason) : .preview(reason)
        markReady()
    }

    private func handleMemoryPressureEvent(_ event: DispatchSource.MemoryPressureEvent) {
        guard !isTornDown else { return }
        if event.contains(.normal) {
            isCriticalMemoryPressure = false
            if pendingPressureReload, isEffectivelyActive {
                pendingPressureReload = false
                if notice == .memoryPressure, resolution.canReduce { notice = nil }
                load()
            }
            return
        }
        let isCritical = event.contains(.critical)
        isCriticalMemoryPressure = isCritical
        if !isCritical, pendingPressureReload, isEffectivelyActive {
            pendingPressureReload = false
            load()
            return
        }
        guard state == .ready || state == .loading else { return }
        let pixels = instance.map { Double($0.renderSize.x * $0.renderSize.y) }
        let action = resolution.handleMemoryPressure(
            isCritical: isCritical,
            isActive: isEffectivelyActive,
            hasLoadedScene: instance != nil || loadTask != nil,
            renderedPixels: pixels,
            now: CACurrentMediaTime()
        )
        switch action {
        case .ignore:
            break
        case .releaseUntilActive:
            Log.engine.info("Released a paused scene under memory pressure; it reloads when playback resumes")
            state = .loading
            releaseScene(keepingLastFrame: true)
            pendingPressureReload = true
            invalidateLoad()
            markReady()
        case .reloadReduced:
            state = .loading
            notice = .memoryPressure
            releaseScene(keepingLastFrame: true)
            load()
        case .releaseUntilNormal:
            state = .loading
            notice = .memoryPressure
            releaseScene(keepingLastFrame: true)
            pendingPressureReload = true
            invalidateLoad()
            markReady()
        }
    }

    private func invalidateLoad() {
        loadGeneration += 1
        loadTask?.cancel()
        resetSampling()
    }

    private func updateNoticeLabel() {
        noticeLabel?.removeFromSuperview()
        noticeLabel = nil
        guard let notice else { return }
        let label = NSTextField(wrappingLabelWithString: notice.message)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .white
        label.backgroundColor = .black.withAlphaComponent(0.75)
        label.drawsBackground = true
        label.maximumNumberOfLines = 3
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        noticeLabel = label
    }

    /// A heavy scene's first frame can take a few hundred milliseconds. Reporting ready before it
    /// showed the black Metal layer in the middle of a cross-fade.
    private func awaitFirstFrame() {
        awaitsFirstFrame = true
        // No drawable, or a window hidden meanwhile: never leave a display waiting.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            self?.markReady()
        }
    }

    private func markReady() {
        guard !isReady, !isTornDown else { return }
        isReady = true
        let handlers = readyHandlers
        readyHandlers.removeAll()
        handlers.forEach { $0() }
    }

    // MARK: WallpaperRenderer

    func setActive(_ active: Bool) { setActive(active, eased: false) }

    func setActive(_ active: Bool, eased: Bool) {
        guard !isTornDown, active != isActive else { return }
        isActive = active
        ease.set(running: active, eased: eased && instance != nil)
        resetSampling()
        if active, isWindowVisible, pendingPressureReload, !isCriticalMemoryPressure {
            pendingPressureReload = false
            load()
        }
        cursorInput = SceneCursorInput(reset: true)
        if metalView.isPaused { lastFrame = nil }
        applyPlaybackState()
    }

    func whenReady(_ handler: @escaping @MainActor () -> Void) {
        if isReady { handler() } else { readyHandlers.append(handler) }
    }

    func setFraming(_ framing: WallpaperFraming) {
        self.framing = framing
        layoutScene()
        if !isEffectivelyActive, isWindowVisible, instance != nil { metalView.draw() }
    }

    func tearDown() {
        guard !isTornDown else { return }
        isTornDown = true
        invalidateLoad()
        container.onWindowChange = nil
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        occlusionObserver = nil
        closeObserver = nil
        memoryPressure?.cancel()
        memoryPressure = nil
        metalView.isPaused = true
        metalView.delegate = nil
        readyHandlers.removeAll()
        onPointerNeedChange = nil
        onNoticeChange = nil
        instance?.setPlaying(false)
        instance = nil
        updateAudioCapture()
        container.removeFromSuperview()
    }

    func update(settings newSettings: SceneRenderSettings) {
        guard newSettings != settings else { return }
        let needsReload = newSettings.pixelBudget != settings.pixelBudget
        settings = newSettings
        instance?.sounds?.configure(muted: newSettings.muted, volume: Float(newSettings.volume))
        updateAudioCapture()
        metalView.preferredFramesPerSecond = newSettings.frameRate
        resetSampling()
        layoutScene()
        updateFallbackScaling()
        if needsReload {
            resolution = SceneResolutionPolicy(ceiling: newSettings.pixelBudget)
            notice = nil
            reloadAfterChange()
        }
    }

    /// Property changes can switch layers, effects and combos, so the scene is rebuilt; the
    /// old one keeps playing until the new one is ready, and textures load from cache quickly.
    func update(values newValues: [String: PropertyValue]) {
        guard newValues != values else { return }
        values = newValues
        reloadAfterChange()
    }

    private func reloadAfterChange() {
        state = .loading
        if pendingPressureReload, !isActive { return }
        load()
    }

    private func resetSampling() {
        framesUntilSample = 0
        samplingGeneration += 1
        resolution.resetSamples()
    }

    private func sampleGPU(_ buffer: MTLCommandBuffer) {
        guard isEffectivelyActive, loadTask == nil, resolution.canReduce else { return }
        guard framesUntilSample == 0 else { framesUntilSample -= 1; return }
        framesUntilSample = max(0, settings.frameRate / 4 - 1)
        let generation = samplingGeneration
        buffer.addCompletedHandler { [weak self] command in
            let time = command.gpuEndTime - command.gpuStartTime
            guard command.status == .completed else { return }
            Task { @MainActor [weak self] in
                guard let self, generation == self.samplingGeneration, let instance = self.instance,
                      self.resolution.isSustainedLoad(gpuTime: time, frameRate: self.settings.frameRate)
                else { return }
                let size = instance.renderSize
                if self.resolution.reduce(renderedPixels: Double(size.x * size.y)) {
                    self.notice = .gpuLoad
                    self.load()
                }
            }
        }
    }

    // MARK: Audio

    private var capturesAudio: Bool {
        isEffectivelyActive && settings.audioReactive && instance?.usesAudio == true
    }

    /// Holds system audio capture only while this scene is playing and listens to it.
    private func updateAudioCapture() {
        if capturesAudio {
            AudioSpectrumService.shared.retain(self)
        } else {
            AudioSpectrumService.shared.release(self)
        }
    }

    // MARK: Pointer

    func pointerMoved(to point: CGPoint?) {
        trackPointer(point, phase: point == nil ? .leave : .move)
    }

    func pointerPressed(_ isDown: Bool, at point: CGPoint) {
        trackPointer(point, phase: isDown ? .down : .up)
    }

    private func trackPointer(_ point: CGPoint?, phase: SceneCursorInput.Sample.Phase) {
        let bounds = container.bounds
        let position: SIMD2<Float>? = point.flatMap {
            guard bounds.width > 0, bounds.height > 0, presentRect.z > 0, presentRect.w > 0 else { return nil }
            let u = (Float($0.x / bounds.width) * 2 - 1 - presentRect.x) / presentRect.z
            let v = ((1 - Float($0.y / bounds.height)) * 2 - 1 - presentRect.y) / presentRect.w
            return SIMD2(u, v)
        }
        // Parallax still follows the nearest edge in the letterbox. Cursor events need a real hit.
        pointerTarget = position.map { SIMD2(min(max($0.x, 0), 1), min(max(1 - $0.y, 0), 1)) }

        guard isEffectivelyActive, let instance, let scripts = instance.scripts else { return }
        let scale = Float(container.window?.backingScaleFactor ?? 1)
        cursorInput.screen = point.map { SIMD2(Float($0.x), Float($0.y)) * scale }
        switch phase {
        case .down: cursorInput.isDown = true
        case .up, .leave: cursorInput.isDown = false
        case .move: break
        }
        guard !scripts.cursorLayerIDs.isEmpty else { return }

        let world = position.flatMap { position -> SIMD2<Float>? in
            guard (0...1).contains(position.x), (0...1).contains(position.y) else { return nil }
            return position * instance.canvas
        }
        if cursorInput.samples.count == 64 {
            // If drawable delivery stalls, discard the backlog and cancel any partial click.
            cursorInput.samples.removeAll(keepingCapacity: true)
            cursorInput.reset = true
        }
        cursorInput.samples.append(.init(phase: phase, world: world, screen: cursorInput.screen, isDown: cursorInput.isDown))
    }

    // MARK: Drawing

    private func layoutScene() {
        guard let instance else { return }
        let bounds = CGRect(x: 0, y: 0, width: max(metalView.drawableSize.width, 1), height: max(metalView.drawableSize.height, 1))
        let content = CGSize(width: CGFloat(instance.canvas.x), height: CGFloat(instance.canvas.y))
        let rect = framing.rect(for: content, in: bounds, scaling: settings.scaling)
        presentRect = SIMD4(
            Float(rect.minX / bounds.width * 2 - 1), Float(rect.minY / bounds.height * 2 - 1),
            Float(rect.width / bounds.width * 2), Float(rect.height / bounds.height * 2)
        )
    }

    nonisolated func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        MainActor.assumeIsolated { layoutScene() }
    }

    nonisolated func draw(in view: MTKView) {
        MainActor.assumeIsolated { render(in: view) }
    }

    private func render(in view: MTKView) {
        guard let instance, !isTornDown else { return }
        // A hidden window gets no drawables; asking would stall the main thread for a second.
        if let window = view.window, !window.occlusionState.contains(.visible), isReady { return }
        let now = CACurrentMediaTime()
        let elapsed = lastFrame.map { min(now - $0, 0.1) } ?? 0
        let isMoving = isEffectivelyActive || isCoasting
        let delta = isMoving ? ease.advance(by: elapsed) : 0
        clock += delta
        lastFrame = now
        // The last coasting frame: from here on it really is paused.
        if isMoving, !isEffectivelyActive, !isCoasting { applyPlaybackState() }
        advancePointer(delta: Float(delta), document: instance.document)

        guard let drawable = view.currentDrawable,
              let buffer = commandQueue.makeCommandBuffer()
        else { return }

        let calendar = Calendar.current
        let components = calendar.dateComponents([.hour, .minute, .second], from: Date())
        let daytime = Float((components.hour ?? 0) * 3600 + (components.minute ?? 0) * 60 + (components.second ?? 0)) / 86400
        let pointerCanvas: SIMD2<Float>? = pointerTarget.map { SIMD2($0.x * instance.canvas.x, (1 - $0.y) * instance.canvas.y) }
        var frame = SceneInstance.Frame(
            time: Float(clock),
            delta: Float(delta),
            pointerCanvas: pointerCanvas,
            daytime: daytime,
            pointer: pointer,
            pointerLast: pointerLast,
            cameraOffset: parallax,
            parallax: parallaxPosition,
            audio: capturesAudio ? AudioSpectrumService.shared.bands : .silent
        )
        frame.cursorInput = cursorInput
        cursorInput.samples.removeAll(keepingCapacity: true)
        cursorInput.reset = false
        instance.encode(into: buffer, frame: frame)

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        if let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) {
            let utility = instanceUtility(instance)
            encoder.setRenderPipelineState(isUpscaling(instance.outputTexture, drawableSize: view.drawableSize) ? utility.presentSharp : utility.present)
            var rect = presentRect
            encoder.setVertexBytes(&rect, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
            encoder.setFragmentTexture(instance.outputTexture, index: 0)
            encoder.setFragmentSamplerState(instance.textures.samplers.state(nearest: false, clamp: true), index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            encoder.endEncoding()
        }
        if awaitsFirstFrame {
            awaitsFirstFrame = false
            drawable.addPresentedHandler { [weak self] _ in
                Task { @MainActor in self?.markReady() }
            }
        }
        buffer.present(drawable)
        hasPresentedFrame = true
        sampleGPU(buffer)
        buffer.commit()
    }

    // MARK: Frame capture

    /// The last rendered frame, placed as on screen, for the system desktop picture. Presents the
    /// scene's output texture again into an offscreen target; the scene itself doesn't advance.
    func captureFrame(pixelSize: CGSize) async -> CGImage? {
        guard let instance, hasPresentedFrame, !isTornDown else { return nil }
        let scale = min(1, 3840 / max(pixelSize.width, 1))
        let width = max(1, Int((pixelSize.width * scale).rounded())), height = max(1, Int((pixelSize.height * scale).rounded()))
        let bytesPerRow = (width * 4 + 255) / 256 * 256
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = .renderTarget
        descriptor.storageMode = .private
        guard let target = device.makeTexture(descriptor: descriptor),
              let readback = device.makeBuffer(length: bytesPerRow * height, options: .storageModeShared),
              let buffer = commandQueue.makeCommandBuffer()
        else { return nil }

        let size = CGSize(width: width, height: height)
        let content = CGSize(width: CGFloat(instance.canvas.x), height: CGFloat(instance.canvas.y))
        let placed = framing.rect(for: content, in: CGRect(origin: .zero, size: size), scaling: settings.scaling)
        var rect = SIMD4<Float>(
            Float(placed.minX / size.width * 2 - 1), Float(placed.minY / size.height * 2 - 1),
            Float(placed.width / size.width * 2), Float(placed.height / size.height * 2)
        )
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        let utility = instanceUtility(instance)
        let shownWidth = rect.z / 2 * Float(width), shownHeight = rect.w / 2 * Float(height)
        let upscaling = shownWidth > Float(instance.outputTexture.width) * 1.04 || shownHeight > Float(instance.outputTexture.height) * 1.04
        encoder.setRenderPipelineState(upscaling ? utility.presentSharp : utility.present)
        encoder.setVertexBytes(&rect, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
        encoder.setFragmentTexture(instance.outputTexture, index: 0)
        encoder.setFragmentSamplerState(instance.textures.samplers.state(nearest: false, clamp: true), index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        guard let blit = buffer.makeBlitCommandEncoder() else { return nil }
        blit.copy(from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: width, height: height, depth: 1),
                  to: readback, destinationOffset: 0, destinationBytesPerRow: bytesPerRow, destinationBytesPerImage: bytesPerRow * height)
        blit.endEncoding()
        // Queued behind the frames already in flight, so the output texture holds a finished frame.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            buffer.addCompletedHandler { _ in continuation.resume() }
            buffer.commit()
        }
        guard buffer.status == .completed,
              let provider = CGDataProvider(data: Data(bytes: readback.contents(), count: bytesPerRow * height) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB)
        else { return nil }
        // The drawable is BGRA in sRGB; alpha is ignored there too.
        let info = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue)
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                       space: space, bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Whether the scene is shown noticeably larger than it was rendered (Efficient quality,
    /// or a screen bigger than the scene's canvas); then the sharper bicubic filter pays off.
    private func isUpscaling(_ texture: MTLTexture, drawableSize: CGSize) -> Bool {
        let shownWidth = presentRect.z / 2 * Float(drawableSize.width)
        let shownHeight = presentRect.w / 2 * Float(drawableSize.height)
        return shownWidth > Float(texture.width) * 1.04 || shownHeight > Float(texture.height) * 1.04
    }

    private func instanceUtility(_ instance: SceneInstance) -> SceneUtilityPipelines {
        // Built on first load; never fails after a scene has loaded.
        try! SceneUtilityPipelines.shared(device: device)
    }

    /// Eases the pointer and the parallax camera towards where the pointer is.
    private func advancePointer(delta: Float, document: SceneDocument) {
        pointerLast = pointer
        let target = pointerTarget ?? SIMD2(0.5, 0.5)
        let ease = min(1, delta * 8)
        pointer += (target - pointer) * ease
        // `g_ParallaxPosition` is normalized in [0, 1] with a bottom-left origin, centered at (0.5, 0.5).
        let follow = min(1, delta / max(document.parallaxDelay, 0.02))
        let parallaxGoal = SIMD2(pointer.x, 1 - pointer.y)
        parallaxPosition += (parallaxGoal - parallaxPosition) * follow
        guard document.parallaxEnabled else {
            parallax = .zero
            return
        }
        let centred = SIMD2(pointer.x - 0.5, 0.5 - pointer.y) * 2
        let reach = document.canvas.x * 0.025 * document.parallaxAmount * max(document.parallaxMouseInfluence, 0.2) * 2
        let goal = -centred * reach
        parallax += (goal - parallax) * follow
    }
}

/// Reports window attach/detach so occluded or closed preview windows pause decoding and rendering.
private final class WindowTrackingView: NSView {
    var onWindowChange: ((NSWindow?) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange?(window)
    }
}
