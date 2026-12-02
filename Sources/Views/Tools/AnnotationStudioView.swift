import SwiftUI
import AppKit

public enum AnnotationToolType: String, CaseIterable, Identifiable {
    case arrow = "Arrow"
    case box = "Box"
    case text = "Text"
    case pen = "Pen"

    public var id: String { rawValue }

    public var icon: String {
        switch self {
        case .arrow: return "arrow.up.right"
        case .box: return "rectangle"
        case .text: return "textformat"
        case .pen: return "pencil.tip"
        }
    }
}

public struct AnnotationItem: Identifiable {
    public let id = UUID()
    public var type: AnnotationToolType
    public var startPoint: CGPoint
    public var endPoint: CGPoint
    public var points: [CGPoint] = []
    public var color: Color
    public var text: String = "Note"
    /// One on-screen point as a fraction of image width when drawn, so stroke/font scale with the export resolution.
    public var unit: CGFloat = 0.002
}

/// The two wing endpoints of an arrowhead at `tip`, coming from `tail`.
private func arrowHeadWings(from tail: CGPoint, to tip: CGPoint, length: CGFloat) -> (CGPoint, CGPoint) {
    let angle = atan2(tip.y - tail.y, tip.x - tail.x)
    let spread = CGFloat.pi / 7
    return (
        CGPoint(x: tip.x - length * cos(angle - spread), y: tip.y - length * sin(angle - spread)),
        CGPoint(x: tip.x - length * cos(angle + spread), y: tip.y - length * sin(angle + spread))
    )
}

public struct AnnotationStudioView: View {
    public let imageURL: URL?
    @State private var sourceURL: URL?
    @State private var originalImage: NSImage?

    @State private var selectedTool: AnnotationToolType = .arrow
    @State private var selectedColor: Color = .red
    @State private var textInput: String = "Note"
    @State private var annotations: [AnnotationItem] = []

    @State private var currentDrawing: AnnotationItem? = nil

    @State private var isSaving: Bool = false
    @State private var saveSuccess: Bool = false
    @State private var errorMessage: String?

    private let availableColors: [(name: String, color: Color)] = [
        ("Red", .red), ("Orange", .orange), ("Yellow", .yellow), ("Green", .green),
        ("Blue", .blue), ("White", .white), ("Black", .black)
    ]

    private let strokePoints: CGFloat = 3
    private let fontPoints: CGFloat = 16
    private let textPaddingPoints: CGFloat = 4

    public init(imageURL: URL?) {
        self.imageURL = imageURL
        _sourceURL = State(initialValue: imageURL)
    }

    public var body: some View {
        HStack(spacing: 0) {
            // Canvas (Left)
            GeometryReader { geo in
                ZStack {
                    Color(nsColor: .windowBackgroundColor).opacity(0.6)

                    if let img = originalImage {
                        let fitted = aspectFitSize(imageSize: img.size, containerSize: geo.size)

                        ZStack(alignment: .topLeading) {
                            Image(nsImage: img)
                                .resizable()
                                .frame(width: fitted.width, height: fitted.height)

                            // Render Completed Annotations
                            ForEach(annotations) { item in
                                renderAnnotation(item: item, containerSize: fitted)
                            }

                            // Render Active Drawing
                            if let cur = currentDrawing {
                                renderAnnotation(item: cur, containerSize: fitted)
                            }
                        }
                        .frame(width: fitted.width, height: fitted.height)
                        .contentShape(Rectangle())
                        .gesture(
                            // minimumDistance 0 so a plain click places text
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    let pStart = clamped(CGPoint(x: value.startLocation.x / fitted.width, y: value.startLocation.y / fitted.height))
                                    let pCur = clamped(CGPoint(x: value.location.x / fitted.width, y: value.location.y / fitted.height))
                                    let unit = 1 / max(1, fitted.width)

                                    if selectedTool == .pen {
                                        if currentDrawing == nil {
                                            currentDrawing = AnnotationItem(type: .pen, startPoint: pStart, endPoint: pCur, points: [pStart, pCur], color: selectedColor, unit: unit)
                                        } else {
                                            currentDrawing?.points.append(pCur)
                                            currentDrawing?.endPoint = pCur
                                        }
                                    } else {
                                        currentDrawing = AnnotationItem(type: selectedTool, startPoint: pStart, endPoint: pCur, color: selectedColor, text: textInput, unit: unit)
                                    }
                                }
                                .onEnded { _ in
                                    if let finished = currentDrawing {
                                        let dx = (finished.endPoint.x - finished.startPoint.x) * fitted.width
                                        let dy = (finished.endPoint.y - finished.startPoint.y) * fitted.height
                                        // drop accidental clicks (< 3pt) for shape tools and empty text
                                        let keep = finished.type == .text ? !finished.text.isEmpty : hypot(dx, dy) >= 3
                                        if keep { annotations.append(finished) }
                                    }
                                    currentDrawing = nil
                                }
                        )
                    } else {
                        StudioEmptyState { urls in loadImage(from: urls.first) }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                    Task { loadImage(from: await StudioImageIO.droppedURLs(providers).first) }
                    return true
                }
            }

            Divider()

            // Inspector (Right)
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Image(systemName: "pencil.and.outline")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundColor(.orange)
                    Text("Annotate Image")
                        .font(.system(size: 15, weight: .bold))
                }

                Divider()

                // Tool Pickers
                VStack(alignment: .leading, spacing: 8) {
                    Text("Tool")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)

                    HStack(spacing: 8) {
                        ForEach(AnnotationToolType.allCases) { tool in
                            Button {
                                selectedTool = tool
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: tool.icon)
                                        .font(.system(size: 16))
                                    Text(tool.rawValue)
                                        .font(.system(size: 10))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(selectedTool == tool ? Color.orange.opacity(0.18) : Color.clear)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(selectedTool == tool ? Color.orange : Color.gray.opacity(0.2), lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if selectedTool == .text {
                        TextField("Text", text: $textInput)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12))
                    }
                }

                // Colors
                VStack(alignment: .leading, spacing: 8) {
                    Text("Color")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)

                    HStack(spacing: 8) {
                        ForEach(availableColors, id: \.name) { entry in
                            let c = entry.color
                            Circle()
                                .fill(c)
                                .frame(width: 24, height: 24)
                                .overlay(
                                    Circle()
                                        .stroke(selectedColor == c ? Color.primary : Color.black.opacity(0.2), lineWidth: selectedColor == c ? 2 : 1)
                                )
                                .onTapGesture {
                                    selectedColor = c
                                }
                                .help(entry.name)
                                .accessibilityLabel(entry.name)
                                .accessibilityAddTraits(.isButton)
                        }
                    }
                }

                Divider()

                HStack {
                    Button("Undo") {
                        if !annotations.isEmpty {
                            annotations.removeLast()
                        }
                    }
                    .buttonStyle(.bordered)
                    .keyboardShortcut("z", modifiers: .command)
                    .help("Remove the last annotation (⌘Z)")
                    .disabled(annotations.isEmpty)

                    Button("Clear All") {
                        annotations.removeAll()
                    }
                    .buttonStyle(.bordered)
                    .disabled(annotations.isEmpty)
                }

                Spacer()

                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 11))
                        .foregroundColor(.red)
                }

                Button {
                    saveAnnotatedImage()
                } label: {
                    HStack {
                        if isSaving {
                            ProgressView().scaleEffect(0.7)
                        } else if saveSuccess {
                            Image(systemName: "checkmark.circle.fill")
                        }
                        Text(saveSuccess ? "Saved!" : "Save Annotated Photo")
                            .font(.system(size: 13, weight: .bold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .keyboardShortcut("s", modifiers: .command)
                .help("Save an annotated copy next to the original (⌘S)")
                .disabled(originalImage == nil || isSaving)
            }
            .padding(18)
            .frame(width: 260)
            .background(Color(nsColor: .controlBackgroundColor))
        }
        .frame(minWidth: 780, minHeight: 520)
        .onAppear {
            if originalImage == nil { loadImage(from: sourceURL) }
        }
    }

    private func loadImage(from url: URL?) {
        guard let url else { return }
        guard let img = NSImage(contentsOf: url) else {
            errorMessage = "Couldn't open \(url.lastPathComponent)."
            return
        }
        sourceURL = url
        originalImage = img
        annotations.removeAll()
        saveSuccess = false
        errorMessage = nil
    }

    private func clamped(_ p: CGPoint) -> CGPoint {
        CGPoint(x: max(0, min(1, p.x)), y: max(0, min(1, p.y)))
    }

    @ViewBuilder
    private func renderAnnotation(item: AnnotationItem, containerSize: CGSize) -> some View {
        let p1 = CGPoint(x: item.startPoint.x * containerSize.width, y: item.startPoint.y * containerSize.height)
        let p2 = CGPoint(x: item.endPoint.x * containerSize.width, y: item.endPoint.y * containerSize.height)
        let scale = item.unit * containerSize.width
        let lineWidth = strokePoints * scale
        let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)

        switch item.type {
        case .arrow:
            Path { path in
                path.move(to: p1)
                path.addLine(to: p2)
                let wings = arrowHeadWings(from: p1, to: p2, length: lineWidth * 5)
                path.move(to: wings.0)
                path.addLine(to: p2)
                path.addLine(to: wings.1)
            }
            .stroke(item.color, style: style)

        case .box:
            let minX = min(p1.x, p2.x)
            let minY = min(p1.y, p2.y)
            let w = abs(p2.x - p1.x)
            let h = abs(p2.y - p1.y)
            Rectangle()
                .stroke(item.color, lineWidth: lineWidth)
                .frame(width: w, height: h)
                .offset(x: minX, y: minY)

        case .pen:
            Path { path in
                if let first = item.points.first {
                    path.move(to: CGPoint(x: first.x * containerSize.width, y: first.y * containerSize.height))
                    for pt in item.points.dropFirst() {
                        path.addLine(to: CGPoint(x: pt.x * containerSize.width, y: pt.y * containerSize.height))
                    }
                }
            }
            .stroke(item.color, style: style)

        case .text:
            Text(item.text)
                .font(.system(size: fontPoints * scale, weight: .bold))
                .foregroundColor(item.color)
                .fixedSize()
                .padding(textPaddingPoints * scale)
                .background(RoundedRectangle(cornerRadius: textPaddingPoints * scale).fill(Color.black.opacity(0.6)))
                .offset(x: p1.x, y: p1.y)
        }
    }

    private func aspectFitSize(imageSize: CGSize, containerSize: CGSize) -> CGSize {
        let maxW = max(1, containerSize.width - 48)
        let maxH = max(1, containerSize.height - 48)
        let scale = min(maxW / max(1, imageSize.width), maxH / max(1, imageSize.height))
        return CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
    }

    private func saveAnnotatedImage() {
        guard let sourceURL,
              let original = originalImage,
              let cgImg = StudioImageIO.cgImage(original) else { return }

        let width = cgImg.width
        let height = cgImg.height

        guard let context = StudioImageIO.makeContext(width: width, height: height, colorSpace: cgImg.colorSpace) else {
            errorMessage = "Couldn't prepare the image for saving."
            return
        }

        // Draw original
        context.draw(cgImg, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.setLineCap(.round)
        context.setLineJoin(.round)

        // Normalized top-left coords -> CoreGraphics bottom-left pixel coords
        func px(_ p: CGPoint) -> CGPoint {
            CGPoint(x: p.x * CGFloat(width), y: (1.0 - p.y) * CGFloat(height))
        }

        // Draw annotations
        for item in annotations {
            // pixels per on-screen point when the item was drawn
            let scale = item.unit * CGFloat(width)
            let lineWidth = strokePoints * scale
            let nsColor = NSColor(item.color)
            context.setLineWidth(lineWidth)
            context.setStrokeColor(nsColor.cgColor)
            context.setFillColor(nsColor.cgColor)

            let p1 = px(item.startPoint)
            let p2 = px(item.endPoint)

            switch item.type {
            case .arrow:
                context.move(to: p1)
                context.addLine(to: p2)
                let wings = arrowHeadWings(from: p1, to: p2, length: lineWidth * 5)
                context.move(to: wings.0)
                context.addLine(to: p2)
                context.addLine(to: wings.1)
                context.strokePath()

            case .box:
                let minX = min(p1.x, p2.x)
                let minY = min(p1.y, p2.y)
                let w = abs(p2.x - p1.x)
                let h = abs(p2.y - p1.y)
                context.stroke(CGRect(x: minX, y: minY, width: w, height: h))

            case .pen:
                if let first = item.points.first {
                    context.move(to: px(first))
                    for pt in item.points.dropFirst() {
                        context.addLine(to: px(pt))
                    }
                    context.strokePath()
                }

            case .text:
                // Match the preview: label box's top-left corner at the click point.
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.boldSystemFont(ofSize: fontPoints * scale),
                    .foregroundColor: nsColor
                ]
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: item.text, attributes: attrs))
                var ascent: CGFloat = 0
                var descent: CGFloat = 0
                let textW = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
                let pad = textPaddingPoints * scale
                let box = CGRect(x: p1.x, y: p1.y - (ascent + descent + pad * 2),
                                 width: textW + pad * 2, height: ascent + descent + pad * 2)
                context.setFillColor(CGColor(gray: 0, alpha: 0.6))
                context.addPath(CGPath(roundedRect: box, cornerWidth: pad, cornerHeight: pad, transform: nil))
                context.fillPath()
                context.textPosition = CGPoint(x: box.minX + pad, y: box.minY + pad + descent)
                CTLineDraw(line, context)
            }
        }

        guard let outputCG = context.makeImage() else {
            errorMessage = "Couldn't render the annotated image."
            return
        }

        isSaving = true
        saveSuccess = false
        errorMessage = nil
        Task {
            do {
                _ = try await StudioImageIO.save(outputCG, nextTo: sourceURL, suffix: "annotated")
                saveSuccess = true
            } catch {
                errorMessage = "Save failed: \(error.localizedDescription)"
            }
            isSaving = false
        }
    }
}
