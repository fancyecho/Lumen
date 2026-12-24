import AppKit
import Foundation
import SwiftUI

enum WallpaperKind: String, Codable, Hashable {
    case video
    case shader
    /// An HTML page: a Wallpaper Engine web project, a folder with `index.html`, or a URL.
    case web
    /// A Wallpaper Engine scene, drawn by Lumen's Metal scene renderer.
    case scene
    /// Drawn by renderer code built into Lumen (see `NativeWallpaper`); its package holds the
    /// person's own resources, such as Code Sea's portrait.
    case native

    /// Kinds that are drawn live by Lumen rather than decoded from a file.
    var isRendered: Bool { self != .video }
}

struct Wallpaper: Identifiable, Codable, Hashable {
    var id: UUID
    /// Native wallpapers are written to disk as `web` with a `native` package source. A build
    /// without native support then decodes the library instead of failing on an unknown kind
    /// (which leaves it empty and lets the next save erase it), and keeps the marker when it saves.
    private var storedKind: WallpaperKind
    var title: String
    var category: String
    var author: String
    var addedAt: Date
    var isFavorite: Bool = false
    var video: VideoAsset?
    var shader: ShaderConfig?
    /// Web pages, Wallpaper Engine projects and native wallpapers' resources.
    var package: PackageAsset?
    /// Position and zoom on the display; nil means centred.
    var framing: WallpaperFraming?

    var kind: WallpaperKind {
        storedKind == .web && package?.source == NativeWallpaper.packageSource ? .native : storedKind
    }

    var isBuiltin: Bool { BuiltinShaders.ids.contains(id) }
    var resolvedFraming: WallpaperFraming { framing ?? .centered }

    init(id: UUID, kind: WallpaperKind, title: String, category: String, author: String, addedAt: Date,
         isFavorite: Bool = false, video: VideoAsset? = nil, shader: ShaderConfig? = nil,
         package: PackageAsset? = nil, framing: WallpaperFraming? = nil) {
        self.id = id
        storedKind = kind == .native ? .web : kind
        self.title = title
        self.category = category
        self.author = author
        self.addedAt = addedAt
        self.isFavorite = isFavorite
        self.video = video
        self.shader = shader
        self.package = package
        self.framing = framing
    }

    private enum CodingKeys: String, CodingKey {
        case id, storedKind = "kind", title, category, author, addedAt, isFavorite, video, shader, package, framing
    }
}

struct VideoAsset: Codable, Hashable {
    var fileName: String
    var originalName: String
    var width: Int
    var height: Int
    var duration: Double
    var frameRate: Double
    var codec: String
    var fileSize: Int64
    var isHDR: Bool
    var hasAudio: Bool
    var optimized: OptimizedVideo?
    /// Set when an optimised copy came out no smaller than the source, so it isn't offered again.
    var optimizationDeclined: Bool?

    /// Whether a picture of `size` shows the whole frame, rather than a crop of another shape.
    func hasShape(of size: CGSize) -> Bool {
        guard width > 0, height > 0, size.width > 0, size.height > 0 else { return false }
        let ratio = (Double(width) / Double(height)) / (size.width / size.height)
        return abs(ratio - 1) < 0.1
    }
}

/// A folder of files (or a web address) that makes up a web or scene wallpaper.
struct PackageAsset: Codable, Hashable {
    /// Subfolder of the item folder that holds the project's files.
    var folder: String = "content"
    /// The file to open, relative to `folder` (`index.html`, `scene.json`).
    var entry: String
    /// A web page shown directly instead of a local folder.
    var remoteURL: String?
    var workshopID: String?
    /// Where it was imported from (`steam`, `wallpapermachine`, `folder`, `web`).
    var source: String?
    var tags: [String] = []
    var contentRating: String?
    var properties: [WEProperty] = []
    /// Values the person changed; everything else uses the property's default.
    var values: [String: PropertyValue] = [:]
    var byteCount: Int64 = 0
    /// Preview image or GIF, relative to `folder`.
    var preview: String?
    /// Canvas size the author designed a scene for.
    var width: Int?
    var height: Int?
    var supportsAudio: Bool = false

    /// Every property's effective value.
    var resolvedValues: [String: PropertyValue] {
        var result: [String: PropertyValue] = [:]
        for property in properties { result[property.id] = values[property.id] ?? property.defaultValue }
        return result
    }
}

struct OptimizedVideo: Codable, Hashable {
    var fileName: String
    var width: Int
    var height: Int
    var fileSize: Int64
}

struct ShaderConfig: Codable, Hashable {
    var presetKey: String?
    var customSource: String?
    var params: ShaderParams

    var resolvedSource: String? {
        customSource ?? presetKey.flatMap { BuiltinShaders.preset(key: $0)?.source }
    }

    /// Smooth presets render at a lower internal resolution without visible loss.
    var detail: Double {
        presetKey.flatMap { BuiltinShaders.preset(key: $0)?.detail } ?? 1
    }

    static let defaultCoverTime = 20.0

    /// Where stills are taken and rendering starts, in shader seconds (already multiplied by speed).
    var coverTime: Double {
        presetKey.flatMap { BuiltinShaders.preset(key: $0)?.coverTime } ?? Self.defaultCoverTime
    }
}

struct ShaderParams: Codable, Hashable {
    var speed: Double = 1
    var intensity: Double = 1
    var scale: Double = 1
    var colors: [RGBAColor]
}

struct RGBAColor: Codable, Hashable {
    var red: Double
    var green: Double
    var blue: Double

    init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    init(hex: UInt32) {
        red = Double((hex >> 16) & 0xFF) / 255
        green = Double((hex >> 8) & 0xFF) / 255
        blue = Double(hex & 0xFF) / 255
    }

    init(_ color: Color) {
        let resolved = NSColor(color).usingColorSpace(.sRGB) ?? .black
        red = Double(resolved.redComponent)
        green = Double(resolved.greenComponent)
        blue = Double(resolved.blueComponent)
    }

    var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: 1) }
    var vector: SIMD4<Float> { SIMD4(Float(red), Float(green), Float(blue), 1) }
}

struct Playlist: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var wallpaperIDs: [UUID] = []
    var intervalMinutes: Int = 30
    var shuffle: Bool = false
    var createdAt = Date()
}

enum DisplayTarget: Hashable {
    case allDisplays
    case display(String)
}

enum WallpaperCategories {
    static let all = ["Abstract", "Anime", "City", "Games", "Minimal", "Nature", "Space", "Sci-Fi", "Other"]

    /// Categories are stored as English keys; this is what the UI shows.
    static func displayName(_ key: String) -> String {
        switch key {
        case "Abstract": String(localized: "Abstract")
        case "Anime": String(localized: "Anime")
        case "City": String(localized: "City")
        case "Games": String(localized: "Games")
        case "Minimal": String(localized: "Minimal")
        case "Nature": String(localized: "Nature")
        case "Space": String(localized: "Space")
        case "Sci-Fi": String(localized: "Sci-Fi")
        case "Other": String(localized: "Other")
        default: key
        }
    }
}

extension ShaderUniforms {
    init(params: ShaderParams) {
        self.init()
        apply(params)
    }

    mutating func apply(_ params: ShaderParams) {
        speed = Float(params.speed)
        intensity = Float(params.intensity)
        scale = Float(params.scale)
        let padded = params.colors + Array(repeating: RGBAColor(hex: 0), count: max(0, 4 - params.colors.count))
        color0 = padded[0].vector
        color1 = padded[1].vector
        color2 = padded[2].vector
        color3 = padded[3].vector
    }
}
