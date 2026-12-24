import AVFoundation
import AppKit

/// One decoder per video file, shared by every display (and every renderer) showing it.
/// Playback runs while at least one attached renderer is active.
@MainActor
final class SharedVideoPlayer {
    let url: URL
    let player = AVQueuePlayer()
    var onUnused: (() -> Void)?

    private var looper: AVPlayerLooper?
    private var clients = Set<ObjectIdentifier>()
    private var activeClients = Set<ObjectIdentifier>()
    private var isPlaying = false
    private var ramp: Task<Void, Never>?
    private var volume: Float

    init(url: URL, rate: Float, muted: Bool, volume: Float) {
        self.url = url
        self.volume = volume
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let item = AVPlayerItem(asset: asset)
        player.isMuted = muted
        player.volume = volume
        // A wallpaper must never keep the display awake or wait to buffer a local file.
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.automaticallyWaitsToMinimizeStalling = false
        player.defaultRate = rate
        looper = AVPlayerLooper(player: player, templateItem: item)
    }

    var isHealthy: Bool {
        player.status != .failed
            && player.currentItem?.status != .failed
            && looper?.status != .failed
    }

    func configure(rate: Float, muted: Bool, volume: Float) {
        player.defaultRate = rate
        if isPlaying { player.rate = rate }
        player.isMuted = muted
        self.volume = volume
        player.volume = volume
    }

    func attach(_ client: AnyObject) {
        clients.insert(ObjectIdentifier(client))
    }

    func detach(_ client: AnyObject) {
        let id = ObjectIdentifier(client)
        clients.remove(id)
        activeClients.remove(id)
        if clients.isEmpty {
            ramp?.cancel()
            player.pause()
            looper?.disableLooping()
            looper = nil
            player.removeAllItems()
            onUnused?()
        } else {
            updatePlayback()
        }
    }

    func setActive(_ active: Bool, for client: AnyObject, eased: Bool = false) {
        let id = ObjectIdentifier(client)
        if active { activeClients.insert(id) } else { activeClients.remove(id) }
        updatePlayback(eased: eased)
    }

    private func updatePlayback(eased: Bool = false) {
        let plays = !activeClients.isEmpty
        guard plays != isPlaying else { return }
        isPlaying = plays
        ramp?.cancel()
        guard eased else {
            player.volume = volume
            if plays { player.play() } else { player.pause() }
            return
        }
        // A few steps are enough: slower frames simply stay up a little longer. Sound fades along,
        // so nobody hears it slur.
        let steps: [Float] = plays ? [0.3, 0.6, 1] : [0.6, 0.3]
        ramp = Task { @MainActor [weak self] in
            for step in steps {
                guard let self, !Task.isCancelled else { return }
                self.player.rate = self.player.defaultRate * step
                self.player.volume = self.volume * (step == 1 ? 1 : step * 0.5)
                try? await Task.sleep(for: .milliseconds(160))
            }
            guard let self, !Task.isCancelled else { return }
            if !plays { self.player.pause() }
            self.player.volume = self.volume
        }
    }
}

/// Hosts an `AVPlayerLayer` without implicit animations.
///
/// With a known `contentSize` the layer is placed by `framing` (position and zoom) and clipped;
/// otherwise it simply fills the view and relies on the layer's video gravity.
final class PlayerLayerView: NSView {
    let playerLayer: AVPlayerLayer
    var contentSize: CGSize = .zero { didSet { needsLayout = true } }
    var scaling: VideoScaling = .fill { didSet { needsLayout = true } }
    var framing: WallpaperFraming = .centered { didSet { if framing != oldValue { applyLayout() } } }
    /// Fills the view around this point instead of placing by `framing`, like the still under a preview.
    var focus: CGPoint? { didSet { if focus != oldValue { applyLayout() } } }

    init(playerLayer: AVPlayerLayer) {
        self.playerLayer = playerLayer
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.masksToBounds = true
        layer?.addSublayer(playerLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isOpaque: Bool { true }

    override func layout() {
        super.layout()
        applyLayout()
    }

    private func applyLayout() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let focus, contentSize.width > 0, contentSize.height > 0 {
            let placed = ArtworkPlacement.fill(contentSize, in: bounds.size, focus: focus)
            playerLayer.videoGravity = .resize
            // The view's origin is at the bottom left.
            playerLayer.frame = CGRect(x: placed.minX, y: bounds.height - placed.maxY, width: placed.width, height: placed.height)
        } else if contentSize.width > 0, contentSize.height > 0 {
            playerLayer.videoGravity = .resize
            playerLayer.frame = framing.rect(for: contentSize, in: bounds, scaling: scaling)
        } else {
            playerLayer.frame = bounds
        }
        CATransaction.commit()
    }
}

@MainActor
final class VideoRenderer: WallpaperRenderer {
    var view: NSView { layerView }

    private let shared: SharedVideoPlayer
    private let layerView: PlayerLayerView
    private var readyObservation: NSKeyValueObservation?
    private var readyHandlers: [@MainActor () -> Void] = []
    private var isReady = false
    private var isTornDown = false

    init(player: SharedVideoPlayer, scaling: VideoScaling, isHDR: Bool, contentSize: CGSize = .zero, framing: WallpaperFraming = .centered) {
        shared = player
        let layer = AVPlayerLayer(player: player.player)
        layer.videoGravity = scaling.gravity
        layer.backgroundColor = NSColor.black.cgColor
        if isHDR {
            // Only HDR sources opt into extended range; SDR stays in the cheaper path.
            layer.preferredDynamicRange = .high
        }
        layerView = PlayerLayerView(playerLayer: layer)
        layerView.contentSize = contentSize
        layerView.scaling = scaling
        layerView.framing = framing
        shared.attach(self)

        readyObservation = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else { return }
            Task { @MainActor in self?.markReady() }
        }
        // Never leave a display waiting if the first frame is slow to arrive.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            self?.markReady()
        }
    }

    func whenReady(_ handler: @escaping @MainActor () -> Void) {
        if isReady { handler() } else { readyHandlers.append(handler) }
    }

    func setActive(_ active: Bool) { setActive(active, eased: false) }

    func setActive(_ active: Bool, eased: Bool) {
        guard !isTornDown else { return }
        shared.setActive(active, for: self, eased: eased)
    }

    func setScaling(_ scaling: VideoScaling) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layerView.playerLayer.videoGravity = scaling.gravity
        CATransaction.commit()
        layerView.scaling = scaling
    }

    func setFraming(_ framing: WallpaperFraming) {
        layerView.framing = framing
    }

    func tearDown() {
        guard !isTornDown else { return }
        isTornDown = true
        readyObservation = nil
        readyHandlers.removeAll()
        shared.detach(self)
        layerView.playerLayer.player = nil
        layerView.removeFromSuperview()
    }

    private func markReady() {
        guard !isReady, !isTornDown else { return }
        isReady = true
        readyObservation = nil
        let handlers = readyHandlers
        readyHandlers.removeAll()
        handlers.forEach { $0() }
    }
}

extension VideoScaling {
    var gravity: AVLayerVideoGravity {
        switch self {
        case .fill: .resizeAspectFill
        case .fit: .resizeAspect
        case .stretch: .resize
        }
    }
}
