import AppKit
import SwiftUI

/// Opens Lumen's main window and makes sure it really ends up in front.
///
/// `openWindow` alone isn't enough for a menu bar app. Since macOS 14, `NSApp.activate()` is
/// only a request: when another app is in front (for example right after launch at login),
/// it is refused, and the window opens behind that app's windows, so it looks like nothing
/// happened. A hidden app (⌘H) keeps new windows hidden too.
@MainActor
enum MainWindow {
    /// SwiftUI gives a `Window` scene's window the scene's ID.
    static var window: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue == SceneID.main }
    }

    static func show(using openWindow: OpenWindowAction) {
        // An accessory app that turns regular only after the window appears loses the
        // activation it asked for, so switch first. `windowAppeared` would do it anyway.
        NSApp.setActivationPolicy(.regular)
        if NSApp.isHidden { NSApp.unhide(nil) }
        openWindow(id: SceneID.main)
        NSApp.activate()
        Task { @MainActor in
            // SwiftUI creates or orders in the window on a later turn of the run loop.
            for _ in 0..<40 {
                if let window, window.isVisible || window.isMiniaturized {
                    bringToFront(window)
                    return
                }
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
    }

    private static func bringToFront(_ window: NSWindow) {
        if window.isMiniaturized { window.deminiaturize(nil) }
        // Works even when activation was refused: the window is in front, one click makes it key.
        window.orderFrontRegardless()
        window.makeKey()
        NSApp.activate()
    }
}
