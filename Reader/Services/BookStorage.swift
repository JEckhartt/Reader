import Foundation
import UIKit
import ImageIO

enum BookStorage {
    static var booksDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Books", isDirectory: true)
        if !FileManager.default.fileExists(atPath: base.path) {
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        }
        return base
    }

    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static func prepare() {
        _ = booksDirectory
    }

    static func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func size(of url: URL) -> Int64 {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            return Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        var total: Int64 = 0
        if let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let f as URL in e {
                total += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        }
        return total
    }

    static func saveCover(_ image: UIImage, to url: URL) -> Bool {
        let maxH: CGFloat = 900
        var img = image
        if image.size.height > maxH {
            let scale = maxH / image.size.height
            let size = CGSize(width: max(1, image.size.width * scale), height: maxH)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            img = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: size))
            }
        }
        guard let data = img.jpegData(compressionQuality: 0.85) else { return false }
        return (try? data.write(to: url)) != nil
    }
}

final class CoverCache: @unchecked Sendable {
    static let shared = CoverCache()
    private let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.totalCostLimit = 120 * 1024 * 1024
        return c
    }()

    /// Already decoded, or nil. Cheap: safe to call while drawing.
    func cached(at url: URL) -> UIImage? {
        cache.object(forKey: url.path as NSString)
    }

    /// Loads, shrinks and decodes the cover (at most 720 px tall), then caches it.
    func image(at url: URL) -> UIImage? {
        let key = url.path as NSString
        if let img = cache.object(forKey: key) { return img }
        let opts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithURL(url as CFURL, opts) else { return nil }
        let thumb: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 720,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumb as CFDictionary) else { return nil }
        let img = UIImage(cgImage: cg)
        cache.setObject(img, forKey: key, cost: cg.bytesPerRow * cg.height)
        return img
    }

    /// Same as image(at:), off the main thread.
    func load(_ url: URL) async -> UIImage? {
        if let img = cached(at: url) { return img }
        return await Task.detached(priority: .userInitiated) { CoverCache.shared.image(at: url) }.value
    }

    func remove(_ url: URL) {
        cache.removeObject(forKey: url.path as NSString)
    }
}

/// Bumped when covers change on disk so cover views reload.
@MainActor
final class CoverVersion: ObservableObject {
    static let shared = CoverVersion()
    @Published var value = 0
}
