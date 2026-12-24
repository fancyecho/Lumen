import AppKit
import Observation
import SwiftUI
import WebKit

struct Toast: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let symbol: String
    /// Takes back what the toast reports. Such a toast stays up longer.
    var undo: (@MainActor () -> Void)?

    static func == (a: Toast, b: Toast) -> Bool { a.id == b.id }
}

/// Composition root: owns every store and exposes the user-facing actions.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    let settings = AppSettings()
    let library = LibraryStore()
    let system = SystemMonitor()
    let router = Router()
    let engine: WallpaperEngine
    let playlists: PlaylistStore
    let lockScreen: LockScreenManager
    let covers: CoverStore
    let drafts = ShaderDraftStore()
    let flight = ArtworkFlight()
    let showcase = Showcase()
    let workshop = WorkshopLibrary()
    let steam: SteamWorkshop
    /// Steam Workshop browsing state; lives here so results survive switching tabs.
    let workshopBrowser = WorkshopBrowser()
    let updater = AppUpdater()

    var isImporterPresented = false
    var isWebPageSheetPresented = false
    var isSteamPanelPresented = false
    var pendingDeletion: Wallpaper?
    private(set) var toast: Toast?

    /// Set at launch at login and cleared a few seconds later: a main window that appears in
    /// that time is closed so Lumen starts quietly in the menu bar.
    @ObservationIgnored var launchedAsLoginItem = false
    @ObservationIgnored private var started = false

    private init() {
        engine = WallpaperEngine(settings: settings, library: library, system: system)
        playlists = PlaylistStore(library: library)
        lockScreen = LockScreenManager(settings: settings, library: library, engine: engine)
        steam = SteamWorkshop(library: library)
        covers = CoverStore(library: library, settings: settings, system: system)
        playlists.applyHandler = { [weak self] wallpaper in
            self?.engine.apply(wallpaper, to: .allDisplays, animated: true)
            self?.lockScreen.wallpaperDidChange()
        }
    }

    func start() {
        guard !started else { return }
        started = true
        AppPaths.prepare()
        library.load()
        drafts.load(for: Set(library.all.map(\.id)))
        system.start()
        engine.start()
        adoptSceneAssets()
        playlists.start()
        lockScreen.start()
        updater.onAutomaticFind = { [weak self] release in
            self?.showToast(String(localized: "Lumen \(release.version) is available. Install it from Settings › General."),
                            symbol: "arrow.down.circle.fill")
        }
        updater.checkAutomaticallyIfDue()
        #if DEBUG
        openDebugRoute()
        #endif
    }

    #if DEBUG
    /// `-LumenDebugRoute wallpaper:<uuid>` (or `studio:`, `playlists`, `studio`) opens a page at launch,
    /// for screenshots and UI checks without clicking through.
    private func openDebugRoute() {
        // `-LumenDebugImport <folder,folder>` imports projects; `-LumenDebugApply <title>` then
        // shows one on every display without touching the lock screen. For testing only.
        if let folders = UserDefaults.standard.string(forKey: "LumenDebugImport") {
            let urls = folders.split(separator: ",").map { URL(fileURLWithPath: String($0)) }
            Task {
                _ = await library.importFiles(urls, source: "wallpapermachine")
                if let title = UserDefaults.standard.string(forKey: "LumenDebugApply"),
                   let wallpaper = library.items.first(where: { $0.title.localizedCaseInsensitiveContains(title) }) {
                    engine.apply(wallpaper, to: .allDisplays)
                }
            }
        } else if let title = UserDefaults.standard.string(forKey: "LumenDebugApply"),
                  let wallpaper = library.items.first(where: { $0.title.localizedCaseInsensitiveContains(title) }) {
            engine.apply(wallpaper, to: .allDisplays)
        }
        if UserDefaults.standard.bool(forKey: "LumenDebugSteam") { isSteamPanelPresented = true }
        // `-LumenDebugInstallUpdate YES` checks GitHub and installs a newer release straight away,
        // to test the whole update path on a throwaway copy built with a lower version.
        if UserDefaults.standard.bool(forKey: "LumenDebugInstallUpdate") {
            Task {
                // The automatic check may already be running; wait for it instead of skipping.
                while updater.state == .checking { try? await Task.sleep(for: .milliseconds(200)) }
                if updater.available == nil { await updater.check() }
                if let release = updater.available { await updater.install(release) }
            }
        }
        // `-LumenDebugDelete <uuid>` removes a wallpaper a test added, through the normal delete path.
        if let id = UserDefaults.standard.string(forKey: "LumenDebugDelete").flatMap(UUID.init(uuidString:)),
           let wallpaper = library.wallpaper(id: id) {
            delete(wallpaper)
        }
        guard let raw = UserDefaults.standard.string(forKey: "LumenDebugRoute") else { return }
        let parts = raw.split(separator: ":", maxSplits: 1).map(String.init)
        if parts.count == 2, let id = UUID(uuidString: parts[1]) {
            switch parts[0] {
            case "wallpaper": router.open(.wallpaper(id))
            case "studio": router.open(.studio(id))
            case "playlist": router.open(.playlist(id))
            default: break
            }
        } else if let tab = AppTab(rawValue: raw) {
            router.show(tab)
        }
    }
    #endif

    func shutdown() {
        drafts.flush()
        engine.shutdown()
    }

    // MARK: Actions

    /// With a `probe`, the picture there grows to fill the screen for a moment (see `Showcase`).
    func setWallpaper(_ wallpaper: Wallpaper, on target: DisplayTarget, from probe: ArtworkProbe? = nil) {
        let undo = desktopUndo()
        let stopped = playlists.active
        playlists.stop()
        engine.apply(wallpaper, to: target)
        lockScreen.wallpaperDidChange()
        var message = String(localized: "“\(wallpaper.title)” is on \(label(for: target))")
        if let stopped { message += String(localized: " · “\(stopped.name)” stopped") }
        let unveils = probe != nil && settings.unveilsWallpaper && isWindowDisplay(target)
        // The picture covers the message for the first few seconds, which mustn't come off its time.
        showToast(message, symbol: "checkmark.circle.fill", undo: undo, extraSeconds: unveils ? 3 : 0)
        if unveils { showcase.unveil(wallpaper, from: probe) }
    }

    /// Whether the main window is on a display this target covers; elsewhere there is nothing to unveil here.
    private func isWindowDisplay(_ target: DisplayTarget) -> Bool {
        switch target {
        case .allDisplays: true
        case .display(let id): MainWindow.window?.screen?.displayUUID == id
        }
    }

    func clearWallpaper(on target: DisplayTarget) {
        let undo = desktopUndo()
        playlists.stop()
        engine.clear(target)
        lockScreen.wallpaperDidChange()
        showToast(String(localized: "Showing the system wallpaper"), symbol: "display", undo: undo)
    }

    /// Shows a random other wallpaper. A running rotation keeps running: the pick comes from its
    /// own wallpapers. Otherwise it's any other one from the library.
    func surpriseMe(on display: WallpaperEngine.Display?) {
        let undo = desktopUndo()
        if playlists.surprise() {
            guard let shown = playlists.currentID.flatMap({ library.wallpaper(id: $0) }) else { return }
            showToast(String(localized: "“\(shown.title)” is on \(label(for: .allDisplays))"), symbol: "shuffle", undo: undo)
            return
        }
        guard let pick = library.all.filter({ $0.id != display?.wallpaperID }).randomElement() else { return }
        let target: DisplayTarget = engine.displays.count > 1 ? (display.map { .display($0.id) } ?? .allDisplays) : .allDisplays
        setWallpaper(pick, on: target)
    }

    /// Puts the desktop back the way it is now, including a rotation that is about to stop.
    private func desktopUndo() -> @MainActor () -> Void {
        let assignments = engine.currentAssignments, session = playlists.session
        return { [weak self] in
            guard let self else { return }
            self.playlists.stop()
            self.engine.restore(assignments)
            if let session { self.playlists.resume(session) }
            self.lockScreen.wallpaperDidChange()
        }
    }

    /// Moves/zooms a wallpaper everywhere it's shown, live.
    func setFraming(_ framing: WallpaperFraming, for wallpaperID: UUID) {
        library.setFraming(framing, for: wallpaperID)
        engine.updateFraming(wallpaperID: wallpaperID)
        lockScreen.wallpaperDidChange()
    }

    /// Changes a web or scene wallpaper's user property everywhere it's shown, live.
    func setProperty(_ value: PropertyValue?, key: String, for wallpaperID: UUID) {
        library.setPropertyValue(value, key: key, for: wallpaperID)
        engine.updateProperties(wallpaperID: wallpaperID)
    }

    func resetProperties(for wallpaperID: UUID) {
        library.resetProperties(for: wallpaperID)
        engine.updateProperties(wallpaperID: wallpaperID)
    }

    func importFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        Task {
            let result = await library.importFiles(urls)
            if let failure = result.failures.first, result.added.isEmpty {
                showToast("\(failure.name): \(failure.reason)", symbol: "exclamationmark.triangle.fill")
            } else if !result.added.isEmpty {
                let count = result.added.count
                var message = count == 1
                    ? String(localized: "Added “\(result.added[0].title)”")
                    : String(localized: "Added \(count) wallpapers")
                if !result.failures.isEmpty {
                    message += String(localized: " · \(result.failures.count) skipped")
                }
                showToast(message, symbol: "square.and.arrow.down.fill")
            }
        }
    }

    /// Adds Wallpaper Engine projects found by the Workshop page.
    func importWorkshop(_ projects: [DiscoveredProject]) {
        guard !projects.isEmpty else { return }
        Task {
            var added = 0
            var failures: [(name: String, reason: String)] = []
            for (kind, group) in Dictionary(grouping: projects, by: \.source) {
                let source = WorkshopSource(url: URL(fileURLWithPath: "/"), kind: kind).importSource
                let result = await library.importFiles(group.map(\.folder), source: source)
                added += result.added.count
                failures += result.failures
            }
            if added == 0, let failure = failures.first {
                showToast("\(failure.name): \(failure.reason)", symbol: "exclamationmark.triangle.fill")
            } else if added > 0 {
                var message = added == 1 ? String(localized: "Added 1 wallpaper") : String(localized: "Added \(added) wallpapers")
                if !failures.isEmpty { message += String(localized: " · \(failures.count) skipped") }
                showToast(message, symbol: "square.and.arrow.down.fill")
            }
        }
    }

    func addWebPage(_ url: URL, title: String?) {
        do {
            let wallpaper = try library.addWebPage(url, title: title)
            showToast(String(localized: "Added “\(wallpaper.title)”"), symbol: "globe")
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill")
        }
    }

    /// Moves a wallpaper to the Trash.
    func delete(_ wallpaper: Wallpaper) {
        guard !wallpaper.isBuiltin else { return }
        let restoreDesktop = engine.displays(showing: wallpaper.id).isEmpty ? nil : desktopUndo()
        let memberships = playlists.memberships(of: wallpaper.id)
        let deleted: LibraryStore.Deleted
        do {
            deleted = try library.delete(wallpaper.id)
        } catch {
            showToast(String(localized: "Couldn't move “\(wallpaper.title)” to the Trash. \(error.localizedDescription)"), symbol: "exclamationmark.triangle.fill")
            return
        }
        engine.forget(wallpaperID: wallpaper.id)
        playlists.removeWallpaper(wallpaper.id)
        ThumbnailCache.shared.invalidate(wallpaper)
        if router.route == .wallpaper(wallpaper.id) || router.route == .studio(wallpaper.id) { router.back() }
        showToast(String(localized: "Moved “\(wallpaper.title)” to the Trash"), symbol: "trash.fill") { [weak self] in
            guard let self else { return }
            do {
                try self.library.restore(deleted)
                self.playlists.restore(wallpaper.id, to: memberships)
                restoreDesktop?()
            } catch {
                self.showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill")
            }
        }
        if wallpaper.kind == .web {
            // Each web wallpaper had its own cookies and storage; they go too, once undo is over.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.undoSeconds + 2))
                guard self?.library.wallpaper(id: wallpaper.id) == nil else { return }
                try? await WKWebsiteDataStore.remove(forIdentifier: wallpaper.id)
            }
        }
    }

    func optimize(_ wallpaper: Wallpaper) {
        let maxWidth = NSScreen.screens.map { Int($0.pixelSize.width) }.max() ?? 3840
        Task {
            do {
                switch try await library.optimize(wallpaper.id, maxDisplayWidth: maxWidth) {
                case .optimized(let saved):
                    ThumbnailCache.shared.invalidate(wallpaper)
                    engine.reload(wallpaperID: wallpaper.id)
                    lockScreen.wallpaperDidChange()
                    showToast(String(localized: "Optimized “\(wallpaper.title)” · saved \(Format.bytes(saved))"), symbol: "bolt.fill")
                case .keptOriginal:
                    showToast(String(localized: "“\(wallpaper.title)” is already compact, so Lumen kept the original"), symbol: "checkmark.seal.fill")
                case .notNeeded:
                    break
                }
            } catch {
                showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill")
            }
        }
    }

    func revealInFinder(_ wallpaper: Wallpaper) {
        guard let url = library.sourceURL(for: wallpaper) ?? library.packageFolder(for: wallpaper) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func label(for target: DisplayTarget) -> String {
        switch target {
        case .allDisplays:
            return engine.displays.count > 1 ? String(localized: "all displays") : String(localized: "your desktop")
        case .display(let id):
            return engine.displays.first { $0.id == id }?.name ?? String(localized: "that display")
        }
    }

    /// Copies assets that another app or a chosen folder holds into Lumen's own folder, so
    /// scenes keep working if that app or folder goes away.
    func adoptSceneAssets() {
        let path = settings.sceneAssetsPath
        Task.detached(priority: .utility) { [weak self] in
            guard SceneAssetsLocator.adoptExternalCopy(configured: path) else { return }
            await self?.settings.sceneAssetsDidChange()
        }
    }

    /// Downloads Wallpaper Engine's shared assets from Steam into Lumen's own folder.
    func downloadSceneAssets() {
        steam.downloadSceneAssets { [weak self] in
            self?.settings.sceneAssetsDidChange()
            self?.showToast(String(localized: "Scene assets downloaded. Scenes can render again."), symbol: "checkmark.circle.fill")
        }
    }

    /// Long enough to notice the wrong wallpaper went on, or away, and reach for the button.
    private static let undoSeconds = 8.0

    func showToast(_ message: String, symbol: String, undo: (@MainActor () -> Void)? = nil, extraSeconds: Double = 0) {
        let toast = Toast(message: message, symbol: symbol, undo: undo)
        withAnimation(.snappy) { self.toast = toast }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds((undo == nil ? 2.8 : Self.undoSeconds) + extraSeconds))
            dismiss(toast)
        }
    }

    func undo(_ toast: Toast) {
        dismiss(toast)
        toast.undo?()
    }

    private func dismiss(_ toast: Toast) {
        guard self.toast == toast else { return }
        withAnimation(.smooth) { self.toast = nil }
    }
}
