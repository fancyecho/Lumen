import Foundation

/// Studio edits that haven't been saved. Leaving the editor used to throw them away; now they wait
/// here, across launches, until they are saved or reverted.
struct ShaderDraft: Codable, Equatable {
    var title: String
    var config: ShaderConfig
    /// The code in the editor, which may not have been run (or may not compile) yet.
    var source: String
}

@MainActor
final class ShaderDraftStore {
    private var drafts: [UUID: ShaderDraft] = [:]
    private var pendingSave: Task<Void, Never>?
    private let file: URL

    init(file: URL = AppPaths.root.appending(path: "shader-drafts.json")) {
        self.file = file
    }

    /// `ids` are the wallpapers that still exist; drafts of deleted ones go.
    func load(for ids: Set<UUID>) {
        guard let data = try? Data(contentsOf: file),
              let stored = try? JSONDecoder().decode([UUID: ShaderDraft].self, from: data)
        else { return }
        drafts = stored.filter { ids.contains($0.key) }
    }

    func draft(for id: UUID) -> ShaderDraft? { drafts[id] }

    /// Written half a second after the last change, so dragging a slider is one write.
    func keep(_ draft: ShaderDraft, for id: UUID) {
        guard drafts[id] != draft else { return }
        drafts[id] = draft
        pendingSave?.cancel()
        pendingSave = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    func discard(_ id: UUID) {
        guard drafts.removeValue(forKey: id) != nil else { return }
        save()
    }

    /// Writes changes still waiting for the delay; called before quitting.
    func flush() {
        if pendingSave != nil { save() }
    }

    private func save() {
        pendingSave?.cancel()
        pendingSave = nil
        if drafts.isEmpty {
            try? FileManager.default.removeItem(at: file)
        } else if let data = try? JSONEncoder().encode(drafts) {
            try? data.write(to: file, options: .atomic)
        }
    }
}
