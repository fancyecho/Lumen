import Foundation

/// How fast a wallpaper's own time runs, from still to full speed. Pausing lets it glide to a stop
/// and resuming picks it up again; a drawn scene that freezes mid-movement looks like a fault.
struct MotionEase {
    static let duration = 0.7

    private var level = 0.0
    private var target = 0.0

    /// Still moving although the wallpaper has been told to stop.
    var isCoasting: Bool { target == 0 && level > 0 }

    mutating func set(running: Bool, eased: Bool) {
        target = running ? 1 : 0
        if !eased { level = target }
    }

    /// Moves `seconds` of real time on and returns how much of it the wallpaper gets.
    mutating func advance(by seconds: Double) -> Double {
        let before = level
        let step = seconds / Self.duration
        level = target > level ? min(target, level + step) : max(target, level - step)
        return seconds * (Self.curve(before) + Self.curve(level)) / 2
    }

    private static func curve(_ x: Double) -> Double { x * x * (3 - 2 * x) }
}
