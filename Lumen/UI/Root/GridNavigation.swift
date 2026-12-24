import CoreGraphics

/// What the keyboard can do on a page of pictures.
enum PageKey {
    case up, down, left, right
    case open
    case set
    /// Space, going down and coming up: tap to keep a full-screen look, hold for a quick one.
    case lookDown, lookUp
    case cancel
}

/// Where an arrow key leads in a grid.
enum GridNavigation {
    /// Moves by one picture or one row. Starts at the first picture; stops at the edges.
    static func index(after index: Int?, key: PageKey, count: Int, columns: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let index else { return 0 }
        switch key {
        case .left: return max(0, index - 1)
        case .right: return min(count - 1, index + 1)
        case .up: return index >= columns ? index - columns : index
        // From the last full row into a shorter one: its last picture, not a dead end.
        case .down: return index / columns < (count - 1) / columns ? min(count - 1, index + columns) : index
        default: return index
        }
    }

    /// Columns an adaptive grid makes of a width.
    static func columns(in width: CGFloat, minimum: CGFloat, spacing: CGFloat) -> Int {
        max(1, Int((width + spacing) / (minimum + spacing)))
    }
}
