import AppKit
import Foundation
import Observation

struct ImportJob: Identifiable, Equatable {
    let id: UUID
    let name: String
}

struct ImportResult {
    var added: [Wallpaper] = []
    var failures: [(name: String, reason: String)] = []
}

/// The user's wallpapers on disk, plus the built-in generative presets.
@MainActor
@Observable
final class LibraryStore {
    private(set) var items: [Wallpaper] = []
    private(set) var favoriteBuiltins: Set<UUID> = []
    private(set) var importJobs: [ImportJob] = []
    private(set) var optimizing: [UUID: Double] = [:]
    private(set) var revision = 0
    /// Built-in presets are immutable, so their position/zoom lives here.
    private(set) var builtinFramings: [UUID: WallpaperFraming] = [:]

    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    private static let favoritesKey = "favoriteBuiltinWallpapers"
    private static let builtinFramingsKey = "builtinWallpaperFramings"

    // MARK: Lookup

    var builtins: [Wallpaper] {
        BuiltinShaders.wallpapers.map(decorated)
    }

    private func decorated(_ builtin: Wallpaper) -> Wallpaper {
        var copy = builtin
        copy.isFavorite = favoriteBuiltins.contains(builtin.id)
        copy.framing = builtinFramings[builtin.id]
        return copy
    }

    var all: [Wallpaper] { items + builtins }
    var videos: [Wallpaper] { items.filter { $0.kind == .video } }
    var customShaders: [Wallpaper] { items.filter { $0.kind == .shader } }
    var webPages: [Wallpaper] { items.filter { $0.kind == .web } }
    var scenes: [Wallpaper] { items.filter { $0.kind == .scene } }
    var totalDiskUsage: Int64 {
        items.reduce(0) { total, item in
            let video = item.video.map { $0.fileSize + ($0.optimized?.fileSize ?? 0) } ?? 0
            return total + video + (item.package?.byteCount ?? 0)
        }
    }

    /// Workshop items already imported, so discovery can mark them and skip duplicates.
    var workshopIDs: Set<String> { Set(items.compactMap { $0.package?.workshopID }) }

    func wallpaper(workshopID: String) -> Wallpaper? {
        items.first { $0.package?.workshopID == workshopID }
    }

    func wallpaper(id: UUID) -> Wallpaper? {
        if let item = items.first(where: { $0.id == id }) { return item }
        guard let builtin = BuiltinShaders.preset(id: id)?.wallpaper else { return nil }
        return decorated(builtin)
    }

    /// The file the engine should decode: the optimised variant when one exists.
    func playbackURL(for wallpaper: Wallpaper) -> URL? {
        guard let video = wallpaper.video else { return nil }
        let folder = AppPaths.folder(for: wallpaper.id)
        if let optimized = video.optimized {
            let url = folder.appending(path: optimized.fileName)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return folder.appending(path: video.fileName)
    }

    func sourceURL(for wallpaper: Wallpaper) -> URL? {
        guard let video = wallpaper.video else { return nil }
        return AppPaths.folder(for: wallpaper.id).appending(path: video.fileName)
    }

    func thumbnailURL(for wallpaper: Wallpaper) -> URL? {
        guard wallpaper.kind != .shader, !wallpaper.isBuiltin else { return nil }
        return AppPaths.folder(for: wallpaper.id).appending(path: "thumb.jpg")
    }

    /// Where a scene's rendered cover belongs (it may not exist yet; see `CoverStore`). The name
    /// carries the scene's files and property values, so changing either asks for a new cover.
    func coverURL(for wallpaper: Wallpaper) -> URL? {
        guard wallpaper.kind == .scene, let package = wallpaper.package else { return nil }
        let look = "1|" + contentStamp(for: wallpaper) + "|" + StableHash.hex(of: package.resolvedValues)
        return AppPaths.folder(for: wallpaper.id).appending(path: "cover-\(StableHash.hex(Data(look.utf8))).jpg")
    }

    nonisolated static func coverFiles(in folder: URL) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.lastPathComponent.hasPrefix("cover-") }
    }

    /// The cover to show now: the current one, or the previous one while a new one is rendered.
    func shownCoverURL(for wallpaper: Wallpaper) -> URL? {
        guard let current = coverURL(for: wallpaper) else { return nil }
        if FileManager.default.fileExists(atPath: current.path) { return current }
        return Self.coverFiles(in: current.deletingLastPathComponent()).first { $0.pathExtension == "jpg" }
    }

    /// A few silent seconds that start on the cover, for previews that shouldn't load the scene.
    func coverClipURL(for wallpaper: Wallpaper) -> URL? {
        guard let clip = shownCoverURL(for: wallpaper)?.deletingPathExtension().appendingPathExtension("mov"),
              FileManager.default.fileExists(atPath: clip.path)
        else { return nil }
        return clip
    }

    /// The folder holding a web or scene project's files.
    func packageFolder(for wallpaper: Wallpaper) -> URL? {
        guard let package = wallpaper.package, package.remoteURL == nil else { return nil }
        return AppPaths.folder(for: wallpaper.id).appending(path: package.folder, directoryHint: .isDirectory)
    }

    /// A short hash of the files a wallpaper plays from (names, sizes, modification dates).
    /// Caches built from those files (the Lock Screen movie, the desktop still) key on it so they
    /// notice a file replaced in place, which keeps the same ID, settings and framing. Only the
    /// top level of a package is read, so this is cheap enough for every refresh; an edit deep
    /// inside an unpacked project is not seen.
    func contentStamp(for wallpaper: Wallpaper) -> String {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files: [URL]
        if wallpaper.kind == .video {
            files = playbackURL(for: wallpaper).map { [$0] } ?? []
        } else if let folder = packageFolder(for: wallpaper) {
            // Files Lumen itself writes next to a package are not the wallpaper's content;
            // counting them would re-record the Lock Screen whenever a thumbnail is refreshed.
            let lumenFiles: Set<String> = ["thumb.jpg", "poster.jpg", "optimized.mp4"]
            files = (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
            ))?.filter { !lumenFiles.contains($0.lastPathComponent) } ?? []
        } else {
            return ""
        }
        let parts = files.sorted { $0.lastPathComponent < $1.lastPathComponent }.map { url in
            let values = try? url.resourceValues(forKeys: keys)
            let modified = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
            return "\(url.lastPathComponent):\(values?.fileSize ?? 0):\(Int(modified))"
        }
        return parts.isEmpty ? "" : StableHash.hex(Data(parts.joined(separator: "|").utf8))
    }

    /// Animated or still preview shipped with a project.
    func previewURL(for wallpaper: Wallpaper) -> URL? {
        guard let folder = packageFolder(for: wallpaper), let preview = wallpaper.package?.preview else { return nil }
        let url = folder.appending(path: preview)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: Persistence

    func load() {
        favoriteBuiltins = Set((UserDefaults.standard.stringArray(forKey: Self.favoritesKey) ?? []).compactMap(UUID.init(uuidString:)))
        if let data = UserDefaults.standard.data(forKey: Self.builtinFramingsKey),
           let stored = try? JSONDecoder().decode([UUID: WallpaperFraming].self, from: data) {
            builtinFramings = stored
        }
        guard let data = try? Data(contentsOf: AppPaths.libraryFile) else { return }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            items = try decoder.decode([Wallpaper].self, from: data)
            for index in items.indices { NativeWallpaper.refresh(&items[index]) }
        } catch {
            // Never let the next save replace a library this build can't read (a newer build's
            // file, a damaged write): keep a copy beside it first.
            Log.library.error("Library file unreadable: \(error.localizedDescription, privacy: .public)")
            let backup = AppPaths.libraryFile.deletingPathExtension()
                .appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.copyItem(at: AppPaths.libraryFile, to: backup)
        }
        dropOversizedOptimizedCopies()
    }

    /// Earlier builds could produce an "optimised" copy larger than the source. Remove those
    /// so playback falls back to the original and the improved optimiser can be run again.
    private func dropOversizedOptimizedCopies() {
        var changed = false
        for index in items.indices {
            guard let video = items[index].video, let optimized = video.optimized,
                  Double(optimized.fileSize) > Double(video.fileSize) * VideoOptimizer.requiredSaving
            else { continue }
            try? FileManager.default.removeItem(at: AppPaths.folder(for: items[index].id).appending(path: optimized.fileName))
            items[index].video?.optimized = nil
            changed = true
            Log.library.info("Removed an optimised copy that wasn't smaller than its source")
        }
        if changed { save() }
    }

    private func save() {
        revision += 1
        do {
            let data = try Self.encoder.encode(items)
            try data.write(to: AppPaths.libraryFile, options: .atomic)
        } catch {
            Log.library.error("Saving library failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Editing

    func update(_ wallpaper: Wallpaper) {
        guard let index = items.firstIndex(where: { $0.id == wallpaper.id }) else { return }
        items[index] = wallpaper
        save()
    }

    /// Updates position/zoom immediately; the file write is coalesced while a slider is dragged.
    func setFraming(_ framing: WallpaperFraming, for id: UUID) {
        let stored: WallpaperFraming? = framing.isCentered ? nil : framing.clamped
        if let index = items.firstIndex(where: { $0.id == id }) {
            guard items[index].framing != stored else { return }
            items[index].framing = stored
            pendingSave?.cancel()
            pendingSave = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                self?.save()
            }
        } else if BuiltinShaders.ids.contains(id) {
            guard builtinFramings[id] != stored else { return }
            builtinFramings[id] = stored
            if let data = try? JSONEncoder().encode(builtinFramings) {
                UserDefaults.standard.set(data, forKey: Self.builtinFramingsKey)
            }
        }
    }

    /// Changes one user property; `nil` returns it to the project's default.
    func setPropertyValue(_ value: PropertyValue?, key: String, for id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].package != nil else { return }
        guard items[index].package?.values[key] != value else { return }
        items[index].package?.values[key] = value
        pendingSave?.cancel()
        pendingSave = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    func resetProperties(for id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].package != nil else { return }
        items[index].package?.values = [:]
        save()
    }

    /// Records a thumbnail rendered after import (web snapshot, scene frame).
    func noteThumbnailChanged() { revision += 1 }

    func toggleFavorite(_ id: UUID) {
        if let index = items.firstIndex(where: { $0.id == id }) {
            items[index].isFavorite.toggle()
            save()
        } else if BuiltinShaders.ids.contains(id) {
            if favoriteBuiltins.contains(id) { favoriteBuiltins.remove(id) } else { favoriteBuiltins.insert(id) }
            UserDefaults.standard.set(favoriteBuiltins.map(\.uuidString), forKey: Self.favoritesKey)
        }
    }

    /// A deleted wallpaper and where its files went.
    struct Deleted {
        let wallpaper: Wallpaper
        let trashed: URL
        fileprivate let index: Int
    }

    /// The wallpaper's own entry, saved with its files when it goes to the Trash, so the folder
    /// can be dropped back into Lumen later with its name, options and position intact.
    nonisolated static let recordName = "lumen-wallpaper.json"

    /// Moves a wallpaper to the Trash. Throws, and keeps it, when it can't be moved there:
    /// deleting for good is never the fallback.
    func delete(_ id: UUID) throws -> Deleted {
        guard let index = items.firstIndex(where: { $0.id == id }) else { throw CocoaError(.fileNoSuchFile) }
        let wallpaper = items[index]
        let files = FileManager.default
        let folder = AppPaths.folder(for: id)
        // Shaders have no folder until now; theirs holds just the entry.
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.encoder.encode(wallpaper).write(to: folder.appending(path: Self.recordName), options: .atomic)
        // A folder named after a UUID means nothing in the Trash.
        let named = AppPaths.items.appending(path: Self.trashName(for: wallpaper), directoryHint: .isDirectory)
        try files.moveItem(at: folder, to: named)
        var trashed: NSURL?
        do {
            try files.trashItem(at: named, resultingItemURL: &trashed)
        } catch {
            try? files.moveItem(at: named, to: folder)
            throw error
        }
        items.remove(at: index)
        save()
        return Deleted(wallpaper: wallpaper, trashed: trashed as URL? ?? named, index: index)
    }

    /// Puts a wallpaper that was just deleted back where it was.
    func restore(_ deleted: Deleted) throws {
        guard wallpaper(id: deleted.wallpaper.id) == nil else { return }
        let folder = AppPaths.folder(for: deleted.wallpaper.id)
        try FileManager.default.moveItem(at: deleted.trashed, to: folder)
        try? FileManager.default.removeItem(at: folder.appending(path: Self.recordName))
        items.insert(deleted.wallpaper, at: min(deleted.index, items.count))
        save()
    }

    /// The entry in a folder that came out of the Trash.
    nonisolated static func record(in folder: URL) -> Wallpaper? {
        guard let data = try? Data(contentsOf: folder.appending(path: recordName)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Wallpaper.self, from: data)
    }

    private func importDeleted(_ record: Wallpaper, from folder: URL) async throws -> Wallpaper {
        if let existing = wallpaper(id: record.id) { throw PackageImporter.ImportError.alreadyInLibrary(existing.title) }
        let destination = AppPaths.folder(for: record.id)
        try await Task.detached(priority: .userInitiated) {
            try FileManager.default.copyItem(at: folder, to: destination)
            try? FileManager.default.removeItem(at: destination.appending(path: Self.recordName))
        }.value
        return record
    }

    /// The title as a file name, unique in the items folder.
    private static func trashName(for wallpaper: Wallpaper) -> String {
        let cleaned = wallpaper.title.map { "/:\n\r\0".contains($0) ? "-" : String($0) }.joined()
            .trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines))
        let name = "\(cleaned.isEmpty ? "Wallpaper" : String(cleaned.prefix(80))) (Lumen)"
        let isTaken = FileManager.default.fileExists(atPath: AppPaths.items.appending(path: name).path)
        return isTaken ? "\(name) \(wallpaper.id.uuidString.prefix(8))" : name
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    @discardableResult
    func saveShader(title: String, config: ShaderConfig, category: String) -> Wallpaper {
        let wallpaper = Wallpaper(
            id: UUID(), kind: .shader, title: title, category: category,
            author: "You", addedAt: Date(), shader: config
        )
        items.insert(wallpaper, at: 0)
        save()
        return wallpaper
    }

    // MARK: Import

    func importFiles(_ urls: [URL], source: String = "folder") async -> ImportResult {
        var result = ImportResult()
        for url in urls {
            let candidate = PackageImporter.classify(url)
            if case .unsupported(let reason) = candidate {
                result.failures.append((url.lastPathComponent, reason))
                continue
            }
            let job = ImportJob(id: UUID(), name: url.lastPathComponent)
            importJobs.append(job)
            do {
                let wallpaper: Wallpaper
                switch candidate {
                case .video(let file):
                    wallpaper = try await importVideo(from: file, id: job.id)
                case .project(let folder):
                    wallpaper = try await importProject(at: folder, id: job.id, source: source)
                case .webFolder(let folder, let entry):
                    wallpaper = try await PackageImporter.importWebFolder(folder, entry: entry, id: job.id)
                case .native(let folder, let native):
                    if let existing = items.first(where: { NativeWallpaper(package: $0.package) == native }) {
                        throw PackageImporter.ImportError.alreadyInLibrary(existing.title)
                    }
                    wallpaper = try await PackageImporter.importNative(folder, native: native, id: job.id)
                case .deleted(let folder, let record):
                    wallpaper = try await importDeleted(record, from: folder)
                case .unsupported:
                    throw PackageImporter.ImportError.notAWallpaper
                }
                items.insert(wallpaper, at: 0)
                save()
                result.added.append(wallpaper)
            } catch {
                result.failures.append((url.lastPathComponent, error.localizedDescription))
            }
            importJobs.removeAll { $0.id == job.id }
        }
        return result
    }

    /// Adds a web page shown straight from its address.
    func addWebPage(_ url: URL, title: String?) throws -> Wallpaper {
        let wallpaper = try PackageImporter.webPage(url, id: UUID(), title: title)
        items.insert(wallpaper, at: 0)
        save()
        return wallpaper
    }

    private func importProject(at folder: URL, id: UUID, source: String) async throws -> Wallpaper {
        let project = try await Task.detached(priority: .userInitiated) { try WEProject.load(folder: folder) }.value
        if let workshopID = project.workshopID, let existing = wallpaper(workshopID: workshopID) {
            throw PackageImporter.ImportError.alreadyInLibrary(existing.title)
        }
        guard project.kind == .video else {
            return try await PackageImporter.importProject(project, id: id, source: source)
        }
        // A video project becomes an ordinary video wallpaper that remembers where it came from.
        var wallpaper = try await importVideo(from: project.entryURL, id: id, title: project.title)
        var package = PackageAsset(entry: project.entry)
        package.folder = ""
        package.workshopID = project.workshopID
        package.source = source
        package.tags = project.tags
        package.contentRating = project.contentRating
        wallpaper.package = package
        wallpaper.category = PackageImporter.category(for: project.tags)
        wallpaper.author = source == "folder" ? "You" : "Steam Workshop"
        if let preview = project.previewURL, let video = wallpaper.video,
           case let size = PackageImporter.pixelSize(of: preview), max(size.width, size.height) >= 960,
           video.hasShape(of: size) {
            // Wallpaper Engine previews are hand-picked frames; prefer them to an arbitrary one, but
            // only when they're sharp and show the whole picture. Most are small squares that would
            // blur or behead every card, so the frame already taken from the video stays.
            PackageImporter.writeThumbnail(from: preview, to: AppPaths.folder(for: id).appending(path: "thumb.jpg"))
        }
        return wallpaper
    }

    private func importVideo(from source: URL, id: UUID, title: String? = nil) async throws -> Wallpaper {
        let folder = AppPaths.folder(for: id)
        let ext = source.pathExtension.isEmpty ? "mov" : source.pathExtension.lowercased()
        let destination = folder.appending(path: "video.\(ext)")

        // Copies are APFS clones on the same volume; other volumes can take a while.
        try await Task.detached(priority: .userInitiated) {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: destination)
        }.value

        do {
            let meta: MediaMetadata
            do {
                meta = try await MediaInspector.inspect(destination)
            } catch MediaError.notPlayable(let ext) where ext == "WEBM" {
                // AVFoundation has no WebM decoder, but WebKit does.
                try? FileManager.default.removeItem(at: folder)
                return try await PackageImporter.webVideoPackage(from: source, id: id, title: title ?? Self.prettyTitle(for: source))
            }
            let thumbnail = try await MediaInspector.frame(of: destination, maxPixelSize: CGSize(width: 960, height: 960), at: 0.08)
            try MediaInspector.writeJPEG(thumbnail, to: folder.appending(path: "thumb.jpg"))
            return Wallpaper(
                id: id,
                kind: .video,
                title: title ?? Self.prettyTitle(for: source),
                category: "Other",
                author: "You",
                addedAt: Date(),
                video: VideoAsset(
                    fileName: destination.lastPathComponent,
                    originalName: source.lastPathComponent,
                    width: meta.width, height: meta.height,
                    duration: meta.duration, frameRate: meta.frameRate,
                    codec: meta.codec, fileSize: meta.fileSize,
                    isHDR: meta.isHDR, hasAudio: meta.hasAudio,
                    optimized: nil
                )
            )
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    nonisolated static func prettyTitle(for url: URL) -> String {
        let raw = url.deletingPathExtension().lastPathComponent
        // UUIDs and hashes from download sites make poor titles.
        let compact = raw.filter { $0 != "-" && $0 != "_" && $0 != " " }
        if compact.count >= 16, compact.allSatisfy(\.isHexDigit) {
            return String(localized: "Untitled Video")
        }
        let base = raw
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
        let words = base.split(separator: " ").map(String.init)
        let joined = words.joined(separator: " ")
        guard !joined.isEmpty else { return "Untitled" }
        return joined == joined.lowercased() ? joined.capitalized : joined
    }

    // MARK: Optimisation

    enum OptimizationOutcome {
        case optimized(saved: Int64)
        /// The HEVC copy wasn't clearly smaller; the original is kept and optimisation isn't offered again.
        case keptOriginal
        case notNeeded
    }

    func optimize(_ wallpaperID: UUID, maxDisplayWidth: Int) async throws -> OptimizationOutcome {
        guard let wallpaper = wallpaper(id: wallpaperID),
              let video = wallpaper.video,
              let source = sourceURL(for: wallpaper),
              let plan = VideoOptimizer.plan(for: video, maxDisplayWidth: maxDisplayWidth)
        else { return .notNeeded }

        optimizing[wallpaperID] = 0
        defer { optimizing[wallpaperID] = nil }
        let output = AppPaths.folder(for: wallpaperID).appending(path: "optimized.mp4")
        try await VideoOptimizer.export(source, to: output, plan: plan) { [weak self] value in
            Task { @MainActor in
                guard let self, self.optimizing[wallpaperID] != nil else { return }
                self.optimizing[wallpaperID] = value
            }
        }
        let meta = try await MediaInspector.inspect(output)
        guard var current = self.wallpaper(id: wallpaperID), current.video != nil else { return .notNeeded }

        if Double(meta.fileSize) > Double(video.fileSize) * VideoOptimizer.requiredSaving {
            try? FileManager.default.removeItem(at: output)
            current.video?.optimizationDeclined = true
            update(current)
            return .keptOriginal
        }
        current.video?.optimized = OptimizedVideo(
            fileName: output.lastPathComponent, width: meta.width, height: meta.height, fileSize: meta.fileSize
        )
        update(current)
        return .optimized(saved: video.fileSize - meta.fileSize)
    }
}
