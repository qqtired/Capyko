import Accelerate
import Foundation
import ImageIO
import QuickLookThumbnailing

/// Bound decoded pixel storage independently of full-resolution clipboard payloads.
final class CardArtwork {
    struct Key: Hashable {
        let id: UUID
        let revision: Int
        let kind: ClipType
        let pixels: Int
        let fetchLinks: Bool

        init(card: Card, pixels: Int, fetchLinks: Bool) {
            id = card.id
            revision = card.revision
            kind = card.kind
            self.pixels = pixels
            self.fetchLinks = fetchLinks && card.kind == .link
        }
    }

    let key: Key
    let image: CGImage?
    let backdrop: CGImage?
    let title: String?
    let created = Date()

    private init(key: Key, image: CGImage?, backdrop: CGImage? = nil, title: String? = nil) {
        self.key = key
        self.image = image
        self.backdrop = backdrop
        self.title = title
    }

    private static let cache: NSCache<NSUUID, CardArtwork> = {
        let cache = NSCache<NSUUID, CardArtwork>()
        cache.totalCostLimit = 32 * 1024 * 1024
        cache.countLimit = 160
        return cache
    }()

    @MainActor static func forget(_ ids: Set<UUID>) {
        for id in ids { cache.removeObject(forKey: id as NSUUID) }
    }

    @MainActor static func resolve(_ key: Key, protected: Bool = false,
                                   load: () async throws -> ClipContent) async -> CardArtwork? {
        // A protected thumbnail belongs only to its visible view. Never look up
        // this ID in the shared cache, request link metadata or invoke Quick Look.
        if protected {
            guard key.kind == .image, let bytes = try? await load().png,
                  let image = await thumbnail(bytes, pixels: key.pixels), !Task.isCancelled else { return nil }
            return CardArtwork(key: key, image: image, backdrop: await softBackdrop(for: image))
        }
        guard key.kind != .link || key.fetchLinks else { return nil }
        if let hit = cache.object(forKey: key.id as NSUUID), hit.key == key,
           key.kind != .link || -hit.created.timeIntervalSinceNow < (hit.title == nil && hit.image == nil ? 60 : 900) {
            return hit
        }
        guard let clip = try? await load(), !Task.isCancelled, clip.kind == key.kind else { return nil }
        let result: CardArtwork
        switch key.kind {
        case .image:
            guard let data = clip.png, let image = await thumbnail(data, pixels: key.pixels) else { return nil }
            let backdrop = await softBackdrop(for: image)
            result = CardArtwork(key: key, image: image, backdrop: backdrop)
        case .files:
            // File references can change without changing the clip. Let Quick Look manage freshness.
            guard let path = clip.paths.first else { return nil }
            let size = CGFloat(key.pixels) * 0.55
            let request = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path),
                size: CGSize(width: size, height: size), scale: 1, representationTypes: .all)
            let preview = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
            return CardArtwork(key: key, image: preview?.cgImage)
        case .link:
            guard let url = CardLinkPreview.allowedURL(clip.text) else { return nil }
            let metadata = await CardLinkPreview.fetch(url, pixels: key.pixels)
            result = CardArtwork(key: key, image: metadata.image, title: metadata.title)
        default: return nil
        }
        guard !Task.isCancelled else { return nil }
        let cost = result.image.map { $0.bytesPerRow * $0.height } ?? 1
        let backdropCost = result.backdrop.map { $0.bytesPerRow * $0.height } ?? 0
        cache.setObject(result, forKey: key.id as NSUUID, cost: cost + backdropCost)
        return result
    }

    // Downsample the decoded thumbnail once, keeping its edge colors. The
    // 4 KiB result scales with the card without any per-frame blur passes.
    static func softBackdrop(for image: CGImage) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        if image.width == image.height {
            switch image.alphaInfo {
            case .none, .noneSkipFirst, .noneSkipLast: return nil
            default: break
            }
        }
        let side = 32, stride = side * 4
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        func bitmap() -> CGContext? {
            CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: stride,
                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }
        guard let src = bitmap(), let dst = bitmap() else { return nil }
        src.interpolationQuality = .high
        src.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        let length = vImagePixelCount(side)
        var input = vImage_Buffer(data: src.data, height: length, width: length, rowBytes: stride)
        var output = vImage_Buffer(data: dst.data, height: length, width: length, rowBytes: stride)
        let flags = vImage_Flags(kvImageEdgeExtend | kvImageDoNotTile)
        let result = withExtendedLifetime(src) {
            vImageTentConvolve_ARGB8888(&input, &output, nil, 0, 0, 19, 19, nil, flags)
        }
        return result == kvImageNoError ? dst.makeImage() : nil
    }

    static func thumbnail(_ data: Data, pixels: Int) async -> CGImage? {
        guard !Task.isCancelled, pixels > 0,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
