import SwiftUI
import AppKit

public struct RedactStudioView: View {
    public let imageURL: URL?
    @State private var sourceURL: URL?
    @State private var originalImage: NSImage?

    @State private var redactionBoxes: [CGRect] = []
    @State private var currentDragStart: CGPoint? = nil
    @State private var currentDragCurrent: CGPoint? = nil

    @State private var isSaving: Bool = false
    @State private var saveSuccess: Bool = false
    @State private var errorMessage: String?

    public init(imageURL: URL?) {
        self.imageURL = imageURL
        _sourceURL = State(initialValue: imageURL)
    }

    public var body: some View {
        HStack(spacing: 0) {
            // Interactive Redaction Canvas (Left)
            GeometryReader { geo in
                ZStack {
                    Color(nsColor: .windowBackgroundColor).opacity(0.6)

                    if let img = originalImage {
                        let fitted = aspectFitSize(imageSize: img.size, containerSize: geo.size)

                        ZStack(alignment: .topLeading) {
                            Image(nsImage: img)
                                .resizable()
                                .frame(width: fitted.width, height: fitted.height)

                            // Existing Redaction Boxes
                            ForEach(0..<redactionBoxes.count, id: \.self) { i in
                                let box = redactionBoxes[i]
                                Rectangle()
                                    .fill(Color.black)
                                    .frame(width: box.width * fitted.width, height: box.height * fitted.height)
                                    .offset(x: box.origin.x * fitted.width, y: box.origin.y * fitted.height)
                                    .overlay(
                                        Rectangle()
                                            .stroke(Color.white.opacity(0.3), lineWidth: 1)
                                            .frame(width: box.width * fitted.width, height: box.height * fitted.height)
                                            .offset(x: box.origin.x * fitted.width, y: box.origin.y * fitted.height)
                                    )
                            }

                            // Active Dragging Box
                            if let start = currentDragStart, let cur = currentDragCurrent {
                                let rect = normalizedRect(from: start, to: cur)
                                Rectangle()
                                    .fill(Color.black.opacity(0.85))
                                    .frame(width: rect.width * fitted.width, height: rect.height * fitted.height)
                                    .offset(x: rect.origin.x * fitted.width, y: rect.origin.y * fitted.height)
                                    .overlay(
                                        Rectangle()
                                            .stroke(Color.red, lineWidth: 1.5)
                                            .frame(width: rect.width * fitted.width, height: rect.height * fitted.height)
                                            .offset(x: rect.origin.x * fitted.width, y: rect.origin.y * fitted.height)
                                    )
                            }
                        }
                        .frame(width: fitted.width, height: fitted.height)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 4)
                                .onChanged { value in
                                    let normStart = CGPoint(x: value.startLocation.x / fitted.width, y: value.startLocation.y / fitted.height)
                                    let normCur = CGPoint(x: value.location.x / fitted.width, y: value.location.y / fitted.height)
                                    currentDragStart = normStart
                                    currentDragCurrent = normCur
                                }
                                .onEnded { value in
                                    if let start = currentDragStart, let cur = currentDragCurrent {
                                        let rect = normalizedRect(from: start, to: cur)
                                        if rect.width > 0.02 && rect.height > 0.02 {
                                            redactionBoxes.append(rect)
                                        }
                                    }
                                    currentDragStart = nil
                                    currentDragCurrent = nil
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

            // Sidebar Controls (Right)
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Image(systemName: "eye.slash.fill")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundColor(.orange)
                    Text("Redact Image")
                        .font(.system(size: 15, weight: .bold))
                }

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    Text("Instructions")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Click and drag over sensitive text, faces, or numbers on the photo to black them out.")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }

                Divider()

                Text("\(redactionBoxes.count) Redaction\(redactionBoxes.count == 1 ? "" : "s") Added")
                    .font(.system(size: 12, weight: .medium))

                HStack {
                    Button("Undo") {
                        if !redactionBoxes.isEmpty {
                            redactionBoxes.removeLast()
                        }
                    }
                    .buttonStyle(.bordered)
                    .keyboardShortcut("z", modifiers: .command)
                    .help("Remove the last redaction (⌘Z)")
                    .disabled(redactionBoxes.isEmpty)

                    Button("Clear All") {
                        redactionBoxes.removeAll()
                    }
                    .buttonStyle(.bordered)
                    .disabled(redactionBoxes.isEmpty)
                }

                Spacer()

                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 11))
                        .foregroundColor(.red)
                }

                Button {
                    saveRedactedImage()
                } label: {
                    HStack {
                        if isSaving {
                            ProgressView().scaleEffect(0.7)
                        } else if saveSuccess {
                            Image(systemName: "checkmark.circle.fill")
                        }
                        Text(saveSuccess ? "Saved!" : "Save Redacted Photo")
                            .font(.system(size: 13, weight: .bold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .keyboardShortcut("s", modifiers: .command)
                .help("Save a redacted copy next to the original (⌘S)")
                .disabled(originalImage == nil || isSaving)
            }
            .padding(18)
            .frame(width: 250)
            .background(Color(nsColor: .controlBackgroundColor))
        }
        .frame(minWidth: 760, minHeight: 520)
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
        redactionBoxes.removeAll()
        saveSuccess = false
        errorMessage = nil
    }

    private func normalizedRect(from p1: CGPoint, to p2: CGPoint) -> CGRect {
        // Clamp the points (not the size) so a drag past the edge can't extend the box beyond the image.
        let a = CGPoint(x: max(0, min(1, p1.x)), y: max(0, min(1, p1.y)))
        let b = CGPoint(x: max(0, min(1, p2.x)), y: max(0, min(1, p2.y)))
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    private func aspectFitSize(imageSize: CGSize, containerSize: CGSize) -> CGSize {
        let maxW = max(1, containerSize.width - 48)
        let maxH = max(1, containerSize.height - 48)
        let scale = min(maxW / max(1, imageSize.width), maxH / max(1, imageSize.height))
        return CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
    }

    private func saveRedactedImage() {
        guard let sourceURL,
              let original = originalImage,
              let cgImg = StudioImageIO.cgImage(original) else { return }

        let width = cgImg.width
        let height = cgImg.height

        guard let context = StudioImageIO.makeContext(width: width, height: height, colorSpace: cgImg.colorSpace) else {
            errorMessage = "Couldn't prepare the image for saving."
            return
        }

        // Draw original image
        context.draw(cgImg, in: CGRect(x: 0, y: 0, width: width, height: height))

        // Draw black redaction rectangles (in CoreGraphics, y is flipped from SwiftUI)
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        for box in redactionBoxes {
            let pixelX = box.origin.x * CGFloat(width)
            let pixelY = (1.0 - box.origin.y - box.size.height) * CGFloat(height)
            let pixelW = box.size.width * CGFloat(width)
            let pixelH = box.size.height * CGFloat(height)
            // .integral rounds outward so no anti-aliased edge pixels leak the content underneath
            context.fill(CGRect(x: pixelX, y: pixelY, width: pixelW, height: pixelH).integral)
        }

        guard let outputCG = context.makeImage() else {
            errorMessage = "Couldn't render the redacted image."
            return
        }

        // Fresh destination with no source metadata, so EXIF thumbnails/GPS of the original don't survive.
        isSaving = true
        saveSuccess = false
        errorMessage = nil
        Task {
            do {
                _ = try await StudioImageIO.save(outputCG, nextTo: sourceURL, suffix: "redacted")
                saveSuccess = true
            } catch {
                errorMessage = "Save failed: \(error.localizedDescription)"
            }
            isSaving = false
        }
    }
}
