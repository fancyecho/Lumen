import AppKit
import Foundation

/// Mirrors the live wallpaper into the system desktop picture.
///
/// macOS briefly shows the real desktop picture during Mission Control, Space
/// switches and full-screen transitions, and uses it to tint the menu bar. Setting it
/// to a frame of the live wallpaper keeps all of those consistent. The user's
/// original picture is remembered per display and restored when a wallpaper is cleared.
@MainActor
final class StillFrameSync {
    private static let originalsKey = "originalDesktopPictures"
    private var originals: [String: String]
    private var tasks: [String: Task<Void, Never>] = [:]

    init() {
        originals = UserDefaults.standard.dictionary(forKey: Self.originalsKey) as? [String: String] ?? [:]
    }

    /// The live renderer's current frame at a display's pixel size, or `nil` if it has none yet.
    typealias LiveFrame = @MainActor (CGSize) async -> CGImage?

    /// Web pages and scenes look settled (intros, fades, particles) after this long.
    private static let settleSeconds = 4.0

    /// `debounce` waits for a slider drag to settle before rendering a new still. `liveFrame`
    /// lets web and scene wallpapers use a real frame instead of their project preview, which is
    /// often small and framed differently.
    func sync(_ wallpaper: Wallpaper, on screen: NSScreen, library: LibraryStore, scaling: VideoScaling,
              debounce: Bool = false, liveFrame: LiveFrame? = nil) {
        let displayID = screen.displayUUID
        let pixelSize = screen.pixelSize
        tasks[displayID]?.cancel()
        tasks[displayID] = Task { @MainActor [weak self] in
            do {
                if debounce { try await Task.sleep(for: .milliseconds(700)) }
                guard let self else { return }
                if let liveFrame, wallpaper.kind.hasProjectPreview {
                    try await self.syncRendered(wallpaper, displayID: displayID, pixelSize: pixelSize,
                                                library: library, scaling: scaling, liveFrame: liveFrame)
                } else {
                    let url = try await self.stillImage(for: wallpaper, pixelSize: pixelSize, library: library, scaling: scaling)
                    try self.apply(url, to: displayID)
                }
            } catch is CancellationError {
            } catch {
                Log.engine.error("Still frame sync failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Shows the project preview right away, then replaces it with a frame of the running
    /// wallpaper once it has settled. Rendered stills are cached like the others.
    private func syncRendered(_ wallpaper: Wallpaper, displayID: String, pixelSize: CGSize, library: LibraryStore,
                              scaling: VideoScaling, liveFrame: LiveFrame) async throws {
        let rendered = renderedStillURL(for: wallpaper, pixelSize: pixelSize, library: library, scaling: scaling)
        if FileManager.default.fileExists(atPath: rendered.path) {
            try apply(rendered, to: displayID)
            return
        }
        if let preview = try? await stillImage(for: wallpaper, pixelSize: pixelSize, library: library, scaling: scaling) {
            try apply(preview, to: displayID)
        }
        // A scene that is still loading has no frame yet; give it one more chance.
        for _ in 0..<2 {
            try await Task.sleep(for: .seconds(Self.settleSeconds))
            guard let frame = await liveFrame(pixelSize) else { continue }
            try Task.checkCancellation()
            try MediaInspector.writeJPEG(frame, to: rendered, quality: 0.9)
            pruneStills(keeping: rendered)
            try apply(rendered, to: displayID)
            return
        }
    }

    private func apply(_ url: URL, to displayID: String) throws {
        try Task.checkCancellation()
        guard let screen = NSScreen.screen(withUUID: displayID) else { return }
        rememberOriginal(for: screen)
        try NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: [
            .imageScaling: NSNumber(value: NSImageScaling.scaleProportionallyUpOrDown.rawValue),
            .allowClipping: NSNumber(value: true),
        ])
    }

    /// Named like the preview-based still, plus the property values (they change how it looks).
    private func renderedStillURL(for wallpaper: Wallpaper, pixelSize: CGSize, library: LibraryStore, scaling: VideoScaling) -> URL {
        let framing = wallpaper.resolvedFraming
        let placement = framing.isCentered && scaling == .fill ? "" : "-\(StableHash.hex(of: [framing.horizontal, framing.vertical, framing.zoom]))\(scaling.rawValue)"
        let stamp = library.contentStamp(for: wallpaper)
        let content = stamp.isEmpty ? "" : "-\(stamp.prefix(8))"
        let values = StableHash.hex(of: wallpaper.package?.resolvedValues ?? [:])
        return AppPaths.stills.appending(path: "r-\(wallpaper.id.uuidString)\(content)-\(values)\(placement)-\(Int(pixelSize.width))x\(Int(pixelSize.height)).jpg")
    }

    /// Stops any in-flight sync for `displayID` without touching the system desktop choice
    /// (used when Lock Screen takes ownership of that display's Desktop Aerial).
    func cancel(for displayID: String) {
        tasks[displayID]?.cancel()
        tasks[displayID] = nil
    }

    func restoreOriginal(for screen: NSScreen) {
        let displayID = screen.displayUUID
        tasks[displayID]?.cancel()
        tasks[displayID] = nil
        guard let path = originals.removeValue(forKey: displayID) else { return }
        persist()
        guard FileManager.default.fileExists(atPath: path) else { return }
        try? NSWorkspace.shared.setDesktopImageURL(URL(fileURLWithPath: path), for: screen, options: [:])
    }

    func restoreAll() {
        for screen in NSScreen.screens { restoreOriginal(for: screen) }
    }

    private func rememberOriginal(for screen: NSScreen) {
        let displayID = screen.displayUUID
        guard originals[displayID] == nil,
              let current = NSWorkspace.shared.desktopImageURL(for: screen),
              !current.path.hasPrefix(AppPaths.stills.path)
        else { return }
        originals[displayID] = current.path
        persist()
    }

    private func persist() {
        UserDefaults.standard.set(originals, forKey: Self.originalsKey)
    }

    private func stillImage(for wallpaper: Wallpaper, pixelSize: CGSize, library: LibraryStore, scaling: VideoScaling) async throws -> URL {
        let width = Int(pixelSize.width), height = Int(pixelSize.height)
        let framing = wallpaper.resolvedFraming
        let placement = framing.isCentered && scaling == .fill ? "" : "-\(StableHash.hex(of: [framing.horizontal, framing.vertical, framing.zoom]))\(scaling.rawValue)"
        // A file replaced in place keeps the wallpaper's ID, so the name also carries its content stamp.
        let stamp = library.contentStamp(for: wallpaper)
        let content = stamp.isEmpty ? "" : "-\(stamp.prefix(8))"
        let tag: String
        switch wallpaper.kind {
        case .video:
            tag = "v-\(wallpaper.id.uuidString)-\(wallpaper.video?.optimized?.fileName ?? "source")\(content)\(placement)"
        case .shader:
            tag = "s-\(StableHash.hex(of: wallpaper.shader))\(placement)"
        case .web, .scene, .native:
            tag = "p-\(wallpaper.id.uuidString)\(content)\(placement)"
        }
        let url = AppPaths.stills.appending(path: "\(tag)-\(width)x\(height).jpg")
        if FileManager.default.fileExists(atPath: url.path) { return url }

        let image: CGImage
        switch wallpaper.kind {
        case .video:
            guard let source = library.playbackURL(for: wallpaper) else { throw ShaderError.missingSource }
            let frame = try await MediaInspector.frame(of: source, maxPixelSize: nil, at: 0, exact: true)
            // Place the frame exactly as the desktop window does (position, zoom, scaling).
            guard let placed = framing.render(frame, into: pixelSize, scaling: scaling) else { throw ShaderError.renderFailed }
            image = placed
        case .web, .scene, .native:
            // The project's preview (or Lumen's thumbnail) stands in for a rendered frame.
            guard let url = library.previewURL(for: wallpaper) ?? library.thumbnailURL(for: wallpaper),
                  let frame = MediaInspector.loadImage(at: url),
                  let placed = framing.render(frame, into: pixelSize, scaling: scaling)
            else { throw ShaderError.renderFailed }
            image = placed
        case .shader:
            guard let config = wallpaper.shader else { throw ShaderError.missingSource }
            // The desktop renderer starts its clock at 12 shader-seconds; match that frame.
            let scale = min(1, 3840 / max(pixelSize.width, 1))
            let size = CGSize(width: pixelSize.width * scale, height: pixelSize.height * scale)
            image = try MetalContext.shared.snapshot(of: config, size: size, time: 12 / max(config.params.speed, 0.01), framing: framing)
        }
        try MediaInspector.writeJPEG(image, to: url, quality: 0.9)
        pruneStills(keeping: url)
        return url
    }

    /// Keeps the stills folder from growing forever.
    private func pruneStills(keeping current: URL) {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: AppPaths.stills, includingPropertiesForKeys: keys) else { return }
        let inUse = Set(originals.values)
        let sorted = files.sorted {
            let a = (try? $0.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast
            return a > b
        }
        for file in sorted.dropFirst(16) where file != current && !inUse.contains(file.path) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

private extension WallpaperKind {
    /// Kinds whose still otherwise comes from the project's preview image.
    var hasProjectPreview: Bool {
        switch self {
        case .web, .scene, .native: true
        case .video, .shader: false
        }
    }
}
