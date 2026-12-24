import SwiftUI

/// The window background: the room takes on the colour of the active (or inspected) wallpaper.
///
/// The image is `ThumbnailCache.atmosphere` in its `.room` style: blurred, brightness-normalised so
/// it can sit at full strength without washing out text, and already shaded at the edges and behind
/// the toolbar and the Now Playing bar. One static bitmap: no per-frame work while the window is
/// open, and nothing drawn over it that could bring back steps in the gradient.
struct AmbientBackdrop: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var focus: Wallpaper?
    @State private var image: NSImage?
    /// What the new image fades in over, so the room never dips to black between two colours.
    @State private var previous: NSImage?

    private var source: Wallpaper? {
        if let focus { return focus }
        if let id = model.engine.primaryDisplay?.wallpaperID, let wallpaper = model.library.wallpaper(id: id) {
            return wallpaper
        }
        if let id = model.engine.displays.lazy.compactMap(\.wallpaperID).first, let wallpaper = model.library.wallpaper(id: id) {
            return wallpaper
        }
        // No displays yet means the engine is still starting, not that nothing is set.
        return model.engine.displays.isEmpty ? nil : model.library.builtins.first
    }

    var body: some View {
        ZStack {
            Theme.Surface.canvas
            if let previous { room(previous) }
            if let image {
                room(image)
                    .id(ObjectIdentifier(image))
                    .transition(.asymmetric(insertion: .opacity, removal: .identity))
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .task(id: source.map { ThumbnailCache.shared.cacheKey(for: $0) }) {
            guard let source else { return }
            let loaded = await ThumbnailCache.shared.atmosphere(for: source, library: model.library, style: .room)
            // The wallpaper may have changed while this was being painted; the newer one wins.
            guard !Task.isCancelled else { return }
            guard let loaded, loaded !== image else { return }
            withAnimation(reduceMotion ? nil : Theme.Motion.backdrop) {
                previous = image
                image = loaded
            }
        }
    }

    private func room(_ image: NSImage) -> some View {
        // Stretched, not cropped: it is only colour, and the shading belongs to the window's edges.
        Image(nsImage: image).resizable().interpolation(.high)
    }
}
