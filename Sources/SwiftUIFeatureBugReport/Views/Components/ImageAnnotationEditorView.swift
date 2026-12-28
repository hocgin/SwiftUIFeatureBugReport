//
//  ImageAnnotationEditorView.swift
//  SwiftUIFeatureBugReport
//

import CoreGraphics
import SwiftUI

/// Full-featured screenshot annotation editor supporting pen, rectangle, arrow, text, and mosaic redaction.
struct ImageAnnotationEditorView: View {

    let originalData: Data
    let onSave: (Data) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var baseImage: CGImage?
    @State private var mosaicImage: CGImage?
    @State private var elements: [AnnotationElement] = []

    @State private var selectedTool: AnnotationTool = .pen
    @State private var selectedColor: AnnotationColor = .red

    // Active gesture draft states
    @State private var activeStroke: StrokeAnnotation?
    @State private var activeMosaic: MosaicStrokeAnnotation?
    @State private var activeShape: (tool: AnnotationTool, shape: ShapeAnnotation)?

    // Text input modal state
    @State private var isPresentingTextPrompt = false
    @State private var editingTextID: UUID?
    @State private var pendingTextPosition: CGPoint = CGPoint(x: 0.5, y: 0.5)
    @State private var draftText: String = ""

    @State private var isExporting = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                canvasArea
                bottomToolbar
            }
            .background(Color.black)
            .navigationTitle(L10n.t("feedback.image.editor.title"))
            .inlineNavigationTitle()
            #if !os(macOS)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarBackground(Color.black.opacity(0.92), for: .navigationBar)
            #endif
            .toolbar {
                ToolbarItem(placement: toolbarLeadingPlacement) {
                    Button(role: .cancel) {
                        dismiss()
                    } label: {
                        Label(L10n.t("feedback.common.cancel"), systemImage: "xmark")
                            .labelStyle(.iconOnly)
                    }
                }

                ToolbarItemGroup(placement: .automatic) {
                    Button {
                        _ = elements.popLast()
                    } label: {
                        Label(L10n.t("feedback.image.editor.undo"), systemImage: "arrow.uturn.backward")
                            .labelStyle(.iconOnly)
                    }
                    .disabled(elements.isEmpty)

                    Button {
                        elements.removeAll()
                    } label: {
                        Label(L10n.t("feedback.image.editor.clear"), systemImage: "trash")
                            .labelStyle(.iconOnly)
                    }
                    .disabled(elements.isEmpty)
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        saveAndDismiss()
                    } label: {
                        if isExporting {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text(L10n.t("feedback.image.editor.done"))
                                .fontWeight(.semibold)
                        }
                    }
                    .disabled(baseImage == nil || isExporting)
                }
            }
            .alert(L10n.t("feedback.image.editor.textAlertTitle"), isPresented: $isPresentingTextPrompt) {
                TextField(L10n.t("feedback.image.editor.textPlaceholder"), text: $draftText)

                Button(editingTextID == nil ? L10n.t("feedback.image.editor.addText") : L10n.t("feedback.image.editor.saveText")) {
                    commitTextAnnotation()
                }

                if let editingTextID {
                    Button(L10n.t("feedback.image.editor.deleteText"), role: .destructive) {
                        elements.removeAll { $0.id == editingTextID }
                        resetTextPrompt()
                    }
                }

                Button(L10n.t("feedback.common.cancel"), role: .cancel) {
                    resetTextPrompt()
                }
            }
            .task {
                loadImages()
            }
        }
        #if os(macOS)
        .frame(minWidth: 680, minHeight: 540)
        #endif
    }

    // MARK: - Canvas

    private var canvasArea: some View {
        GeometryReader { proxy in
            if let baseImage {
                let imageSize = CGSize(width: baseImage.width, height: baseImage.height)
                let imageRect = ImageAnnotationRenderer.aspectFitRect(
                    imageSize: imageSize,
                    in: proxy.size
                )

                ZStack(alignment: .topLeading) {
                    Color.black

                    // Interactive drawing surface aligned strictly to imageRect
                    ZStack(alignment: .topLeading) {
                        Image(decorative: baseImage, scale: 1, orientation: .up)
                            .resizable()
                            .scaledToFit()
                            .frame(width: imageRect.width, height: imageRect.height)

                        annotationCanvas(canvasSize: imageRect.size)
                            .frame(width: imageRect.width, height: imageRect.height)
                            .allowsHitTesting(false)

                        textAnnotationsOverlay(canvasSize: imageRect.size)
                            .frame(width: imageRect.width, height: imageRect.height)
                    }
                    .frame(width: imageRect.width, height: imageRect.height)
                    .clipped()
                    .contentShape(Rectangle())
                    .gesture(drawingGesture(canvasSize: imageRect.size))
                    .offset(x: imageRect.minX, y: imageRect.minY)
                }
            } else {
                ProgressView()
                    .tint(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func annotationCanvas(canvasSize: CGSize) -> some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            let minSide = min(size.width, size.height)

            // 1. Mosaic strokes
            var mosaics = elements.compactMap { element -> MosaicStrokeAnnotation? in
                if case .mosaic(let value) = element { return value }
                return nil
            }
            if let activeMosaic {
                mosaics.append(activeMosaic)
            }
            if !mosaics.isEmpty {
                let combinedPath = CGMutablePath()
                for stroke in mosaics where !stroke.points.isEmpty {
                    let width = max(12, stroke.lineWidthRatio * minSide)
                    let rawPath = ImageAnnotationRenderer.strokeCGPath(for: stroke.points, in: rect)
                    let stroked = rawPath.copy(
                        strokingWithWidth: width,
                        lineCap: .round,
                        lineJoin: .round,
                        miterLimit: 4
                    )
                    combinedPath.addPath(stroked)
                }
                if !combinedPath.isEmpty {
                    context.drawLayer { layer in
                        layer.clip(to: Path(combinedPath))
                        if let mosaicImage {
                            let resolved = layer.resolve(
                                Image(decorative: mosaicImage, scale: 1, orientation: .up)
                            )
                            layer.draw(resolved, in: rect)
                        } else {
                            layer.fill(Path(rect), with: .color(Color(white: 0.15).opacity(0.95)))
                        }
                    }
                }
            }

            // 2. Committed vector annotations
            for element in elements {
                switch element {
                case .stroke(let stroke):
                    drawStroke(stroke, in: &context, rect: rect, minSide: minSide)
                case .rectangle(let shape):
                    drawRectangle(shape, in: &context, rect: rect, minSide: minSide)
                case .arrow(let shape):
                    drawArrow(shape, in: &context, rect: rect, minSide: minSide)
                case .text, .mosaic:
                    break
                }
            }

            // 3. In-progress stroke or shape
            if let activeStroke {
                drawStroke(activeStroke, in: &context, rect: rect, minSide: minSide)
            }
            if let activeShape {
                switch activeShape.tool {
                case .rectangle:
                    drawRectangle(activeShape.shape, in: &context, rect: rect, minSide: minSide)
                case .arrow:
                    drawArrow(activeShape.shape, in: &context, rect: rect, minSide: minSide)
                default:
                    break
                }
            }
        }
    }

    private func drawStroke(
        _ stroke: StrokeAnnotation,
        in context: inout GraphicsContext,
        rect: CGRect,
        minSide: CGFloat
    ) {
        guard !stroke.points.isEmpty else { return }
        let lineWidth = max(2.5, stroke.lineWidthRatio * minSide)
        let path = Path(ImageAnnotationRenderer.strokeCGPath(for: stroke.points, in: rect))
        context.stroke(
            path,
            with: .color(stroke.color.swiftUIColor),
            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
        )
    }

    private func drawRectangle(
        _ shape: ShapeAnnotation,
        in context: inout GraphicsContext,
        rect: CGRect,
        minSide: CGFloat
    ) {
        let p1 = ImageAnnotationRenderer.point(from: shape.start, in: rect)
        let p2 = ImageAnnotationRenderer.point(from: shape.end, in: rect)
        let box = CGRect(
            x: min(p1.x, p2.x),
            y: min(p1.y, p2.y),
            width: abs(p2.x - p1.x),
            height: abs(p2.y - p1.y)
        )
        guard box.width > 1, box.height > 1 else { return }
        let lineWidth = max(2.5, shape.lineWidthRatio * minSide)
        let cornerRadius = min(lineWidth * 1.5, min(box.width, box.height) / 4)
        let path = Path(roundedRect: box, cornerRadius: cornerRadius)
        context.stroke(
            path,
            with: .color(shape.color.swiftUIColor),
            style: StrokeStyle(lineWidth: lineWidth, lineJoin: .round)
        )
    }

    private func drawArrow(
        _ shape: ShapeAnnotation,
        in context: inout GraphicsContext,
        rect: CGRect,
        minSide: CGFloat
    ) {
        let start = ImageAnnotationRenderer.point(from: shape.start, in: rect)
        let end = ImageAnnotationRenderer.point(from: shape.end, in: rect)
        let length = hypot(end.x - start.x, end.y - start.y)
        guard length > 4 else { return }

        let lineWidth = max(2.5, shape.lineWidthRatio * minSide)
        let headLength = min(max(lineWidth * 3.8, 14), length * 0.45)
        let head = ImageAnnotationRenderer.arrowHeadPoints(start: start, end: end, headLength: headLength)

        var path = Path()
        path.move(to: start)
        path.addLine(to: end)
        path.move(to: head.left)
        path.addLine(to: end)
        path.addLine(to: head.right)

        context.stroke(
            path,
            with: .color(shape.color.swiftUIColor),
            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
        )
    }

    // MARK: - Text Overlay (draggable & tappable to edit)

    private func textAnnotationsOverlay(canvasSize: CGSize) -> some View {
        let rect = CGRect(origin: .zero, size: canvasSize)
        let minSide = min(canvasSize.width, canvasSize.height)

        return ZStack(alignment: .topLeading) {
            ForEach(elements) { element in
                if case .text(let label) = element {
                    let point = ImageAnnotationRenderer.point(from: label.position, in: rect)
                    let fontSize = max(14, label.fontSizeRatio * minSide)
                    let backdrop = label.color.textBackdropRGBA

                    Text(label.text)
                        .font(.system(size: fontSize, weight: .semibold))
                        .foregroundStyle(label.color.swiftUIColor)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, fontSize * 0.45)
                        .padding(.vertical, fontSize * 0.25)
                        .background(
                            Color(
                                red: backdrop.r,
                                green: backdrop.g,
                                blue: backdrop.b,
                                opacity: backdrop.a
                            )
                        )
                        .clipShape(.rect(cornerRadius: fontSize * 0.35))
                        .position(point)
                        .onTapGesture {
                            editingTextID = label.id
                            pendingTextPosition = label.position
                            draftText = label.text
                            selectedColor = label.color
                            isPresentingTextPrompt = true
                        }
                        .gesture(
                            DragGesture(minimumDistance: 2)
                                .onChanged { value in
                                    let normalized = ImageAnnotationRenderer.normalizedPoint(
                                        from: value.location,
                                        in: rect
                                    )
                                    updateTextPosition(id: label.id, to: normalized)
                                }
                        )
                }
            }
        }
    }

    // MARK: - Drawing Gesture

    private func drawingGesture(canvasSize: CGSize) -> some Gesture {
        let rect = CGRect(origin: .zero, size: canvasSize)

        return DragGesture(minimumDistance: 0)
            .onChanged { value in
                let normalized = ImageAnnotationRenderer.normalizedPoint(from: value.location, in: rect)
                switch selectedTool {
                case .pen:
                    if activeStroke == nil {
                        activeStroke = StrokeAnnotation(points: [normalized], color: selectedColor)
                    } else {
                        activeStroke?.points.append(normalized)
                    }
                case .mosaic:
                    if activeMosaic == nil {
                        activeMosaic = MosaicStrokeAnnotation(points: [normalized])
                    } else {
                        activeMosaic?.points.append(normalized)
                    }
                case .rectangle, .arrow:
                    let start = ImageAnnotationRenderer.normalizedPoint(from: value.startLocation, in: rect)
                    activeShape = (
                        tool: selectedTool,
                        shape: ShapeAnnotation(start: start, end: normalized, color: selectedColor)
                    )
                case .text:
                    break
                }
            }
            .onEnded { value in
                let normalized = ImageAnnotationRenderer.normalizedPoint(from: value.location, in: rect)
                switch selectedTool {
                case .pen:
                    if let stroke = activeStroke, !stroke.points.isEmpty {
                        elements.append(.stroke(stroke))
                    }
                    activeStroke = nil
                case .mosaic:
                    if let mosaic = activeMosaic, !mosaic.points.isEmpty {
                        elements.append(.mosaic(mosaic))
                    }
                    activeMosaic = nil
                case .rectangle:
                    if let shape = activeShape?.shape {
                        let dx = abs(shape.end.x - shape.start.x)
                        let dy = abs(shape.end.y - shape.start.y)
                        if dx > 0.01 || dy > 0.01 {
                            elements.append(.rectangle(shape))
                        }
                    }
                    activeShape = nil
                case .arrow:
                    if let shape = activeShape?.shape {
                        let distance = hypot(shape.end.x - shape.start.x, shape.end.y - shape.start.y)
                        if distance > 0.015 {
                            elements.append(.arrow(shape))
                        }
                    }
                    activeShape = nil
                case .text:
                    editingTextID = nil
                    pendingTextPosition = normalized
                    draftText = ""
                    isPresentingTextPrompt = true
                }
            }
    }

    // MARK: - Bottom Toolbar

    private var bottomToolbar: some View {
        VStack(spacing: 12) {
            if selectedTool.usesColor {
                HStack(spacing: 14) {
                    ForEach(AnnotationColor.allCases) { color in
                        Button {
                            selectedColor = color
                        } label: {
                            Circle()
                                .fill(color.swiftUIColor)
                                .frame(width: 24, height: 24)
                                .overlay {
                                    Circle()
                                        .strokeBorder(
                                            selectedColor == color ? Color.white : Color.white.opacity(0.35),
                                            lineWidth: selectedColor == color ? 2.5 : 1
                                        )
                                }
                                .scaleEffect(selectedColor == color ? 1.12 : 1.0)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(color.rawValue)
                    }
                }
                .padding(.top, 10)
            }

            HStack(spacing: 8) {
                ForEach(AnnotationTool.allCases) { tool in
                    Button {
                        selectedTool = tool
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: tool.symbolName)
                                .font(.system(size: 18, weight: .medium))
                                .frame(height: 22)
                            Text(tool.localised)
                                .font(.caption2.weight(.medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(selectedTool == tool ? Color.white : Color.white.opacity(0.6))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            selectedTool == tool
                                ? Color.white.opacity(0.18)
                                : Color.clear
                        )
                        .clipShape(.rect(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, selectedTool.usesColor ? 0 : 10)
            .padding(.bottom, 10)
        }
        .background(Color(white: 0.08))
    }

    // MARK: - Actions

    private func loadImages() {
        guard baseImage == nil else { return }
        if let normalized = ImageAnnotationRenderer.normalizedCGImage(from: originalData) {
            baseImage = normalized
            mosaicImage = ImageAnnotationRenderer.makeMosaicImage(from: normalized)
        }
    }

    private func commitTextAnnotation() {
        let trimmed = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            resetTextPrompt()
            return
        }

        if let editingTextID,
           let index = elements.firstIndex(where: { $0.id == editingTextID }),
           case .text(var existing) = elements[index] {
            existing.text = trimmed
            existing.color = selectedColor
            elements[index] = .text(existing)
        } else {
            let annotation = TextAnnotation(
                text: trimmed,
                position: pendingTextPosition,
                color: selectedColor
            )
            elements.append(.text(annotation))
        }
        resetTextPrompt()
    }

    private func updateTextPosition(id: UUID, to position: CGPoint) {
        guard let index = elements.firstIndex(where: { $0.id == id }),
              case .text(var existing) = elements[index] else {
            return
        }
        existing.position = position
        elements[index] = .text(existing)
    }

    private func resetTextPrompt() {
        editingTextID = nil
        draftText = ""
    }

    private func saveAndDismiss() {
        guard let baseImage else {
            dismiss()
            return
        }
        // If no annotations were added, preserve the original bytes untouched.
        guard !elements.isEmpty else {
            dismiss()
            return
        }
        isExporting = true
        if let rendered = ImageAnnotationRenderer.renderJPEGData(
            baseImage: baseImage,
            mosaicImage: mosaicImage,
            elements: elements
        ) {
            onSave(rendered)
        }
        isExporting = false
        dismiss()
    }
}
