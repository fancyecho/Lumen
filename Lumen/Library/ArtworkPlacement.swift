import CoreGraphics
import Foundation
import Vision

/// Where artwork sits inside a frame of another shape.
enum ArtworkPlacement {
    /// Fills `frame` with an image of `size`, keeping `focus` (unit coordinates, top-left origin)
    /// as close to the middle as the image's edges allow. Top-left origin, relative to the frame.
    static func fill(_ size: CGSize, in frame: CGSize, focus: CGPoint) -> CGRect {
        guard size.width > 0, size.height > 0, frame.width > 0, frame.height > 0 else {
            return CGRect(origin: .zero, size: frame)
        }
        let scale = max(frame.width / size.width, frame.height / size.height)
        let width = size.width * scale, height = size.height * scale
        // Never past an edge: that would leave a gap.
        let x = min(0, max(frame.width - width, frame.width / 2 - focus.x * width))
        let y = min(0, max(frame.height - height, frame.height / 2 - focus.y * height))
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

/// Finds what a picture is of, so a crop doesn't cut it off.
enum ArtworkFocus {
    /// Slightly above the middle, where portraits and landscapes alike keep their subject.
    static let fallback = CGPoint(x: 0.5, y: 0.42)

    /// `find(in:)` blocks its thread on work Vision schedules elsewhere. On Swift's shared thread
    /// pool a dozen thumbnails loading at once took every thread and waited for each other forever,
    /// so they line up here instead.
    private static let queue = DispatchQueue(label: "app.lumen.artwork-focus", qos: .userInitiated)

    /// What to keep when `image` is cropped to a card. Pictures already about that shape lose next
    /// to nothing, so they aren't analysed.
    static func forCard(_ image: CGImage) async -> CGPoint {
        let ratio = Double(image.width) / Double(max(image.height, 1)) / (16.0 / 9.0)
        if abs(ratio - 1) < 0.15 { return CGPoint(x: 0.5, y: 0.5) }
        return await subject(of: image)
    }

    static func subject(of image: CGImage) async -> CGPoint {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: find(in: image)) }
        }
    }

    /// About 10 ms on the Neural Engine, half a second the first time. Blocks; see `queue`.
    ///
    /// Vision's face detector was trained on photographs and misses most illustrated faces, so
    /// where people's eyes go (attention saliency) decides when it finds none.
    static func find(in image: CGImage) -> CGPoint {
        let faces = VNDetectFaceRectanglesRequest()
        let attention = VNGenerateAttentionBasedSaliencyImageRequest()
        guard (try? VNImageRequestHandler(cgImage: image).perform([faces, attention])) != nil else { return fallback }
        // Vision's origin is bottom-left.
        if let face = faces.results?.filter({ $0.confidence > 0.6 && $0.boundingBox.height > 0.05 })
            .max(by: { $0.boundingBox.height < $1.boundingBox.height }) {
            return CGPoint(x: face.boundingBox.midX, y: 1 - face.boundingBox.midY)
        }
        return attention.results?.first.flatMap { heatCentre(of: $0.pixelBuffer) } ?? fallback
    }

    /// Weighted centre of the hottest half of a saliency map.
    private static func heatCentre(of map: CVPixelBuffer) -> CGPoint? {
        guard CVPixelBufferGetPixelFormatType(map) == kCVPixelFormatType_OneComponent32Float else { return nil }
        CVPixelBufferLockBaseAddress(map, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(map) else { return nil }
        let width = CVPixelBufferGetWidth(map), height = CVPixelBufferGetHeight(map), stride = CVPixelBufferGetBytesPerRow(map)
        var peak: Float = 0
        for y in 0..<height {
            let row = (base + y * stride).assumingMemoryBound(to: Float.self)
            for x in 0..<width { peak = max(peak, row[x]) }
        }
        guard peak > 0 else { return nil }
        var total = 0.0, sumX = 0.0, sumY = 0.0
        for y in 0..<height {
            let row = (base + y * stride).assumingMemoryBound(to: Float.self)
            for x in 0..<width where row[x] > peak * 0.5 {
                let weight = Double(row[x])
                total += weight
                sumX += weight * (Double(x) + 0.5)
                sumY += weight * (Double(y) + 0.5)
            }
        }
        return CGPoint(x: sumX / total / Double(width), y: sumY / total / Double(height))
    }
}
