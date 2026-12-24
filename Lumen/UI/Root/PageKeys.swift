import AppKit
import SwiftUI

/// Hands arrows, Return, Space and Escape to the page in front, unless something is being typed.
///
/// SwiftUI only delivers keys to focused views, and macOS focuses pictures only for people who
/// turned keyboard navigation on. A gallery should answer the arrow keys for everyone.
@MainActor
final class PageKeys {
    static let shared = PageKeys()

    fileprivate final class Handler {
        var action: (PageKey) -> Bool = { _ in false }
    }

    private var handlers: [Handler] = []
    private var monitor: Any?
    /// A page took Space going down, so its release belongs to that page too.
    private var holdsSpace = false

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
            MainActor.assumeIsolated { PageKeys.shared.handle(event) } ? nil : event
        }
    }

    fileprivate func add(_ handler: Handler) {
        remove(handler)
        handlers.append(handler)
    }

    fileprivate func remove(_ handler: Handler) { handlers.removeAll { $0 === handler } }

    private func handle(_ event: NSEvent) -> Bool {
        guard let window = event.window, window === MainWindow.window, window.attachedSheet == nil,
              !(window.firstResponder is NSTextView), let key = Self.key(for: event)
        else { return false }
        // Holding Space down repeats it; only the first press and the release count. A press that went
        // to a focused control must get its release as well, or the control never fires.
        if key == .lookDown, event.isARepeat { return holdsSpace }
        if key == .lookUp, !holdsSpace { return false }
        let isTaken = handlers.reversed().contains { $0.action(key) }
        if key == .lookDown || key == .lookUp { holdsSpace = key == .lookDown && isTaken }
        return isTaken
    }

    private static func key(for event: NSEvent) -> PageKey? {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.type == .keyUp { return event.keyCode == 49 ? .lookUp : nil }
        if modifiers == .command { return [36, 76].contains(event.keyCode) ? .set : nil }
        guard modifiers.isEmpty else { return nil }
        switch event.keyCode {
        case 123: return .left
        case 124: return .right
        case 125: return .down
        case 126: return .up
        case 36, 76: return .open
        // With keyboard navigation on, Space presses the focused control.
        case 49: return NSApp.isFullKeyboardAccessEnabled ? nil : .lookDown
        case 53: return .cancel
        default: return nil
        }
    }
}

private struct PageKeysModifier: ViewModifier {
    @Environment(\.isPageCovered) private var isPageCovered
    @State private var handler = PageKeys.Handler()
    let action: (PageKey) -> Bool

    func body(content: Content) -> some View {
        // Refreshed on every update, so it always sees the page as it is now.
        let _ = handler.action = action
        content
            .onAppear { if !isPageCovered { PageKeys.shared.add(handler) } }
            .onDisappear { PageKeys.shared.remove(handler) }
            .onChange(of: isPageCovered) { _, covered in
                if covered { PageKeys.shared.remove(handler) } else { PageKeys.shared.add(handler) }
            }
    }
}

extension View {
    /// Answers the keyboard while this page is in front. Return `false` to let the key pass on.
    func onPageKey(_ action: @escaping (PageKey) -> Bool) -> some View { modifier(PageKeysModifier(action: action)) }
}

/// The picture chosen with the arrow keys, and where the pictures are.
@MainActor
@Observable
final class GridSelection {
    var id: UUID?
    @ObservationIgnored private var probes: [UUID: WeakProbe] = [:]

    private struct WeakProbe { weak var probe: ArtworkProbe? }

    func register(_ probe: ArtworkProbe, for id: UUID) { probes[id] = WeakProbe(probe: probe) }
    func probe(for id: UUID) -> ArtworkProbe? { probes[id]?.probe }
}

extension EnvironmentValues {
    @Entry var gridSelection: GridSelection?
}
