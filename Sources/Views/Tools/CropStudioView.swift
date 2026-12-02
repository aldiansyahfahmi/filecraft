import SwiftUI
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

public enum CropAspectRatio: String, CaseIterable, Identifiable {
    case freeform = "Freeform"
    case square = "1:1 Square"
    case fourThree = "4:3 Classic"
    case sixteenNine = "16:9 Wide"
    case nineSixteen = "9:16 Story"

    public var id: String { rawValue }

    public var ratio: CGFloat? {
        switch self {
        case .freeform: return nil
        case .square: return 1.0
        case .fourThree: return 4.0 / 3.0
        case .sixteenNine: return 16.0 / 9.0
        case .nineSixteen: return 9.0 / 16.0
        }
    }
}

public struct CropStudioView: View {
    public let imageURL: URL?
    @State private var sourceURL: URL?
    @State private var originalImage: NSImage?

    // Normalized Crop Rect (0.0 .. 1.0, top-left origin, relative to the displayed/oriented image)
    @State private var cropRect: CGRect = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
    @State private var selectedRatio: CropAspectRatio = .freeform

    @State private var isSaving: Bool = false
    @State private var saveSuccess: Bool = false
    @State private var errorMessage: String?

    public init(imageURL: URL?) {
        self.imageURL = imageURL
        _sourceURL = State(initialValue: imageURL)
    }

    public var body: some View {
        HStack(spacing: 0) {
            // Interactive Crop View (Left)
            GeometryReader { geo in
                ZStack {
                    Color(nsColor: .windowBackgroundColor).opacity(0.6)

                    if let img = originalImage {
                        let fittedSize = aspectFitSize(imageSize: img.size, containerSize: geo.size)

                        ZStack {
                            Image(nsImage: img)
                                .resizable()
                                .frame(width: fittedSize.width, height: fittedSize.height)

                            // Semi-transparent overlay with crop cutout
                            CropBoxOverlay(
                                cropRect: $cropRect,
                                containerSize: fittedSize,
                                ratio: selectedRatio.ratio
                            )
                        }
                        .frame(width: fittedSize.width, height: fittedSize.height)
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

            // Controls Sidebar (Right)
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Image(systemName: "crop")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundColor(.orange)
                    Text("Crop Image")
                        .font(.system(size: 15, weight: .bold))
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Text("Aspect Ratio Presets")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)

                    ForEach(CropAspectRatio.allCases) { preset in
                        Button {
                            selectedRatio = preset
                            applyRatio(preset)
                        } label: {
                            HStack {
                                Text(preset.rawValue)
                                    .font(.system(size: 12))
                                Spacer()
                                if selectedRatio == preset {
                                    Image(systemName: "checkmark")
                                        .foregroundColor(.orange)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(selectedRatio == preset ? Color.orange.opacity(0.15) : Color.clear)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }

                Divider()

                Button("Reset to Full") {
                    cropRect = CGRect(x: 0, y: 0, width: 1, height: 1)
                    selectedRatio = .freeform
                }
                .buttonStyle(.bordered)
                .font(.system(size: 11))

                Spacer()

                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 11))
                        .foregroundColor(.red)
                }

                Button {
                    saveCroppedImage()
                } label: {
                    HStack {
                        if isSaving {
                            ProgressView()
                                .scaleEffect(0.7)
                        } else if saveSuccess {
                            Image(systemName: "checkmark.circle.fill")
                        }
                        Text(saveSuccess ? "Saved!" : "Crop & Save")
                            .font(.system(size: 13, weight: .bold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .keyboardShortcut("s", modifiers: .command)
                .help("Save the cropped image next to the original (⌘S)")
                .disabled(originalImage == nil || isSaving)
            }
            .padding(18)
            .frame(width: 250)
            .background(Color(nsColor: .controlBackgroundColor))
        }
        .frame(minWidth: 740, minHeight: 500)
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
        cropRect = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        selectedRatio = .freeform
        saveSuccess = false
        errorMessage = nil
    }

    private func applyRatio(_ preset: CropAspectRatio) {
        guard let r = preset.ratio, let img = originalImage else { return }
        let imgAspect = img.size.width / max(1, img.size.height)

        var newW: CGFloat = 0.8
        var newH: CGFloat = 0.8

        if r > imgAspect {
            newW = 0.85
            newH = (newW / r) * imgAspect
        } else {
            newH = 0.85
            newW = (newH * r) / imgAspect
        }

        let newX = max(0, (1.0 - newW) / 2.0)
        let newY = max(0, (1.0 - newH) / 2.0)
        self.cropRect = CGRect(x: newX, y: newY, width: newW, height: newH)
    }

    private func aspectFitSize(imageSize: CGSize, containerSize: CGSize) -> CGSize {
        let maxW = max(1, containerSize.width - 48)
        let maxH = max(1, containerSize.height - 48)
        let scale = min(maxW / max(1, imageSize.width), maxH / max(1, imageSize.height))
        return CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
    }

    private func saveCroppedImage() {
        guard let sourceURL, let original = originalImage,
              let cgImg = StudioImageIO.cgImage(original) else { return }

        let imgW = CGFloat(cgImg.width)
        let imgH = CGFloat(cgImg.height)

        // CGImage.cropping uses top-left pixel origin, same as the normalized SwiftUI rect.
        let pixelCrop = CGRect(
            x: cropRect.origin.x * imgW,
            y: cropRect.origin.y * imgH,
            width: cropRect.size.width * imgW,
            height: cropRect.size.height * imgH
        ).integral.intersection(CGRect(x: 0, y: 0, width: imgW, height: imgH))

        guard let croppedCG = cgImg.cropping(to: pixelCrop) else {
            errorMessage = "Couldn't crop this image."
            return
        }

        isSaving = true
        saveSuccess = false
        errorMessage = nil
        Task {
            do {
                _ = try await StudioImageIO.save(croppedCG, nextTo: sourceURL, suffix: "cropped")
                saveSuccess = true
            } catch {
                errorMessage = "Save failed: \(error.localizedDescription)"
            }
            isSaving = false
        }
    }
}

// MARK: - Crop Box Overlay
private struct CropBoxOverlay: View {
    @Binding var cropRect: CGRect
    let containerSize: CGSize
    /// Pixel aspect ratio (w/h) to keep while resizing; nil = freeform.
    let ratio: CGFloat?

    @State private var dragStartRect: CGRect?
    private let minSize: CGFloat = 0.05

    private enum Corner: CaseIterable { case topLeft, topRight, bottomLeft, bottomRight }

    var body: some View {
        let x = cropRect.origin.x * containerSize.width
        let y = cropRect.origin.y * containerSize.height
        let w = cropRect.size.width * containerSize.width
        let h = cropRect.size.height * containerSize.height

        ZStack(alignment: .topLeading) {
            // Darkened backdrop outside crop box
            Color.black.opacity(0.4)
                .mask(
                    Rectangle()
                        .overlay(
                            Rectangle()
                                .frame(width: w, height: h)
                                .position(x: x + w / 2, y: y + h / 2)
                                .blendMode(.destinationOut)
                        )
                )
                .allowsHitTesting(false)

            // Crop Box with Grid & Handles
            ZStack {
                Rectangle()
                    .stroke(Color.white, lineWidth: 2)

                // Grid Lines
                VStack {
                    Divider().background(Color.white.opacity(0.4))
                    Spacer()
                    Divider().background(Color.white.opacity(0.4))
                }
                .padding(.vertical, h / 3)

                HStack {
                    Divider().background(Color.white.opacity(0.4))
                    Spacer()
                    Divider().background(Color.white.opacity(0.4))
                }
                .padding(.horizontal, w / 3)
            }
            .frame(width: w, height: h)
            .contentShape(Rectangle())
            .offset(x: x, y: y)
            .gesture(
                DragGesture()
                    .onChanged { value in
                        // translation is cumulative, so offset from the rect at drag start
                        let start = dragStartRect ?? cropRect
                        dragStartRect = start
                        let newX = start.origin.x + value.translation.width / containerSize.width
                        let newY = start.origin.y + value.translation.height / containerSize.height
                        cropRect.origin = CGPoint(
                            x: max(0, min(1.0 - start.width, newX)),
                            y: max(0, min(1.0 - start.height, newY))
                        )
                    }
                    .onEnded { _ in dragStartRect = nil }
            )

            ForEach(Corner.allCases, id: \.self) { corner in
                let isLeft = corner == .topLeft || corner == .bottomLeft
                let isTop = corner == .topLeft || corner == .topRight
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().stroke(Color.orange, lineWidth: 2))
                    .frame(width: 14, height: 14)
                    .position(x: isLeft ? x : x + w, y: isTop ? y : y + h)
                    .gesture(
                        DragGesture()
                            .onChanged { value in
                                let start = dragStartRect ?? cropRect
                                dragStartRect = start
                                cropRect = resized(start, isLeft: isLeft, isTop: isTop, translation: value.translation)
                            }
                            .onEnded { _ in dragStartRect = nil }
                    )
            }
        }
    }

    /// Moves one corner while the opposite one stays fixed, clamped to the image and to `ratio`.
    private func resized(_ start: CGRect, isLeft: Bool, isTop: Bool, translation: CGSize) -> CGRect {
        let anchorX = isLeft ? start.maxX : start.minX
        let anchorY = isTop ? start.maxY : start.minY
        let cornerX = (isLeft ? start.minX : start.maxX) + translation.width / containerSize.width
        let cornerY = (isTop ? start.minY : start.maxY) + translation.height / containerSize.height

        let maxW = isLeft ? anchorX : 1 - anchorX
        let maxH = isTop ? anchorY : 1 - anchorY
        var w = min(maxW, max(minSize, abs(cornerX - anchorX)))
        var h = min(maxH, max(minSize, abs(cornerY - anchorY)))

        if let ratio, containerSize.width > 0, containerSize.height > 0 {
            // normalized w/h that yields `ratio` in pixels
            let n = ratio * containerSize.height / containerSize.width
            h = w / n
            if h > maxH { h = maxH; w = h * n }
        }

        return CGRect(x: isLeft ? anchorX - w : anchorX, y: isTop ? anchorY - h : anchorY, width: w, height: h)
    }
}

// MARK: - Shared image studio plumbing
// ponytail: shared by the Crop/Redact/Annotation/PhotoEditor/Collage/Frame studios; lives here because those views own no common file.
enum StudioImageIO {
    /// Full-resolution pixels exactly as NSImage displays them (EXIF orientation already applied).
    static func cgImage(_ image: NSImage) -> CGImage? {
        image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    /// RGBA canvas at pixel size, keeping the source's RGB color space when possible.
    static func makeContext(width: Int, height: Int, colorSpace: CGColorSpace? = nil) -> CGContext? {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let preferred = colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? srgb
        for space in [preferred, srgb] {
            if let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                return ctx
            }
        }
        return nil
    }

    /// "photo-cropped.jpg", then "photo-cropped 2.jpg", … next to `source`. Falls back to PNG when ImageIO can't write the source format.
    static func outputURL(nextTo source: URL, suffix: String) -> URL {
        let dir = source.deletingLastPathComponent()
        let base = "\(source.deletingPathExtension().lastPathComponent)-\(suffix)"
        let ext = UTType(filenameExtension: source.pathExtension).map(isWritable) == true ? source.pathExtension : "png"
        var url = dir.appendingPathComponent("\(base).\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(base) \(n).\(ext)")
            n += 1
        }
        return url
    }

    private static func isWritable(_ type: UTType) -> Bool {
        (CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []).contains(type.identifier)
    }

    static func write(_ image: CGImage, to url: URL) throws {
        let type = UTType(filenameExtension: url.pathExtension) ?? .png
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
    }

    /// Encodes off the main thread, then reveals the file in Finder.
    @MainActor
    static func save(_ image: CGImage, nextTo source: URL, suffix: String) async throws -> URL {
        let url = outputURL(nextTo: source, suffix: suffix)
        try await Task.detached(priority: .userInitiated) { try write(image, to: url) }.value
        SoundManager.shared.playActionComplete()
        NSWorkspace.shared.activateFileViewerSelecting([url])
        return url
    }

    @MainActor
    static func openPanel(multiple: Bool = false) -> [URL] {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = multiple
        return panel.runModal() == .OK ? panel.urls : []
    }

    @MainActor
    static func droppedURLs(_ providers: [NSItemProvider]) async -> [URL] {
        var urls: [URL] = []
        for provider in providers {
            if let item = try? await provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier),
               let data = item as? Data,
               let url = URL(dataRepresentation: data, relativeTo: nil) {
                urls.append(url)
            }
        }
        return urls
    }
}

/// Empty canvas state: drop target hint plus an Open… button.
struct StudioEmptyState: View {
    var multiple = false
    let onOpen: ([URL]) -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "photo")
                .font(.system(size: 40))
                .foregroundColor(.secondary)
            Text(multiple ? "Drop images here" : "Drop an image here")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.secondary)
            Button(multiple ? "Choose Images…" : "Choose Image…") {
                let urls = StudioImageIO.openPanel(multiple: multiple)
                if !urls.isEmpty { onOpen(urls) }
            }
            .keyboardShortcut("o", modifiers: .command)
        }
    }
}
