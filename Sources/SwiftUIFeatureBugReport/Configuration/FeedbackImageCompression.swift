//
//  FeedbackImageCompression.swift
//  SwiftUIFeatureBugReport
//

import Foundation

/// 上传图片附件时的尺寸与体积压缩配置
public struct FeedbackImageCompression: Sendable, Equatable {

    /// 长边最大像素值，超出时等比缩放，默认 `1600`
    public var maximumDimension: Int

    /// 初始 JPEG 压缩质量（范围 `0.1...1.0`），默认 `0.7`
    public var compressionQuality: Double

    /// 自适应降压允许的最低 JPEG 质量（范围 `0.1...compressionQuality`），默认 `0.3`
    public var minimumCompressionQuality: Double

    /// 单张图片的目标最大字节数；为 `nil` 时不按体积自适应降压，默认 `500 KB`
    public var maximumFileSizeBytes: Int?

    /// 默认清晰优先配置：长边 ≤ 1600px，自适应压至 ≤ 500 KB
    public static let standard = FeedbackImageCompression()

    public init(
        maximumDimension: Int = 1600,
        compressionQuality: Double = 0.7,
        minimumCompressionQuality: Double = 0.3,
        maximumFileSizeBytes: Int? = 500 * 1024
    ) {
        self.maximumDimension = max(64, maximumDimension)
        let clampedInitial = min(max(compressionQuality, 0.1), 1.0)
        let clampedMinimum = min(max(minimumCompressionQuality, 0.1), clampedInitial)
        self.compressionQuality = clampedInitial
        self.minimumCompressionQuality = clampedMinimum
        if let maximumFileSizeBytes {
            self.maximumFileSizeBytes = max(1024, maximumFileSizeBytes)
        } else {
            self.maximumFileSizeBytes = nil
        }
    }
}
