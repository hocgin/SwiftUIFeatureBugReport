//
//  ImageAnnotationModels.swift
//  SwiftUIFeatureBugReport
//

import CoreGraphics
import Foundation
import SwiftUI

/// Available annotation tools in the image editor.
enum AnnotationTool: String, CaseIterable, Identifiable, Sendable {
    case pen
    case rectangle
    case arrow
    case text
    case mosaic

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .pen: "pencil.tip"
        case .rectangle: "rectangle"
        case .arrow: "arrow.up.right"
        case .text: "textformat"
        case .mosaic: "checkerboard.rectangle"
        }
    }

    var localised: String {
        switch self {
        case .pen: L10n.t("feedback.image.editor.tool.pen")
        case .rectangle: L10n.t("feedback.image.editor.tool.rectangle")
        case .arrow: L10n.t("feedback.image.editor.tool.arrow")
        case .text: L10n.t("feedback.image.editor.tool.text")
        case .mosaic: L10n.t("feedback.image.editor.tool.mosaic")
        }
    }

    var usesColor: Bool {
        self != .mosaic
    }
}

/// Color palette for strokes, shapes, and text annotations.
enum AnnotationColor: String, CaseIterable, Identifiable, Sendable {
    case red
    case yellow
    case blue
    case green
    case white
    case black

    var id: String { rawValue }

    var swiftUIColor: Color {
        switch self {
        case .red: Color(red: 1.0, green: 0.23, blue: 0.19)
        case .yellow: Color(red: 1.0, green: 0.80, blue: 0.0)
        case .blue: Color(red: 0.0, green: 0.48, blue: 1.0)
        case .green: Color(red: 0.20, green: 0.78, blue: 0.35)
        case .white: .white
        case .black: .black
        }
    }

    var rgba: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
        switch self {
        case .red: (1.0, 0.23, 0.19, 1.0)
        case .yellow: (1.0, 0.80, 0.0, 1.0)
        case .blue: (0.0, 0.48, 1.0, 1.0)
        case .green: (0.20, 0.78, 0.35, 1.0)
        case .white: (1.0, 1.0, 1.0, 1.0)
        case .black: (0.0, 0.0, 0.0, 1.0)
        }
    }

    var cgColor: CGColor {
        let c = rgba
        return CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a)
    }

    /// High-contrast label background used behind text annotations so text stays readable on any screenshot.
    var textBackdropRGBA: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
        switch self {
        case .black: (1.0, 1.0, 1.0, 0.85)
        default: (0.0, 0.0, 0.0, 0.65)
        }
    }
}

/// Freehand pen stroke in normalized image coordinates (0...1).
struct StrokeAnnotation: Identifiable, Sendable, Equatable {
    let id: UUID
    var points: [CGPoint]
    var color: AnnotationColor
    /// Stroke width relative to the image's shorter edge.
    var lineWidthRatio: CGFloat

    init(
        id: UUID = UUID(),
        points: [CGPoint],
        color: AnnotationColor,
        lineWidthRatio: CGFloat = 0.011
    ) {
        self.id = id
        self.points = points
        self.color = color
        self.lineWidthRatio = lineWidthRatio
    }
}

/// Dragged geometric annotation (rectangle or arrow) in normalized coordinates (0...1).
struct ShapeAnnotation: Identifiable, Sendable, Equatable {
    let id: UUID
    var start: CGPoint
    var end: CGPoint
    var color: AnnotationColor
    /// Stroke width relative to the image's shorter edge.
    var lineWidthRatio: CGFloat

    init(
        id: UUID = UUID(),
        start: CGPoint,
        end: CGPoint,
        color: AnnotationColor,
        lineWidthRatio: CGFloat = 0.011
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.color = color
        self.lineWidthRatio = lineWidthRatio
    }
}

/// Draggable text label in normalized image coordinates (0...1).
struct TextAnnotation: Identifiable, Sendable, Equatable {
    let id: UUID
    var text: String
    /// Center position in normalized image coordinates (0...1).
    var position: CGPoint
    var color: AnnotationColor
    /// Font size relative to the image's shorter edge.
    var fontSizeRatio: CGFloat

    init(
        id: UUID = UUID(),
        text: String,
        position: CGPoint,
        color: AnnotationColor,
        fontSizeRatio: CGFloat = 0.045
    ) {
        self.id = id
        self.text = text
        self.position = position
        self.color = color
        self.fontSizeRatio = fontSizeRatio
    }
}

/// Freehand mosaic brush stroke in normalized image coordinates (0...1).
struct MosaicStrokeAnnotation: Identifiable, Sendable, Equatable {
    let id: UUID
    var points: [CGPoint]
    /// Brush width relative to the image's shorter edge.
    var lineWidthRatio: CGFloat

    init(
        id: UUID = UUID(),
        points: [CGPoint],
        lineWidthRatio: CGFloat = 0.075
    ) {
        self.id = id
        self.points = points
        self.lineWidthRatio = lineWidthRatio
    }
}

/// Unified annotation item stored in undo order.
enum AnnotationElement: Identifiable, Sendable, Equatable {
    case stroke(StrokeAnnotation)
    case rectangle(ShapeAnnotation)
    case arrow(ShapeAnnotation)
    case text(TextAnnotation)
    case mosaic(MosaicStrokeAnnotation)

    var id: UUID {
        switch self {
        case .stroke(let value): value.id
        case .rectangle(let value): value.id
        case .arrow(let value): value.id
        case .text(let value): value.id
        case .mosaic(let value): value.id
        }
    }
}
