import AppKit
import SwiftUI

/// Shows a wallpaper over the whole screen, as it will look.
///
/// Two uses. Setting a wallpaper is what the app is for, yet its own window hid the moment: now the
/// picture grows out of where it was clicked, fills the screen and plays, and the window comes back.
/// And Space tries one on without setting it: hold for a look, or tap to keep it up.
@MainActor
@Observable
final class Showcase {
    fileprivate struct Picture {
        let wallpaper: Wallpaper
        /// In the screen, from the top left.
        var frame: CGRect
        var radius: CGFloat
        var dimming: Double
    }

    fileprivate var picture: Picture?
    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private weak var origin: ArtworkProbe?
    @ObservationIgnored private var originRadius: CGFloat = 0
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var pressed: Date?
    @ObservationIgnored private var leaving: [Task<Void, Never>] = []
    /// What Space shows: the picture under the pointer, else the page's own.
    @ObservationIgnored var hovered: Subject?
    @ObservationIgnored var pageSubject: Subject?

    struct Subject {
        let wallpaper: Wallpaper
        weak var probe: ArtworkProbe?
    }

    private static let grow = Animation.spring(response: 0.5, dampingFraction: 0.9)
    /// Longer than this, Space was held for a look and letting go ends it.
    private static let holdSeconds = 0.35

    var isShowing: Bool { picture != nil }

    // MARK: Setting a wallpaper

    /// Plays the wallpaper that was just set for a moment, then fades back to the window.
    func unveil(_ wallpaper: Wallpaper, from probe: ArtworkProbe?) {
        guard present(wallpaper, from: probe) else { return }
        let showing = generation
        // Scenes take up to a second to start; everything else is moving by the time it is full size.
        let seconds = wallpaper.kind == .scene || wallpaper.kind == .web ? 3.2 : 2.4
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            if showing == generation { fadeOut() }
        }
    }

    // MARK: Trying one on

    func toggle(_ subject: Subject) {
        if isShowing { dismiss() } else { present(subject.wallpaper, from: subject.probe) }
    }

    /// Space went down. `false` when there is nothing to show.
    func press(_ subject: Subject?) -> Bool {
        if isShowing {
            pressed = nil
            dismiss()
            return true
        }
        guard let subject = subject ?? hovered ?? pageSubject else { return false }
        pressed = Date()
        return present(subject.wallpaper, from: subject.probe)
    }

    func release() {
        guard let pressed else { return }
        self.pressed = nil
        if Date().timeIntervalSince(pressed) > Self.holdSeconds { dismiss() }
    }

    /// Back to where the picture came from, or a fade when that place is gone.
    func dismiss() {
        guard isShowing else { return }
        guard let screen = panel?.screen, let target = origin?.screenFrame, !Self.reducesMotion else { return fadeOut() }
        generation += 1
        let closing = generation
        withAnimation(Self.grow, completionCriteria: .logicallyComplete) {
            picture?.frame = Self.local(target, in: screen)
            picture?.radius = originRadius
            picture?.dimming = 0
        } completion: {
            if closing == self.generation { self.close() }
        }
    }

    // MARK: Leaving

    /// The panel sits above every app and stays up on its own, so it has to go when the person
    /// switches to another app or Space; it would cover what they went to see.
    private func watchForLeaving() {
        guard leaving.isEmpty else { return }
        let sources: [(NotificationCenter, Notification.Name)] = [
            (.default, NSApplication.didResignActiveNotification),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.activeSpaceDidChangeNotification),
        ]
        leaving = sources.map { center, name in
            Task { @MainActor [weak self] in
                for await _ in center.notifications(named: name).map({ _ in () }) {
                    guard let self else { return }
                    pressed = nil
                    if isShowing { fadeOut(seconds: 0.15) }
                }
            }
        }
    }

    // MARK: Panel

    @discardableResult
    private func present(_ wallpaper: Wallpaper, from probe: ArtworkProbe?, radius: CGFloat = Theme.Radius.lg) -> Bool {
        // Never over another Space: whoever moved on is looking at something else now.
        guard let window = MainWindow.window, window.isVisible, window.isOnActiveSpace, let screen = window.screen else { return false }
        close()
        watchForLeaving()
        generation += 1
        origin = probe
        originRadius = radius
        let full = CGRect(origin: .zero, size: screen.frame.size)
        let start = Self.reducesMotion ? nil : probe?.screenFrame.map { Self.local($0, in: screen) }
        picture = Picture(wallpaper: wallpaper, frame: start ?? full, radius: start == nil ? 0 : radius, dimming: start == nil ? 1 : 0)

        let panel = ShowcasePanel(screen: screen)
        panel.onClick = { [weak self] in self?.dismiss() }
        let host = NSHostingView(rootView: ShowcaseView(showcase: self).environment(AppModel.shared))
        host.frame = CGRect(origin: .zero, size: screen.frame.size)
        host.sceneBridgingOptions = []
        panel.contentView = host
        panel.alphaValue = start == nil ? 0 : 1
        panel.orderFrontRegardless()
        self.panel = panel

        if start == nil {
            fade(panel, to: 1, seconds: 0.35) {}
        } else {
            let opening = generation
            // On the next turn, so it is first drawn exactly over the picture it grows from.
            Task { @MainActor in
                guard opening == generation else { return }
                withAnimation(Self.grow) {
                    picture?.frame = full
                    picture?.radius = 0
                    picture?.dimming = 1
                }
            }
        }
        return true
    }

    private func fadeOut(seconds: Double = 0.55) {
        guard let panel else { return close() }
        generation += 1
        let closing = generation
        fade(panel, to: 0, seconds: seconds) { [weak self] in
            if let self, closing == self.generation { self.close() }
        }
    }

    private func close() {
        picture = nil
        panel?.orderOut(nil)
        // Takes the live preview, and its decoder or renderer, down with it.
        panel?.contentView = nil
        panel = nil
    }

    private func fade(_ panel: NSPanel, to alpha: CGFloat, seconds: Double, completion: @escaping @MainActor () -> Void) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = seconds
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().alphaValue = alpha
        } completionHandler: {
            MainActor.assumeIsolated(completion)
        }
    }

    private static var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Screen coordinates (from the bottom left) to the panel's (from its top left).
    private static func local(_ frame: CGRect, in screen: NSScreen) -> CGRect {
        CGRect(x: frame.minX - screen.frame.minX, y: screen.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
    }
}

/// Above everything, menu bar included, and never key: the window underneath keeps the keyboard, so
/// letting go of Space is noticed there.
private final class ShowcasePanel: NSPanel {
    var onClick: (() -> Void)?

    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.popUpMenuWindow)))
        collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        appearance = NSAppearance(named: .darkAqua)
        setFrame(screen.frame, display: false)
    }

    override var canBecomeKey: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .rightMouseDown {
            onClick?()
        } else {
            super.sendEvent(event)
        }
    }
}

private struct ShowcaseView: View {
    let showcase: Showcase

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let picture = showcase.picture {
                Color.black.opacity(picture.dimming)
                ZStack {
                    ThumbnailView(wallpaper: picture.wallpaper, resolution: .poster, crop: .desktop)
                    LiveWallpaperPreview(
                        wallpaper: picture.wallpaper,
                        shaderSettings: ShaderRenderSettings(frameRate: 60, pixelBudget: 4_000_000),
                        rendersLive: true, scenePixelBudget: 4_500_000
                    )
                }
                .clipShape(RoundedRectangle(cornerRadius: picture.radius, style: .continuous))
                .frame(width: picture.frame.width, height: picture.frame.height)
                .offset(x: picture.frame.minX, y: picture.frame.minY)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// Shows a wallpaper full screen without setting it; what Space does, for the pointer.
struct LookButton: View {
    @Environment(AppModel.self) private var model
    let wallpaper: Wallpaper
    weak var probe: ArtworkProbe?

    var body: some View {
        Button { model.showcase.toggle(.init(wallpaper: wallpaper, probe: probe ?? model.flight.hero)) } label: {
            Image(systemName: "eye")
        }
        .buttonStyle(.lumenIcon)
        .help("Look at it full screen (Space; hold for a quick look)")
        .accessibilityLabel(Text("Look at it full screen"))
    }
}
