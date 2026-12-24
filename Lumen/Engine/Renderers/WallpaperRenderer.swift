import AppKit

/// Something that can fill a desktop window: a looping video or a live shader.
@MainActor
protocol WallpaperRenderer: AnyObject {
    var view: NSView { get }
    /// Playback should run only while active; inactive renderers keep their last frame.
    func setActive(_ active: Bool)
    /// `eased` lets motion glide to a stop or pick up speed, for changes somebody is watching.
    func setActive(_ active: Bool, eased: Bool)
    /// Called once the first frame is on screen, so swaps never flash black.
    func whenReady(_ handler: @escaping @MainActor () -> Void)
    /// Moves/zooms the content live, without rebuilding the renderer.
    func setFraming(_ framing: WallpaperFraming)
    func tearDown()
}

extension WallpaperRenderer {
    func setActive(_ active: Bool, eased: Bool) { setActive(active) }
}

/// A renderer that can hand over the frame it is showing, placed as on the desktop.
@MainActor
protocol FrameCapturingRenderer: AnyObject {
    /// `nil` until the wallpaper has drawn something.
    func captureFrame(pixelSize: CGSize) async -> CGImage?
}
