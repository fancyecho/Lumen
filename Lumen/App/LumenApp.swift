import SwiftUI

@main
struct LumenApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let model = AppModel.shared

    var body: some Scene {
        Window("Lumen", id: SceneID.main) {
            RootView()
                .environment(model)
        }
        .windowToolbarStyle(.unified(showsTitle: false))
        .defaultSize(width: 1280, height: 840)
        .windowResizability(.contentMinSize)
        .commands { LumenCommands(model: model) }

        Settings {
            SettingsView()
                .environment(model)
        }

        MenuBarExtra {
            MenuBarPanel()
                .environment(model)
        } label: {
            MenuBarIcon(model: model)
        }
        .menuBarExtraStyle(.window)

        #if DEBUG
        // `-LumenDebugMenuPreview YES` shows the menu bar panel in a normal window for UI checks.
        Window("Menu Bar Preview", id: SceneID.menuPreview) {
            MenuBarPanel()
                .environment(model)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        #endif
    }
}

private struct MenuBarIcon: View {
    @Environment(\.openWindow) private var openWindow
    let model: AppModel

    var body: some View {
        // Template glyphs drawn by Tools/make-icon.py to match the app icon: filled while playing.
        Image(model.engine.isAnyPlaying ? "MenuBarIconPlaying" : "MenuBarIcon")
            .accessibilityLabel(Text(verbatim: "Lumen"))
            .onAppear { MainWindow.openWindow = openWindow }
    }
}

enum SceneID {
    static let main = "main"
    static let menuPreview = "menu-preview"
}

struct LumenCommands: Commands {
    let model: AppModel
    private static let helpURL = URL(string: "https://github.com/fancyecho/Lumen#readme")!

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Add Wallpapers…") { model.isImporterPresented = true }
                .keyboardShortcut("o")
        }
        CommandMenu("Go") {
            Button("Back") { model.goBack() }
                .keyboardShortcut("[")
                .disabled(model.router.route == nil)
            Divider()
            ForEach(Array(AppTab.allCases.enumerated()), id: \.element) { index, tab in
                Button(tab.title) {
                    model.router.show(tab)
                    MainWindow.show()
                }
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
            }
        }
        CommandGroup(replacing: .help) {
            // The standard item opens a help book Lumen doesn't have.
            Button("Lumen Help") { NSWorkspace.shared.open(Self.helpURL) }
        }
        CommandMenu("Playback") {
            Button {
                model.engine.toggleUserPause()
            } label: {
                if model.engine.userPaused { Text("Resume All") } else { Text("Pause All") }
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])

            Button("Next in Playlist") { model.playlists.next() }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(model.playlists.active == nil)
        }
    }
}
