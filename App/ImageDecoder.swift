import Foundation
import CoreGraphics
import ImageIO

struct DecodedImage: @unchecked Sendable {
    let cgImage: CGImage
}

enum ImageDecoderError: Error {
    case decodeFailed
}

enum ImageDecoder {
    @concurrent
    static func decode(_ data: Data) async throws -> DecodedImage {
        try Task.checkCancellation()

        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            throw ImageDecoderError.decodeFailed
        }

        try Task.checkCancellation()

        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 3840
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
            throw ImageDecoderError.decodeFailed
        }

        return DecodedImage(cgImage: cgImage)
    }
}
