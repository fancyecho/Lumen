import AppKit
import SwiftUI

/// Where a picture is in the window, asked for when it matters instead of tracked while scrolling.
@MainActor
final class ArtworkProbe {
    fileprivate(set) weak var view: NSView?
    fileprivate var onLayout: (() -> Void)?

    /// In the window's content, from the top left; `nil` when the picture isn't on screen.
    var frame: CGRect? {
        guard let view, let content = view.window?.contentView, !view.bounds.isEmpty else { return nil }
        var frame = view.convert(view.bounds, to: content)
        if !content.isFlipped { frame.origin.y = content.bounds.height - frame.maxY }
        return frame.intersects(content.bounds) ? frame : nil
    }
}

extension ArtworkProbe {
    /// On the screen, from the bottom left, as windows are placed.
    var screenFrame: CGRect? {
        guard frame != nil, let view, let window = view.window else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }
}

private struct ArtworkProbeView: NSViewRepresentable {
    let probe: ArtworkProbe

    func makeNSView(context: Context) -> NSView {
        let view = ProbeView()
        view.probe = probe
        probe.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class ProbeView: NSView {
        weak var probe: ArtworkProbe?

        override func layout() {
            super.layout()
            probe?.onLayout?()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// Carries a picture from where it was clicked to its place on the detail page, and back.
///
/// The picture itself travels, drawn above both pages while they cross-fade; the two places it
/// belongs to stay empty until it lands. Going back starts from wherever it is at that moment, so
/// changing one's mind halfway is one continuous move.
@MainActor
@Observable
final class ArtworkFlight {
    struct Picture {
        let wallpaper: Wallpaper
        var frame: CGRect
        var radius: CGFloat
    }

    private struct Origin {
        let probe: ArtworkProbe
        let wallpaper: Wallpaper
        let radius: CGFloat
    }

    private(set) var picture: Picture?
    private(set) var isHeroHidden = false
    private var hiddenProbe: ArtworkProbe?

    @ObservationIgnored private var origin: Origin?
    @ObservationIgnored private(set) weak var hero: ArtworkProbe?
    @ObservationIgnored private var awaitsHero = false
    @ObservationIgnored private var generation = 0

    private static let spring = Animation.spring(response: 0.42, dampingFraction: 0.86)

    func hides(_ probe: ArtworkProbe) -> Bool { hiddenProbe === probe }

    /// Call right before opening the page. Without a probe on screen the pages just cross-fade.
    func depart(_ wallpaper: Wallpaper, from probe: ArtworkProbe, radius: CGFloat) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let frame = probe.frame else {
            land()
            origin = nil
            return
        }
        generation += 1
        origin = Origin(probe: probe, wallpaper: wallpaper, radius: radius)
        picture = Picture(wallpaper: wallpaper, frame: frame, radius: radius)
        hiddenProbe = probe
        isHeroHidden = true
        awaitsHero = true
        // A page without a hero (a deleted wallpaper) must not keep the picture in the air.
        let flight = generation
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            if flight == generation, awaitsHero { land() }
        }
    }

    /// The detail page's picture has its place.
    fileprivate func heroLaidOut(_ probe: ArtworkProbe, radius: CGFloat) {
        hero = probe
        guard awaitsHero, let frame = probe.frame else { return }
        awaitsHero = false
        fly(to: frame, radius: radius)
    }

    /// Call right before going back.
    func comeBack() {
        guard let origin, let target = origin.probe.frame, let start = picture?.frame ?? hero?.frame else {
            land()
            origin = nil
            return
        }
        self.origin = nil
        awaitsHero = false
        generation += 1
        if picture == nil { picture = Picture(wallpaper: origin.wallpaper, frame: start, radius: Theme.Radius.xxl) }
        hiddenProbe = origin.probe
        isHeroHidden = true
        fly(to: target, radius: origin.radius)
    }

    private func fly(to frame: CGRect, radius: CGFloat) {
        let flight = generation
        // On the next turn, so the picture is first drawn where it starts.
        Task { @MainActor in
            guard flight == generation else { return }
            withAnimation(Self.spring, completionCriteria: .logicallyComplete) {
                picture?.frame = frame
                picture?.radius = radius
            } completion: {
                if flight == self.generation { self.land() }
            }
        }
    }

    private func land() {
        // The place underneath shows first; the travelling copy then fades off it.
        hiddenProbe = nil
        isHeroHidden = false
        awaitsHero = false
        withAnimation(.easeOut(duration: 0.18)) { picture = nil }
    }
}

/// Draws the travelling picture. Sits above the pages and below the window's bars.
struct ArtworkFlightLayer: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        GeometryReader { proxy in
            if let picture = model.flight.picture {
                let shape = RoundedRectangle(cornerRadius: picture.radius, style: .continuous)
                let origin = proxy.frame(in: .global).origin
                ThumbnailView(wallpaper: picture.wallpaper, resolution: .poster, crop: .desktop)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(Theme.Surface.scrimStroke, lineWidth: 1))
                    .shadow(color: .black.opacity(0.5), radius: 30, y: 16)
                    .frame(width: picture.frame.width, height: picture.frame.height)
                    .offset(x: picture.frame.minX - origin.x, y: picture.frame.minY - origin.y)
                    .transition(.asymmetric(insertion: .identity, removal: .opacity))
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct ArtworkOriginModifier: ViewModifier {
    @Environment(AppModel.self) private var model
    let probe: ArtworkProbe

    func body(content: Content) -> some View {
        content
            .opacity(model.flight.hides(probe) ? 0 : 1)
            .background { ArtworkProbeView(probe: probe) }
    }
}

private struct ArtworkHeroModifier: ViewModifier {
    @Environment(AppModel.self) private var model
    @State private var probe = ArtworkProbe()
    let wallpaper: Wallpaper
    let radius: CGFloat

    func body(content: Content) -> some View {
        content
            .opacity(model.flight.isHeroHidden ? 0 : 1)
            .background { ArtworkProbeView(probe: probe) }
            .onAppear {
                probe.onLayout = { [weak probe, flight = model.flight, radius] in
                    guard let probe else { return }
                    // After the whole window has been laid out, not halfway through it.
                    Task { @MainActor in flight.heroLaidOut(probe, radius: radius) }
                }
            }
            .onChange(of: wallpaper, initial: true) {
                model.showcase.pageSubject = .init(wallpaper: wallpaper, probe: probe)
            }
            .onDisappear {
                if model.showcase.pageSubject?.probe === probe { model.showcase.pageSubject = nil }
            }
    }
}

extension View {
    /// A picture a detail page can grow out of. Pass the same probe to `AppModel.open`.
    func artworkOrigin(_ probe: ArtworkProbe) -> some View { modifier(ArtworkOriginModifier(probe: probe)) }

    /// The picture on a detail page.
    func artworkHero(_ wallpaper: Wallpaper, radius: CGFloat = Theme.Radius.xxl) -> some View {
        modifier(ArtworkHeroModifier(wallpaper: wallpaper, radius: radius))
    }
}

extension AppModel {
    /// Opens a wallpaper's page: Studio for shaders, details for everything else.
    func open(_ wallpaper: Wallpaper, from probe: ArtworkProbe? = nil, radius: CGFloat = Theme.Radius.lg) {
        if let probe { flight.depart(wallpaper, from: probe, radius: radius) }
        router.open(wallpaper.kind == .shader ? .studio(wallpaper.id) : .wallpaper(wallpaper.id))
    }

    func goBack() {
        guard router.route != nil else { return }
        flight.comeBack()
        router.back()
    }
}
