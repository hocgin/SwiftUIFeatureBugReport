//
//  ImageAnnotationRenderer.swift
//  SwiftUIFeatureBugReport
//

import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Renders image annotations (mosaic, pen, rectangle, arrow, text) onto the source image
/// using CoreGraphics + CoreImage so iOS and macOS share the same pixel-accurate pipeline.
enum ImageAnnotationRenderer {

    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    /// Decodes image data into an orientation-normalized `CGImage`.
    static func normalizedCGImage(from data: Data, maxPixelSize: Int = FeedbackImage.maximumDimension) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Generates a pixelated mosaic version of `image` with the exact same pixel dimensions.
    static func makeMosaicImage(from image: CGImage) -> CGImage? {
        let ciImage = CIImage(cgImage: image)
        let extent = ciImage.extent
        let blockSize = max(12.0, min(extent.width, extent.height) / 26.0)

        guard let filter = CIFilter(name: "CIPixellate") else { return nil }
        filter.setValue(ciImage.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(blockSize, forKey: kCIInputScaleKey)
        filter.setValue(CIVector(x: extent.midX, y: extent.midY), forKey: kCIInputCenterKey)

        guard let output = filter.outputImage?.cropped(to: extent) else { return nil }
        return ciContext.createCGImage(output, from: extent)
    }

    /// Composites all annotations onto `baseImage` and encodes the result as JPEG data.
    static func renderJPEGData(
        baseImage: CGImage,
        mosaicImage: CGImage?,
        elements: [AnnotationElement],
        compressionQuality: Double = 0.88
    ) -> Data? {
        guard let composited = renderCGImage(
            baseImage: baseImage,
            mosaicImage: mosaicImage,
            elements: elements
        ) else {
            return nil
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(
            destination,
            composited,
            [kCGImageDestinationLossyCompressionQuality: compressionQuality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    /// Composites all annotations onto `baseImage` and returns the resulting `CGImage`.
    static func renderCGImage(
        baseImage: CGImage,
        mosaicImage: CGImage?,
        elements: [AnnotationElement]
    ) -> CGImage? {
        let width = baseImage.width
        let height = baseImage.height
        guard width > 0, height > 0 else { return nil }

        let size = CGSize(width: width, height: height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue

        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        // Draw base image in CoreGraphics bottom-left coordinates first.
        let fullRect = CGRect(origin: .zero, size: size)
        context.draw(baseImage, in: fullRect)

        // Flip context to top-left origin to match SwiftUI normalized coordinates.
        context.saveGState()
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)

        // 1. Render mosaic strokes first so vector/text callouts can sit cleanly above redacted regions.
        let mosaics = elements.compactMap { element -> MosaicStrokeAnnotation? in
            if case .mosaic(let value) = element { return value }
            return nil
        }
        if !mosaics.isEmpty {
            drawMosaicStrokes(mosaics, mosaicImage: mosaicImage, in: context, canvasSize: size)
        }

        // 2. Render vector shapes and text annotations in creation order.
        for element in elements {
            switch element {
            case .mosaic:
                continue
            case .stroke(let stroke):
                drawStroke(stroke, in: context, canvasSize: size)
            case .rectangle(let shape):
                drawRectangle(shape, in: context, canvasSize: size)
            case .arrow(let shape):
                drawArrow(shape, in: context, canvasSize: size)
            case .text(let label):
                drawText(label, in: context, canvasSize: size)
            }
        }

        context.restoreGState()
        return context.makeImage()
    }

    // MARK: - Geometry Helpers (shared with Canvas preview)

    static func point(from normalized: CGPoint, in rect: CGRect) -> CGPoint {
        CGPoint(
            x: rect.minX + normalized.x * rect.width,
            y: rect.minY + normalized.y * rect.height
        )
    }

    static func normalizedPoint(from location: CGPoint, in rect: CGRect) -> CGPoint {
        guard rect.width > 0, rect.height > 0 else { return .zero }
        let x = min(max((location.x - rect.minX) / rect.width, 0), 1)
        let y = min(max((location.y - rect.minY) / rect.height, 0), 1)
        return CGPoint(x: x, y: y)
    }

    static func aspectFitRect(imageSize: CGSize, in containerSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
              containerSize.width > 0, containerSize.height > 0 else {
            return .zero
        }
        let scale = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        let width = imageSize.width * scale
        let height = imageSize.height * scale
        return CGRect(
            x: (containerSize.width - width) / 2,
            y: (containerSize.height - height) / 2,
            width: width,
            height: height
        )
    }

    static func strokeCGPath(for points: [CGPoint], in rect: CGRect) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        let start = point(from: first, in: rect)
        if points.count == 1 {
            path.move(to: start)
            path.addLine(to: CGPoint(x: start.x + 0.5, y: start.y + 0.5))
            return path
        }
        path.move(to: start)
        for index in 1..<points.count {
            let current = point(from: points[index], in: rect)
            let previous = point(from: points[index - 1], in: rect)
            let mid = CGPoint(x: (previous.x + current.x) / 2, y: (previous.y + current.y) / 2)
            path.addQuadCurve(to: mid, control: previous)
        }
        if let last = points.last {
            path.addLine(to: point(from: last, in: rect))
        }
        return path
    }

    static func arrowHeadPoints(start: CGPoint, end: CGPoint, headLength: CGFloat) -> (left: CGPoint, right: CGPoint) {
        let angle = atan2(end.y - start.y, end.x - start.x)
        let spread: CGFloat = .pi / 6
        let left = CGPoint(
            x: end.x - headLength * cos(angle - spread),
            y: end.y - headLength * sin(angle - spread)
        )
        let right = CGPoint(
            x: end.x - headLength * cos(angle + spread),
            y: end.y - headLength * sin(angle + spread)
        )
        return (left, right)
    }

    // MARK: - CoreGraphics Drawing

    private static func drawMosaicStrokes(
        _ strokes: [MosaicStrokeAnnotation],
        mosaicImage: CGImage?,
        in context: CGContext,
        canvasSize: CGSize
    ) {
        let rect = CGRect(origin: .zero, size: canvasSize)
        let minSide = min(canvasSize.width, canvasSize.height)

        let combinedMaskPath = CGMutablePath()
        for stroke in strokes where !stroke.points.isEmpty {
            let width = max(12, stroke.lineWidthRatio * minSide)
            let rawPath = strokeCGPath(for: stroke.points, in: rect)
            let stroked = rawPath.copy(
                strokingWithWidth: width,
                lineCap: .round,
                lineJoin: .round,
                miterLimit: 4
            )
            combinedMaskPath.addPath(stroked)
        }

        guard !combinedMaskPath.isEmpty else { return }

        context.saveGState()
        context.addPath(combinedMaskPath)
        context.clip()

        if let mosaicImage {
            // Flip back locally so CGContext.draw renders the mosaic image upright.
            context.translateBy(x: 0, y: canvasSize.height)
            context.scaleBy(x: 1, y: -1)
            context.draw(mosaicImage, in: rect)
        } else {
            context.setFillColor(CGColor(srgbRed: 0.15, green: 0.15, blue: 0.17, alpha: 0.96))
            context.fill(rect)
        }

        context.restoreGState()
    }

    private static func drawStroke(_ stroke: StrokeAnnotation, in context: CGContext, canvasSize: CGSize) {
        guard !stroke.points.isEmpty else { return }
        let rect = CGRect(origin: .zero, size: canvasSize)
        let lineWidth = max(3, stroke.lineWidthRatio * min(canvasSize.width, canvasSize.height))

        context.saveGState()
        context.addPath(strokeCGPath(for: stroke.points, in: rect))
        context.setStrokeColor(stroke.color.cgColor)
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.strokePath()
        context.restoreGState()
    }

    private static func drawRectangle(_ shape: ShapeAnnotation, in context: CGContext, canvasSize: CGSize) {
        let rect = CGRect(origin: .zero, size: canvasSize)
        let p1 = point(from: shape.start, in: rect)
        let p2 = point(from: shape.end, in: rect)
        let box = CGRect(
            x: min(p1.x, p2.x),
            y: min(p1.y, p2.y),
            width: abs(p2.x - p1.x),
            height: abs(p2.y - p1.y)
        )
        guard box.width > 1, box.height > 1 else { return }

        let lineWidth = max(3, shape.lineWidthRatio * min(canvasSize.width, canvasSize.height))
        let cornerRadius = min(lineWidth * 1.5, min(box.width, box.height) / 4)
        let path = CGPath(roundedRect: box, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

        context.saveGState()
        context.addPath(path)
        context.setStrokeColor(shape.color.cgColor)
        context.setLineWidth(lineWidth)
        context.strokePath()
        context.restoreGState()
    }

    private static func drawArrow(_ shape: ShapeAnnotation, in context: CGContext, canvasSize: CGSize) {
        let rect = CGRect(origin: .zero, size: canvasSize)
        let start = point(from: shape.start, in: rect)
        let end = point(from: shape.end, in: rect)
        let length = hypot(end.x - start.x, end.y - start.y)
        guard length > 4 else { return }

        let lineWidth = max(3, shape.lineWidthRatio * min(canvasSize.width, canvasSize.height))
        let headLength = min(max(lineWidth * 3.8, 16), length * 0.45)
        let head = arrowHeadPoints(start: start, end: end, headLength: headLength)

        context.saveGState()
        context.setStrokeColor(shape.color.cgColor)
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)

        context.beginPath()
        context.move(to: start)
        context.addLine(to: end)
        context.move(to: head.left)
        context.addLine(to: end)
        context.addLine(to: head.right)
        context.strokePath()
        context.restoreGState()
    }

    private static func drawText(_ label: TextAnnotation, in context: CGContext, canvasSize: CGSize) {
        let trimmed = label.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let rect = CGRect(origin: .zero, size: canvasSize)
        let center = point(from: label.position, in: rect)
        let fontSize = max(18, label.fontSizeRatio * min(canvasSize.width, canvasSize.height))
        let horizontalPadding = fontSize * 0.45
        let verticalPadding = fontSize * 0.25

        let maxTextWidth = canvasSize.width * 0.82
        let textColorRGBA = label.color.rgba
        let backdropRGBA = label.color.textBackdropRGBA

        #if canImport(UIKit)
        let font = UIFont.systemFont(ofSize: fontSize, weight: .semibold)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor(
                red: textColorRGBA.r,
                green: textColorRGBA.g,
                blue: textColorRGBA.b,
                alpha: textColorRGBA.a
            ),
            .paragraphStyle: paragraph
        ]
        let attributed = NSAttributedString(string: trimmed, attributes: attributes)
        let bounding = attributed.boundingRect(
            with: CGSize(width: maxTextWidth, height: canvasSize.height * 0.5),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        let textSize = CGSize(width: ceil(bounding.width), height: ceil(bounding.height))
        let pillRect = CGRect(
            x: center.x - textSize.width / 2 - horizontalPadding,
            y: center.y - textSize.height / 2 - verticalPadding,
            width: textSize.width + horizontalPadding * 2,
            height: textSize.height + verticalPadding * 2
        )
        let textRect = CGRect(
            x: center.x - textSize.width / 2,
            y: center.y - textSize.height / 2,
            width: textSize.width,
            height: textSize.height
        )

        context.saveGState()
        let pillPath = CGPath(
            roundedRect: pillRect,
            cornerWidth: fontSize * 0.35,
            cornerHeight: fontSize * 0.35,
            transform: nil
        )
        context.addPath(pillPath)
        context.setFillColor(
            CGColor(srgbRed: backdropRGBA.r, green: backdropRGBA.g, blue: backdropRGBA.b, alpha: backdropRGBA.a)
        )
        context.fillPath()

        UIGraphicsPushContext(context)
        attributed.draw(in: textRect)
        UIGraphicsPopContext()
        context.restoreGState()
        #elseif canImport(AppKit)
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor(
                srgbRed: textColorRGBA.r,
                green: textColorRGBA.g,
                blue: textColorRGBA.b,
                alpha: textColorRGBA.a
            ),
            .paragraphStyle: paragraph
        ]
        let attributed = NSAttributedString(string: trimmed, attributes: attributes)
        let bounding = attributed.boundingRect(
            with: CGSize(width: maxTextWidth, height: canvasSize.height * 0.5),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let textSize = CGSize(width: ceil(bounding.width), height: ceil(bounding.height))
        let pillRect = CGRect(
            x: center.x - textSize.width / 2 - horizontalPadding,
            y: center.y - textSize.height / 2 - verticalPadding,
            width: textSize.width + horizontalPadding * 2,
            height: textSize.height + verticalPadding * 2
        )
        let textRect = CGRect(
            x: center.x - textSize.width / 2,
            y: center.y - textSize.height / 2,
            width: textSize.width,
            height: textSize.height
        )

        context.saveGState()
        let pillPath = CGPath(
            roundedRect: pillRect,
            cornerWidth: fontSize * 0.35,
            cornerHeight: fontSize * 0.35,
            transform: nil
        )
        context.addPath(pillPath)
        context.setFillColor(
            CGColor(srgbRed: backdropRGBA.r, green: backdropRGBA.g, blue: backdropRGBA.b, alpha: backdropRGBA.a)
        )
        context.fillPath()

        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        attributed.draw(in: textRect)
        NSGraphicsContext.current = previous
        context.restoreGState()
        #endif
    }
}
