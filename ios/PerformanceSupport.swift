import Foundation
import ImageIO
import UniformTypeIdentifiers

final class YoriLockedCache<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var storage: [String: Value] = [:]
    private var order: [String] = []

    init(limit: Int = 512) {
        self.limit = max(1, limit)
    }

    func value(for key: String, create: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        if let value = storage[key] {
            if let idx = order.firstIndex(of: key) {
                order.remove(at: idx)
            }
            order.append(key)
            return value
        }
        let value = create()
        storage[key] = value
        order.append(key)
        while order.count > limit {
            let evicted = order.removeFirst()
            storage.removeValue(forKey: evicted)
        }
        return value
    }

    func removeAll() {
        lock.lock()
        storage.removeAll(keepingCapacity: false)
        order.removeAll(keepingCapacity: false)
        lock.unlock()
    }
}

enum YoriAsyncImageProcessor {
    struct Output: Sendable {
        let cleanedData: Data
        let previewData: Data
        let metadataGroups: [String]
    }

    static func process(_ data: Data, maxPreviewPixel: Int = 1_600) -> Output? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }

        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let pixelWidth = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let pixelHeight = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let fullMaxPixel = max(pixelWidth, pixelHeight)

        let orientedFull: CGImage?
        if fullMaxPixel > 0 {
            orientedFull = downsample(source: source, maxPixel: fullMaxPixel)
                ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
        } else {
            orientedFull = CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        guard let image = orientedFull else {
            return nil
        }

        let metadataGroups = metadataGroups(in: source, properties: properties)
        let cleanedData = encode(image: image, orientation: 1, quality: 0.92)
        let preview = (fullMaxPixel > maxPreviewPixel ? downsample(source: source, maxPixel: maxPreviewPixel) : nil)
            ?? image
        guard let cleanedData, let previewData = encode(image: preview, orientation: 1, quality: 0.86) else {
            return nil
        }
        return Output(cleanedData: cleanedData, previewData: previewData, metadataGroups: metadataGroups)
    }

    private static func downsample(source: CGImageSource, maxPixel: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func encode(image: CGImage, orientation: Int, quality: Double) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality,
            kCGImagePropertyOrientation: orientation,
        ]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    private static func metadataGroups(in source: CGImageSource, properties: [CFString: Any]?) -> [String] {
        guard let properties else {
            return []
        }
        let checks: [(CFString, String)] = [
            (kCGImagePropertyGPSDictionary, "GPS"),
            (kCGImagePropertyExifDictionary, "EXIF"),
            (kCGImagePropertyExifAuxDictionary, "EXIF-Aux"),
            (kCGImagePropertyTIFFDictionary, "TIFF"),
            (kCGImagePropertyIPTCDictionary, "IPTC"),
            (kCGImagePropertyMakerAppleDictionary, "Apple"),
        ]
        var found = checks.compactMap { properties[$0.0] == nil ? nil : $0.1 }
        if hasXMPMetadata(in: source) {
            found.append("XMP")
        }
        return found
    }

    private static func hasXMPMetadata(in source: CGImageSource) -> Bool {
        guard let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
              let tags = CGImageMetadataCopyTags(metadata) as? [CGImageMetadataTag] else {
            return false
        }
        let xmpPrefixes: Set<String> = ["xmp", "xmpMM", "xmpRights", "dc", "photoshop", "Iptc4xmpCore", "Iptc4xmpExt", "lr", "crs"]
        for tag in tags {
            if let prefix = CGImageMetadataTagCopyPrefix(tag) as String?, xmpPrefixes.contains(prefix) {
                return true
            }
        }
        return false
    }
}

enum APIClient {
    static func perform(
        _ makeRequest: @Sendable () -> URLRequest,
        retryUnauthorized: Bool = true
    ) async throws -> (data: Data, statusCode: Int) {
        func once() async throws -> (Data, Int) {
            let (data, response) = try await URLSession.shared.data(for: makeRequest())
            guard let http = response as? HTTPURLResponse else {
                throw URLError(.badServerResponse)
            }
            return (data, http.statusCode)
        }

        var result = try await once()
        if result.1 == 401, retryUnauthorized, await AuthCoordinator.shared.reauthenticateIfNeeded() {
            result = try await once()
        }
        if result.1 == 401 {
            throw URLError(.userAuthenticationRequired)
        }
        return result
    }
}
