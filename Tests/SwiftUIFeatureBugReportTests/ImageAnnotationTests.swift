//
//  ImageAnnotationTests.swift
//  SwiftUIFeatureBugReportTests
//

import CoreGraphics
import Foundation
import Testing
@testable import SwiftUIFeatureBugReport

@Suite("ImageAnnotation Tests")
struct ImageAnnotationTests {

    private static func makeSampleCGImage(width: Int = 240, height: Int = 360) -> CGImage? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.8, alpha: 1.0))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(srgbRed: 0.9, green: 0.9, blue: 0.9, alpha: 1.0))
        context.fill(CGRect(x: 40, y: 60, width: 160, height: 120))
        return context.makeImage()
    }

    @Test("Mosaic image preserves source dimensions")
    func mosaicPreservesDimensions() throws {
        let base = try #require(Self.makeSampleCGImage(width: 240, height: 360))
        let mosaic = try #require(ImageAnnotationRenderer.makeMosaicImage(from: base))
        #expect(mosaic.width == base.width)
        #expect(mosaic.height == base.height)
    }

    @Test("Rendering all annotation types produces valid JPEG data")
    func renderAllAnnotationTypes() throws {
        let base = try #require(Self.makeSampleCGImage(width: 300, height: 400))
        let mosaic = ImageAnnotationRenderer.makeMosaicImage(from: base)

        let elements: [AnnotationElement] = [
            .mosaic(MosaicStrokeAnnotation(points: [
                CGPoint(x: 0.2, y: 0.2),
                CGPoint(x: 0.6, y: 0.25)
            ])),
            .stroke(StrokeAnnotation(
                points: [CGPoint(x: 0.1, y: 0.5), CGPoint(x: 0.3, y: 0.55), CGPoint(x: 0.5, y: 0.48)],
                color: .red
            )),
            .rectangle(ShapeAnnotation(
                start: CGPoint(x: 0.15, y: 0.6),
                end: CGPoint(x: 0.85, y: 0.8),
                color: .yellow
            )),
            .arrow(ShapeAnnotation(
                start: CGPoint(x: 0.2, y: 0.9),
                end: CGPoint(x: 0.7, y: 0.7),
                color: .blue
            )),
            .text(TextAnnotation(
                text: "这里显示异常",
                position: CGPoint(x: 0.5, y: 0.35),
                color: .white
            ))
        ]

        let jpegData = try #require(ImageAnnotationRenderer.renderJPEGData(
            baseImage: base,
            mosaicImage: mosaic,
            elements: elements
        ))
        #expect(jpegData.count > 100)

        let decoded = try #require(ImageAnnotationRenderer.normalizedCGImage(from: jpegData))
        #expect(decoded.width == base.width)
        #expect(decoded.height == base.height)
    }

    @Test("Coordinate normalization clamps into 0...1 range")
    func coordinateNormalizationClamps() {
        let rect = CGRect(x: 10, y: 20, width: 200, height: 100)
        let outsideLow = ImageAnnotationRenderer.normalizedPoint(from: CGPoint(x: -50, y: 0), in: rect)
        #expect(outsideLow == CGPoint(x: 0, y: 0))

        let outsideHigh = ImageAnnotationRenderer.normalizedPoint(from: CGPoint(x: 500, y: 500), in: rect)
        #expect(outsideHigh == CGPoint(x: 1, y: 1))

        let center = ImageAnnotationRenderer.normalizedPoint(from: CGPoint(x: 110, y: 70), in: rect)
        #expect(center == CGPoint(x: 0.5, y: 0.5))
    }
}
