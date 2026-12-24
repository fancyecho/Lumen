import CoreGraphics
import Foundation

/// Finishes a blurred, toned picture into a backdrop without visible steps.
///
/// These backdrops are very dark, so eight bits leave only a few dozen levels for a gradient as
/// wide as the window. Rounding a tiny blurred image and enlarging it turned those levels into
/// blocks, and every gradient drawn over it added its own. Here everything — the picture, the
/// vignette and the shading behind the toolbar and the Now Playing bar — is worked out in floating
/// point at once, and a trace of noise decides each rounding.
enum BackdropPainter {
    enum Style {
        /// The window: vignette, and calm ground at the top and bottom edges.
        case room
        /// Just the colour, for surfaces that shade it themselves.
        case plain
    }

    /// `pixels` are RGBA floats, already sRGB-encoded, row by row from the top.
    static func finish(_ pixels: [Float], width: Int, height: Int, style: Style) -> CGImage? {
        guard width > 0, height > 0, pixels.count >= width * height * 4 else { return nil }
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        var noise = Noise()
        pixels.withUnsafeBufferPointer { source in
            bytes.withUnsafeMutableBufferPointer { target in
                for row in 0..<height {
                    let y = (Float(row) + 0.5) / Float(height)
                    for column in 0..<width {
                        let light = style == .room ? roomLight(x: (Float(column) + 0.5) / Float(width), y: y) : 1
                        let index = (row * width + column) * 4
                        for channel in 0..<3 {
                            let value = source[index + channel] * light * 255 + noise.next() + 0.5
                            target[index + channel] = UInt8(min(255, max(0, value)))
                        }
                    }
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// How much of the light is left at a point of the window (unit coordinates from the top left).
    static func roomLight(x: Float, y: Float) -> Float {
        let dx = (x - 0.5) * 1.28, dy = (y - 0.38) * 0.84
        let vignette = 0.32 * ease((dx * dx + dy * dy).squareRoot(), from: 0.12, to: 1.1)
        let top = 0.34 * (1 - ease(y, from: 0, to: 0.22))
        let bottom = 0.38 * ease(y, from: 0.62, to: 1)
        return (1 - vignette) * (1 - top) * (1 - bottom)
    }

    /// Smootherstep: starts and stops without a corner. A straight ramp's corner shows as a crease
    /// across the whole window.
    private static func ease(_ value: Float, from low: Float, to high: Float) -> Float {
        let t = min(1, max(0, (value - low) / (high - low)))
        return t * t * t * (t * (t * 6 - 15) + 10)
    }

    /// Triangular noise of a level or so either way. Repeatable, so a wallpaper's room never changes.
    private struct Noise {
        private var state: UInt32 = 0x9E37_79B9

        private mutating func uniform() -> Float {
            state ^= state << 13
            state ^= state >> 17
            state ^= state << 5
            return Float(state) / Float(UInt32.max)
        }

        mutating func next() -> Float { (uniform() - uniform()) * 1.4 }
    }
}
