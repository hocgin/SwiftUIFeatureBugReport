//
//  FeedbackImageCompressionTests.swift
//  SwiftUIFeatureBugReportTests
//

import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import SwiftUIFeatureBugReport

@Suite("FeedbackImage Compression Tests")
struct FeedbackImageCompressionTests {

    @Test("默认压缩配置符合清晰优先策略且支持安全边界约束")
    func defaultAndClampedConfiguration() {
        let standard = FeedbackImageCompression.standard
        #expect(standard.maximumDimension == 1600)
        #expect(standard.compressionQuality == 0.7)
        #expect(standard.minimumCompressionQuality == 0.3)
        #expect(standard.maximumFileSizeBytes == 500 * 1024)

        let config = FeedbackConfiguration(containerIdentifier: "iCloud.com.example.test")
        #expect(config.imageCompression == .standard)

        let clamped = FeedbackImageCompression(
            maximumDimension: 10,
            compressionQuality: 1.8,
            minimumCompressionQuality: 0.95,
            maximumFileSizeBytes: 100
        )
        #expect(clamped.maximumDimension == 64)
        #expect(clamped.compressionQuality == 1.0)
        #expect(clamped.minimumCompressionQuality == 0.95)
        #expect(clamped.maximumFileSizeBytes == 1024)

        let reversedQuality = FeedbackImageCompression(
            compressionQuality: 0.5,
            minimumCompressionQuality: 0.8
        )
        #expect(reversedQuality.minimumCompressionQuality == 0.5)
    }

    @Test("高分辨率高频噪点大图按默认配置压缩至长边 ≤ 1600px 且体积 ≤ 500 KB")
    func compressesLargeNoisyImageWithinDefaultBudget() throws {
        let rawPNG = try makeNoisyPNGData(width: 2400, height: 1800)
        #expect(rawPNG.count > 500 * 1024)

        let compressed = try FeedbackImage.compress(rawPNG, configuration: .standard)
        #expect(compressed.count <= 500 * 1024)
        #expect(isJPEG(compressed))

        let size = try imagePixelSize(from: compressed)
        #expect(max(size.width, size.height) <= 1600)
    }

    @Test("自定义压缩配置与 prepareForUpload 生效")
    func customConfigurationAndFileOutput() throws {
        let rawPNG = try makeNoisyPNGData(width: 1800, height: 1200)
        let custom = FeedbackImageCompression(
            maximumDimension: 900,
            compressionQuality: 0.75,
            minimumCompressionQuality: 0.3,
            maximumFileSizeBytes: 80 * 1024
        )

        let fileURL = try FeedbackImage.prepareForUpload(rawPNG, configuration: custom)
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let fileData = try Data(contentsOf: fileURL)
        #expect(fileData.count <= 80 * 1024)
        #expect(isJPEG(fileData))

        let size = try imagePixelSize(from: fileData)
        #expect(max(size.width, size.height) <= 900)
    }

    @Test("关闭体积上限时仅执行尺寸与质量压缩")
    func nilMaxFileSizeDisablesIterativeShrinking() throws {
        let rawPNG = try makeNoisyPNGData(width: 2000, height: 1500)
        let unlimited = FeedbackImageCompression(
            maximumDimension: 1600,
            compressionQuality: 0.9,
            minimumCompressionQuality: 0.3,
            maximumFileSizeBytes: nil
        )

        let compressed = try FeedbackImage.compress(rawPNG, configuration: unlimited)
        let size = try imagePixelSize(from: compressed)
        #expect(size.width == 1600)
        #expect(size.height == 1200)
        #expect(isJPEG(compressed))
    }

    @Test("非法图像数据抛出 imageEncodingFailed")
    func invalidImageDataThrows() {
        #expect(throws: FeedbackError.self) {
            _ = try FeedbackImage.compress(Data("not-an-image".utf8))
        }
    }

    // MARK: - Helpers

    /// 生成确定性高频噪点 PNG，确保压缩前体积大、难以被单次高质量 JPEG 压小
    private func makeNoisyPNGData(width: Int, height: Int) throws -> Data {
        let bytesPerPixel = 4
        var pixels = [UInt8](repeating: 255, count: width * height * bytesPerPixel)
        var state: UInt64 = 0x1234_5678_9ABC_DEF0

        for index in stride(from: 0, to: pixels.count, by: bytesPerPixel) {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            pixels[index] = UInt8((state >> 24) & 0xFF)
            pixels[index + 1] = UInt8((state >> 32) & 0xFF)
            pixels[index + 2] = UInt8((state >> 40) & 0xFF)
            pixels[index + 3] = 255
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)

        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let cgImage = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * bytesPerPixel,
                space: colorSpace,
                bitmapInfo: bitmapInfo,
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
              )
        else {
            throw FeedbackError.imageEncodingFailed
        }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw FeedbackError.imageEncodingFailed
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw FeedbackError.imageEncodingFailed
        }
        return output as Data
    }

    private func imagePixelSize(from data: Data) throws -> (width: Int, height: Int) {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return (image.width, image.height)
    }

    private func isJPEG(_ data: Data) -> Bool {
        data.count >= 2 && data[data.startIndex] == 0xFF && data[data.startIndex + 1] == 0xD8
    }
}
