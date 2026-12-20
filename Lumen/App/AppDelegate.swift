import AppKit
import CoreServices

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let diagnostics = LocalDiagnostics()

    func applicationWillFinishLaunching(_ notification: Notification) {
        AppModel.shared.launchedAsLoginItem = Self.isLoginItemLaunch()
        #if DEBUG
        // `-LumenDebugLoginLaunch YES` behaves like launch at login.
        if UserDefaults.standard.bool(forKey: "LumenDebugLoginLaunch") { AppModel.shared.launchedAsLoginItem = true }
        #endif
        _ = AppLanguage.atLaunch
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        diagnostics.start()
        AppModel.shared.start()
        if AppModel.shared.launchedAsLoginItem {
            // Only a window SwiftUI opens during launch is the one to hide. SwiftUI doesn't always
            // open one (macOS restores "no windows" when it was closed at the last quit), and then
            // the next window, opened from the menu bar, was closed again as soon as it appeared.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(5))
                AppModel.shared.launchedAsLoginItem = false
            }
        }
        #if DEBUG
        // `-LumenDebugStillFrame <file.jpg>` writes the first display's desktop still from the live renderer.
        if let path = UserDefaults.standard.string(forKey: "LumenDebugStillFrame"), !path.isEmpty {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(8))
                await AppModel.shared.engine.debugWriteLiveFrame(to: URL(fileURLWithPath: path))
            }
        }
        #endif
    }

    /// "Open With → Lumen" and drops on the Dock icon import the videos.
    func application(_ application: NSApplication, open urls: [URL]) {
        AppModel.shared.start()
        AppModel.shared.router.show(.library)
        AppModel.shared.importFiles(urls)
    }

    /// Wallpapers keep playing after the window closes; the menu bar item stays.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        diagnostics.stop()
        AppModel.shared.shutdown()
    }

    private static func isLoginItemLaunch() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
        return event.eventID == kAEOpenApplication
            && event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}
