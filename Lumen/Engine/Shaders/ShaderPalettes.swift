import Foundation

/// Hand-picked palettes for Studio's Shuffle, each from a deep ground through two related tones to a
/// light one. Random hues at fixed saturation gave mostly mud and neon.
enum ShaderPalettes {
    static let all: [[UInt32]] = [
        [0x160A12, 0xB5354A, 0xF6A95C, 0xFFE3B8], // ember
        [0x07131F, 0x1F5F7A, 0x7FC8D1, 0xEAF6F2], // glacier
        [0x0B120D, 0x2F5D46, 0x9DB86B, 0xEFE8C4], // moss
        [0x0E1022, 0x4A3F8C, 0xC86B98, 0xF6B89B], // dusk
        [0x0A0A0D, 0x2B3350, 0xB58B4C, 0xF3E3C0], // ink and gold
        [0x120A1C, 0x6B2F8A, 0xD773B5, 0xF9D3DE], // orchid
        [0x041418, 0x0F6E6C, 0x48C5A5, 0xD9F7D8], // lagoon
        [0x140D0A, 0x7C3F2C, 0xD08A5E, 0xF2D9BE], // clay
        [0x060714, 0x243BCB, 0x8A5BFF, 0x7FE7F2], // midnight
        [0x1A0E13, 0x9E4A5E, 0xE9A6A1, 0xFBE9DD], // rosewater
        [0x0B0F14, 0x34506B, 0x8FA6B8, 0xE6E2D8], // storm
        [0x06121A, 0x125A73, 0x23A590, 0xF0C75E], // peacock
        [0x130610, 0x6E1B45, 0xC7485E, 0xF7B267], // plum wine
    ]
}

/// Deals every palette once before any comes round again.
struct PaletteDeck {
    private var remaining: [Int] = []
    private var last: Int?

    mutating func next() -> [UInt32] {
        if remaining.isEmpty {
            remaining = Array(ShaderPalettes.all.indices).shuffled()
            // The new round must not open with the palette that closed the old one.
            if remaining.last == last { remaining.swapAt(0, remaining.count - 1) }
        }
        let index = remaining.removeLast()
        last = index
        return ShaderPalettes.all[index]
    }
}
