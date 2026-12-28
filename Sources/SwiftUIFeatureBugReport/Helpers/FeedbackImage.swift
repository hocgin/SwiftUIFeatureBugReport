//
//  FeedbackImage.swift
//  SwiftUIFeatureBugReport
//

import CloudKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Image handling for attachments (§9.6).
///
/// Everything here goes through ImageIO rather than UIKit/AppKit so both platforms take the same
/// path - the only thing that genuinely differs between them is where the user picks the file from.
enum FeedbackImage {

    /// Long edge, in pixels, after downscaling. Comfortably enough to read a screenshot, small enough
    /// that a public container does not fill up with 12-megapixel uploads.
    static let maximumDimension = FeedbackImageCompression.standard.maximumDimension

    static let compressionQuality = FeedbackImageCompression.standard.compressionQuality

    /// 最低保底缩放边长，防止极端体积上限导致图片缩到无法辨认
    private static let minimumFallbackDimension = 240

    /// 按配置对图片进行缩放、去除 EXIF 元数据并自适应压缩为 JPEG 数据
    static func compress(_ data: Data, configuration: FeedbackImageCompression = .standard) throws -> Data {

        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {

            throw FeedbackError.imageEncodingFailed
        }

        guard let initialImage = makeThumbnail(from: source, maxPixelSize: configuration.maximumDimension),
              let initialData = encodeJPEG(initialImage, quality: configuration.compressionQuality)
        else {

            throw FeedbackError.imageEncodingFailed
        }

        guard let maxBytes = configuration.maximumFileSizeBytes, initialData.count > maxBytes else {

            return initialData
        }

        // 优先在当前分辨率下降低 JPEG 质量，尽可能保持文字与界面细节清晰
        if configuration.minimumCompressionQuality < configuration.compressionQuality,
           let minQualityData = encodeJPEG(initialImage, quality: configuration.minimumCompressionQuality) {

            if minQualityData.count <= maxBytes {

                var bestData = minQualityData
                var low = configuration.minimumCompressionQuality
                var high = configuration.compressionQuality

                for _ in 0..<5 {

                    let mid = (low + high) / 2

                    guard let candidate = encodeJPEG(initialImage, quality: mid) else { break }

                    if candidate.count <= maxBytes {

                        bestData = candidate
                        low = mid
                    }
                    else {

                        high = mid
                    }
                }

                return bestData
            }

            // 最低质量下仍超限时，再按比例逐步缩小像素尺寸
            var bestData = minQualityData
            var currentDimension = min(configuration.maximumDimension, max(initialImage.width, initialImage.height))

            for _ in 0..<5 {

                let nextDimension = max(minimumFallbackDimension, Int(Double(currentDimension) * 0.8))

                if nextDimension >= currentDimension { break }

                currentDimension = nextDimension

                guard let resized = makeThumbnail(from: source, maxPixelSize: currentDimension),
                      let candidate = encodeJPEG(resized, quality: configuration.minimumCompressionQuality)
                else { break }

                if candidate.count < bestData.count {

                    bestData = candidate
                }

                if candidate.count <= maxBytes {

                    return candidate
                }
            }

            return bestData
        }

        // 初始质量与最低质量相等时，直接按比例缩小尺寸尝试满足体积上限
        var bestData = initialData
        var currentDimension = min(configuration.maximumDimension, max(initialImage.width, initialImage.height))

        for _ in 0..<5 {

            let nextDimension = max(minimumFallbackDimension, Int(Double(currentDimension) * 0.8))

            if nextDimension >= currentDimension { break }

            currentDimension = nextDimension

            guard let resized = makeThumbnail(from: source, maxPixelSize: currentDimension),
                  let candidate = encodeJPEG(resized, quality: configuration.compressionQuality)
            else { break }

            if candidate.count < bestData.count {

                bestData = candidate
            }

            if candidate.count <= maxBytes {

                return candidate
            }
        }

        return bestData
    }

    /// Re-encodes and downscales before upload.
    ///
    /// Re-encoding is what strips EXIF - including GPS, should a photo rather than a screenshot ever
    /// get through - and it bounds the payload at the same time. Returns a file URL because that is
    /// what `CKAsset` takes.
    static func prepareForUpload(_ data: Data, configuration: FeedbackImageCompression = .standard) throws -> URL {

        let compressed = try compress(data, configuration: configuration)

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("feedback-\(UUID().uuidString)")
            .appendingPathExtension("jpg")

        do {

            try compressed.write(to: url, options: .atomic)
        }
        catch {

            throw FeedbackError.imageEncodingFailed
        }

        return url
    }

    /// Prepares a batch, stopping at `FeedbackRequest.maximumImages`.
    static func prepareForUpload(_ items: [Data], configuration: FeedbackImageCompression = .standard) throws -> [URL] {

        try items.prefix(FeedbackRequest.maximumImages).map { try prepareForUpload($0, configuration: configuration) }
    }

    private static func makeThumbnail(from source: CGImageSource, maxPixelSize: Int) -> CGImage? {

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]

        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func encodeJPEG(_ image: CGImage, quality: Double) -> Data? {

        let output = NSMutableData()

        guard let destination = CGImageDestinationCreateWithData(
            output as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {

            return nil
        }

        // Only the pixels are copied across - no metadata dictionary is carried over from the source.
        CGImageDestinationAddImage(
            destination,
            image,
            [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        )

        guard CGImageDestinationFinalize(destination) else { return nil }

        return output as Data
    }

    /// `CKAsset.fileURL` points at a temporary file valid only for the lifetime of the operation that
    /// produced it. **Copy it out immediately** - reading it later gives intermittent nil images that
    /// are miserable to debug because they work every time you step through them.
    static func copyOut(_ asset: CKAsset) -> URL? {

        guard let source = asset.fileURL else { return nil }

        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("feedback-asset-\(UUID().uuidString)")
            .appendingPathExtension(source.pathExtension.isEmpty ? "jpg" : source.pathExtension)

        do {

            try FileManager.default.copyItem(at: source, to: destination)

            return destination
        }
        catch {

            return nil
        }
    }

    static func copyOut(_ assets: [CKAsset]) -> [URL] { assets.compactMap { copyOut($0) } }

    /// Bridges a file URL onto a SwiftUI `Image` without either platform's picker types leaking into
    /// call sites.
    @MainActor static func image(at url: URL) -> Image? {

        guard let data = try? Data(contentsOf: url) else { return nil }

        #if canImport(UIKit)
        guard let platformImage = UIImage(data: data) else { return nil }

        return Image(uiImage: platformImage)
        #elseif canImport(AppKit)
        guard let platformImage = NSImage(data: data) else { return nil }

        return Image(nsImage: platformImage)
        #else
        return nil
        #endif
    }
}
