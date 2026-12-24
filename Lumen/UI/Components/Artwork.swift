import AVFoundation
import SwiftUI

/// Static thumbnail for any wallpaper, filling its frame.
struct ThumbnailView: View {
    enum Resolution {
        /// 960 px: gallery cards, rows, strips.
        case card
        /// Up to 2560 px from the source: stages and other artwork shown at full width.
        case poster
    }

    enum Crop {
        /// Keeps the subject in view, whatever the frame's shape.
        case subject
        /// Placed like the desktop, with the wallpaper's own position and zoom, for surfaces that
        /// show what is on screen or sit under a live preview.
        case desktop
    }

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let wallpaper: Wallpaper
    let resolution: Resolution
    let crop: Crop
    @State private var artwork: Artwork?

    init(wallpaper: Wallpaper, resolution: Resolution = .card, crop: Crop = .subject) {
        self.wallpaper = wallpaper
        self.resolution = resolution
        self.crop = crop
        // A picture already in memory is there from the first frame, instead of fading in again on
        // every page it appears on.
        let cache = ThumbnailCache.shared
        let cached = (resolution == .poster ? cache.cachedPoster(for: wallpaper) : nil) ?? cache.cachedArtwork(for: wallpaper)
        _artwork = State(initialValue: cached)
    }

    private struct Source: Equatable {
        let key: String
        let revision: Int
    }

    var body: some View {
        Theme.Surface.mediaFill
            .overlay {
                if let artwork {
                    GeometryReader { proxy in
                        let rect = placement(of: artwork, in: proxy.size)
                        Image(nsImage: artwork.image)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: rect.width, height: rect.height)
                            .offset(x: rect.minX, y: rect.minY)
                    }
                    .transition(.opacity)
                    // A sharper copy of the same picture replaces it in place, even mid-animation; a
                    // rendered cover taking over from a project's own preview cross-fades.
                    .id(artwork.isWholeFrame)
                }
            }
            .clipped()
            .task(id: Source(key: ThumbnailCache.shared.cacheKey(for: wallpaper), revision: model.covers.revision(of: wallpaper.id))) {
                let cache = ThumbnailCache.shared
                if resolution == .poster {
                    // The card thumbnail is usually cached already: show it at once, then swap in
                    // the sharp poster without a fade so the picture doesn't blink.
                    if artwork == nil { show(await cache.artwork(for: wallpaper, library: model.library)) }
                    if let poster = await cache.poster(for: wallpaper, library: model.library), !Task.isCancelled { artwork = poster }
                } else {
                    show(await cache.artwork(for: wallpaper, library: model.library))
                }
                model.covers.request(wallpaper)
            }
    }

    private func placement(of artwork: Artwork, in size: CGSize) -> CGRect {
        guard crop == .desktop, artwork.isWholeFrame, wallpaper.kind != .shader else {
            return ArtworkPlacement.fill(artwork.image.size, in: size, focus: artwork.focus)
        }
        return wallpaper.resolvedFraming.flippedRect(
            for: artwork.image.size, in: CGRect(origin: .zero, size: size), scaling: model.settings.videoScaling
        )
    }

    private func show(_ loaded: Artwork?) {
        guard !Task.isCancelled, loaded !== artwork else { return }
        if reduceMotion {
            artwork = loaded
        } else {
            withAnimation(Theme.Motion.smooth) { artwork = loaded }
        }
    }
}

/// A picture that isn't a library wallpaper (a Workshop preview), filling its frame around its subject.
struct FocusedPicture: View {
    let artwork: Artwork

    var body: some View {
        GeometryReader { proxy in
            let rect = ArtworkPlacement.fill(artwork.image.size, in: proxy.size, focus: artwork.focus)
            Image(nsImage: artwork.image)
                .resizable()
                .interpolation(.high)
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
        }
    }
}

/// Pre-blurred version of a wallpaper used as soft light behind hero artwork.
struct AmbientGlow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let wallpaper: Wallpaper
    @State private var image: NSImage?

    var body: some View {
        Color.clear
            .overlay {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                        .transition(.opacity)
                }
            }
            .task(id: ThumbnailCache.shared.cacheKey(for: wallpaper)) {
                let loaded = await ThumbnailCache.shared.backdrop(for: wallpaper, library: model.library)
                guard !Task.isCancelled else { return }
                if reduceMotion {
                    image = loaded
                } else {
                    withAnimation(Theme.Motion.backdrop) { image = loaded }
                }
            }
    }
}

/// Live, looping preview of any wallpaper (video decode or shader render).
struct LiveWallpaperPreview: View {
    @Environment(AppModel.self) private var model
    let wallpaper: Wallpaper
    var shaderSettings: ShaderRenderSettings = .preview
    /// Web and scene wallpapers show their animated preview unless asked to run for real.
    var rendersLive = false
    /// More than the default for previews larger than the window.
    var scenePixelBudget: Double?

    /// The still underneath is cropped around this; a preview cropped otherwise would jump.
    private var artwork: Artwork? { ThumbnailCache.shared.cachedArtwork(for: wallpaper) }
    private var focus: CGPoint { artwork?.focus ?? ArtworkFocus.fallback }

    var body: some View {
        switch wallpaper.kind {
        case .video:
            if let url = model.library.playbackURL(for: wallpaper) {
                VideoPreview(
                    url: url,
                    contentSize: wallpaper.video.map { CGSize(width: $0.width, height: $0.height) } ?? .zero,
                    placement: rendersLive ? .desktop(wallpaper.resolvedFraming, model.settings.videoScaling) : .focus(focus),
                    start: ThumbnailCache.videoFrameFraction
                )
            }
        case .shader:
            if let config = wallpaper.shader {
                ShaderPreview(config: config, settings: shaderSettings)
            }
        case .web, .scene, .native:
            if rendersLive {
                PackagePreview(wallpaper: wallpaper, pixelBudget: scenePixelBudget)
            } else if let clip = model.library.coverClipURL(for: wallpaper) {
                VideoPreview(url: clip, contentSize: artwork?.image.size ?? .zero, placement: .focus(focus))
            } else if let url = model.library.previewURL(for: wallpaper) {
                AnimatedImagePreview(url: url, focus: focus)
            }
        }
    }
}

/// Plays a project's preview GIF (or shows its still) without decoding anything heavier.
/// Fills its frame like the thumbnail underneath, so square Workshop GIFs don't letterbox inside 16:9 cards.
struct AnimatedImagePreview: NSViewRepresentable {
    let url: URL
    var focus = CGPoint(x: 0.5, y: 0.5)

    func makeNSView(context: Context) -> AspectFillImageView {
        AspectFillImageView(image: NSImage(contentsOf: url), focus: focus)
    }

    func updateNSView(_ view: AspectFillImageView, context: Context) {}
}

/// Plays a remote (Workshop) preview, animated GIFs included, filling its frame. Loads off the main thread.
struct RemoteAnimatedImage: NSViewRepresentable {
    @Environment(\.isPageCovered) private var isPageCovered
    let url: URL
    /// Fill (crop) by default; `false` fits the whole image inside the frame.
    var fills = true
    var focus = CGPoint(x: 0.5, y: 0.5)

    func makeNSView(context: Context) -> AspectFillImageView {
        let view = AspectFillImageView(image: nil, fills: fills, focus: focus)
        load(into: view)
        return view
    }

    func updateNSView(_ view: AspectFillImageView, context: Context) {
        view.isAnimating = !isPageCovered
    }

    private func load(into view: AspectFillImageView) {
        Task { @MainActor [weak view] in
            guard let data = await WorkshopPreviews.data(for: url) else { return }
            view?.setImage(NSImage(data: data))
        }
    }
}

final class AspectFillImageView: NSView {
    private let imageView = NSImageView()
    private let fills: Bool
    private let focus: CGPoint

    init(image: NSImage?, fills: Bool = true, focus: CGPoint = CGPoint(x: 0.5, y: 0.5)) {
        self.fills = fills
        self.focus = focus
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        imageView.image = image
        imageView.animates = true
        imageView.imageScaling = .scaleAxesIndependently
        addSubview(imageView)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// GIFs keep decoding frames even while their page is invisible, so it has to say so.
    var isAnimating: Bool {
        get { imageView.animates }
        set { if imageView.animates != newValue { imageView.animates = newValue } }
    }

    func setImage(_ image: NSImage?) {
        imageView.image = image
        needsLayout = true
    }

    /// Same top-left origin as the SwiftUI views the placement is shared with.
    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        guard let size = imageView.image?.size, size.width > 0, size.height > 0 else {
            imageView.frame = bounds
            return
        }
        if fills {
            imageView.frame = ArtworkPlacement.fill(size, in: bounds.size, focus: focus)
            return
        }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        imageView.frame = CGRect(
            x: (bounds.width - fitted.width) / 2,
            y: (bounds.height - fitted.height) / 2,
            width: fitted.width,
            height: fitted.height
        )
    }
}

extension NSView {
    /// Live previews start transparent over the wallpaper's still and fade in with their first
    /// frame. Shown any earlier they are a black box: a scene takes up to a second to load.
    func fadeInPreview() {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.35
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
        }
    }
}

/// A live web or scene renderer in a view, for the details page. Transparent until it has drawn,
/// so put a `ThumbnailView` behind it.
struct PackagePreview: NSViewRepresentable {
    @Environment(AppModel.self) private var model
    let wallpaper: Wallpaper
    var pixelBudget: Double?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        container.alphaValue = 0
        context.coordinator.build(wallpaper, pixelBudget: pixelBudget, model: model, in: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        context.coordinator.update(wallpaper, model: model)
    }

    static func dismantleNSView(_ container: NSView, coordinator: Coordinator) {
        coordinator.renderer?.tearDown()
        coordinator.renderer = nil
    }

    @MainActor
    final class Coordinator {
        var renderer: WallpaperRenderer?
        private var values: [String: PropertyValue] = [:]

        func build(_ wallpaper: Wallpaper, pixelBudget: Double?, model: AppModel, in container: NSView) {
            guard let renderer = model.engine.makePreviewRenderer(for: wallpaper, pixelBudget: pixelBudget) else { return }
            renderer.view.frame = container.bounds
            renderer.view.autoresizingMask = [.width, .height]
            container.addSubview(renderer.view)
            renderer.whenReady { [weak container] in container?.fadeInPreview() }
            renderer.setActive(true)
            values = wallpaper.package?.resolvedValues ?? [:]
            self.renderer = renderer
        }

        func update(_ wallpaper: Wallpaper, model: AppModel) {
            let newValues = wallpaper.package?.resolvedValues ?? [:]
            guard newValues != values else { return }
            values = newValues
            (renderer as? PropertyAwareRenderer)?.update(values: newValues)
        }
    }
}

/// A looping, silent video. Transparent until its first frame, so put a `ThumbnailView` behind it.
struct VideoPreview: NSViewRepresentable {
    enum Placement: Equatable {
        /// Cropped like the still of a card.
        case focus(CGPoint)
        /// Placed like the desktop.
        case desktop(WallpaperFraming, VideoScaling)
    }

    let url: URL
    let contentSize: CGSize
    let placement: Placement
    /// Where in the video to begin (0…1): the still it fades in over is that frame, so the picture
    /// starts moving instead of jumping to the opening titles.
    var start = 0.0

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PlayerLayerView {
        let layer = AVPlayerLayer()
        layer.videoGravity = .resizeAspectFill
        let view = PlayerLayerView(playerLayer: layer)
        view.alphaValue = 0
        place(view)
        context.coordinator.load(url, start: start, into: view)
        return view
    }

    func updateNSView(_ view: PlayerLayerView, context: Context) {
        place(view)
        if context.coordinator.url != url {
            context.coordinator.load(url, start: start, into: view)
        }
    }

    private func place(_ view: PlayerLayerView) {
        view.contentSize = contentSize
        switch placement {
        case .focus(let point):
            view.focus = point
        case .desktop(let framing, let scaling):
            view.focus = nil
            view.framing = framing
            view.scaling = scaling
        }
    }

    static func dismantleNSView(_ view: PlayerLayerView, coordinator: Coordinator) {
        coordinator.stop()
        view.playerLayer.player = nil
    }

    @MainActor
    final class Coordinator {
        private(set) var url: URL?
        private var player: AVQueuePlayer?
        private var looper: AVPlayerLooper?
        private var readyObservation: NSKeyValueObservation?

        func load(_ url: URL, start: Double, into view: PlayerLayerView) {
            stop()
            self.url = url
            let player = AVQueuePlayer()
            player.isMuted = true
            player.preventsDisplaySleepDuringVideoPlayback = false
            player.automaticallyWaitsToMinimizeStalling = false
            looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
            view.playerLayer.player = player
            self.player = player
            Task { [weak self, weak view] in
                if start > 0 { await Self.seek(player, to: start) }
                guard let self, let view, self.player === player else { return }
                self.readyObservation = view.playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak view] layer, _ in
                    guard layer.isReadyForDisplay else { return }
                    Task { @MainActor in view?.fadeInPreview() }
                }
                player.play()
            }
        }

        private static func seek(_ player: AVQueuePlayer, to fraction: Double) async {
            // The looper fills the queue a moment after it is made.
            for _ in 0..<50 where player.currentItem?.status != .readyToPlay {
                try? await Task.sleep(for: .milliseconds(20))
            }
            guard let item = player.currentItem, item.status == .readyToPlay,
                  let duration = try? await item.asset.load(.duration), duration.seconds.isFinite
            else { return }
            // Loose, like the still's own frame grab: both land on the same nearby key frame.
            await player.seek(to: CMTime(seconds: duration.seconds * fraction, preferredTimescale: 600))
        }

        func stop() {
            readyObservation = nil
            player?.pause()
            looper?.disableLooping()
            looper = nil
            player = nil
        }
    }
}

struct ShaderPreview: NSViewRepresentable {
    let config: ShaderConfig
    var settings: ShaderRenderSettings = .preview
    var isActive = true
    var framing: WallpaperFraming = .centered

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.cgColor
        context.coordinator.build(config, settings: settings, framing: framing, in: container)
        context.coordinator.renderer?.setActive(isActive)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        let coordinator = context.coordinator
        if coordinator.renderer == nil {
            coordinator.build(config, settings: settings, framing: framing, in: container)
        } else if coordinator.config != config {
            try? coordinator.renderer?.update(config: config)
            coordinator.config = config
        }
        coordinator.renderer?.update(settings: settings)
        coordinator.renderer?.setFraming(framing)
        coordinator.renderer?.setActive(isActive)
    }

    static func dismantleNSView(_ container: NSView, coordinator: Coordinator) {
        coordinator.renderer?.tearDown()
        coordinator.renderer = nil
    }

    @MainActor
    final class Coordinator {
        var renderer: ShaderRenderer?
        var config: ShaderConfig?

        func build(_ config: ShaderConfig, settings: ShaderRenderSettings, framing: WallpaperFraming, in container: NSView) {
            guard let renderer = try? ShaderRenderer(config: config, settings: settings, framing: framing) else { return }
            renderer.view.frame = container.bounds
            renderer.view.autoresizingMask = [.width, .height]
            container.addSubview(renderer.view)
            self.renderer = renderer
            self.config = config
        }
    }
}
