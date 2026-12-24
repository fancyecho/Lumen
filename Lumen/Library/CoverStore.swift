import Foundation
import Observation

/// Gives scenes a cover drawn by Lumen itself (see `SceneCoverRenderer`), one at a time and only
/// for wallpapers somebody is looking at: a card asks for its cover when it appears.
///
/// Covers live beside the wallpaper (`cover-<hash>.jpg` and `.mov`), named after the scene's files
/// and property values, so an edited scene gets a new one.
@MainActor
@Observable
final class CoverStore {
    /// Bumped per wallpaper when its cover lands, so views showing it load it.
    private(set) var revisions: [UUID: Int] = [:]

    @ObservationIgnored private let library: LibraryStore
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let system: SystemMonitor
    @ObservationIgnored private var queue: [UUID] = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    /// Covers that couldn't be rendered; not tried again until the next launch.
    @ObservationIgnored private var failed: Set<String> = []
    /// Rendering blocks its thread for seconds; that has no place on Swift's shared thread pool.
    private static let renderQueue = DispatchQueue(label: "app.lumen.scene-covers", qos: .utility)

    init(library: LibraryStore, settings: AppSettings, system: SystemMonitor) {
        self.library = library
        self.settings = settings
        self.system = system
    }

    func revision(of id: UUID) -> Int { revisions[id] ?? 0 }

    /// Renders the wallpaper's cover if it needs one. Cheap to call whenever artwork appears.
    func request(_ wallpaper: Wallpaper) {
        guard wallpaper.kind == .scene, !queue.contains(wallpaper.id),
              let still = library.coverURL(for: wallpaper), !failed.contains(still.lastPathComponent),
              !FileManager.default.fileExists(atPath: still.path),
              settings.sceneAssets != nil
        else { return }
        queue.append(wallpaper.id)
        if worker == nil { worker = Task { [weak self] in await self?.run() } }
    }

    /// Nobody is looking any more: finish the scene in hand, forget the rest.
    func cancelPending() { queue.removeAll() }

    private func run() async {
        // Newest first: after a scroll, the cards on screen come before the ones that left it.
        while let id = queue.popLast() {
            guard !system.thermalPressureHigh else {
                queue.removeAll()
                break
            }
            if let wallpaper = library.wallpaper(id: id) { await render(wallpaper) }
            // Leaves the GPU to the desktop and the window between scenes.
            try? await Task.sleep(for: .milliseconds(250))
        }
        worker = nil
    }

    private func render(_ wallpaper: Wallpaper) async {
        guard let still = library.coverURL(for: wallpaper), let folder = library.packageFolder(for: wallpaper),
              let package = wallpaper.package, let assets = settings.sceneAssets
        else { return }
        let source = SceneLoopRecorder.Source(folder: folder, entry: package.entry, assets: assets, values: package.resolvedValues)
        let clip = still.deletingPathExtension().appendingPathExtension("mov")
        let started = Date()
        let result: Result<Void, Error> = await withCheckedContinuation { continuation in
            Self.renderQueue.async {
                continuation.resume(returning: Result { try Self.renderFiles(source, still: still, clip: clip) })
            }
        }
        switch result {
        case .success:
            Log.library.info("Rendered a scene cover in \(Date().timeIntervalSince(started), format: .fixed(precision: 1)) s")
            ThumbnailCache.shared.invalidate(wallpaper)
            revisions[wallpaper.id, default: 0] += 1
        case .failure(let error):
            failed.insert(still.lastPathComponent)
            Log.library.error("No cover for a scene: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Renders under temporary names first, so a cover on disk is always complete.
    nonisolated private static func renderFiles(_ source: SceneLoopRecorder.Source, still: URL, clip: URL) throws {
        let files = FileManager.default
        let scratch = files.temporaryDirectory.appending(path: "cover-\(UUID().uuidString)")
        let newStill = scratch.appendingPathExtension("jpg"), newClip = scratch.appendingPathExtension("mov")
        defer { [newStill, newClip].forEach { try? files.removeItem(at: $0) } }
        try SceneCoverRenderer.render(source, stillTo: newStill, clipTo: newClip)
        LibraryStore.coverFiles(in: still.deletingLastPathComponent()).forEach { try? files.removeItem(at: $0) }
        try files.moveItem(at: newClip, to: clip)
        try files.moveItem(at: newStill, to: still)
    }
}
