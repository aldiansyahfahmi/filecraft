import SwiftUI
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins

private struct PhotoAdjustments: Equatable, Sendable {
    var brightness: Double = 0.0     // -0.5 .. 0.5
    var contrast: Double = 1.0       // 0.5 .. 1.8
    var saturation: Double = 1.0     // 0.0 .. 2.0
    var rotationDegrees: Double = 0.0
    var isFlippedHorizontal: Bool = false
    var isFlippedVertical: Bool = false
}

public struct PhotoEditorStudioView: View {
    public let imageURL: URL?
    @State private var sourceURL: URL?
    /// Full-resolution, orientation-applied pixels; only rendered on export.
    @State private var originalImage: CGImage?
    /// Downscaled copy the sliders work on.
    @State private var previewSource: CGImage?
    @State private var previewImage: NSImage?

    @State private var adjustments = PhotoAdjustments()

    @State private var isSaving: Bool = false
    @State private var saveSuccess: Bool = false
    @State private var errorMessage: String?

    private static let ciContext = CIContext()
    private static let previewMaxPixels: CGFloat = 1600

    public init(imageURL: URL?) {
        self.imageURL = imageURL
        _sourceURL = State(initialValue: imageURL)
    }

    public var body: some View {
        HStack(spacing: 0) {
            // Preview Canvas (Left)
            ZStack {
                Color(nsColor: .windowBackgroundColor).opacity(0.6)

                if let preview = previewImage {
                    Image(nsImage: preview)
                        .resizable()
                        .scaledToFit()
                        .padding(24)
                        .shadow(color: Color.black.opacity(0.18), radius: 16, y: 6)
                } else {
                    StudioEmptyState { urls in loadImage(from: urls.first) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                Task { loadImage(from: await StudioImageIO.droppedURLs(providers).first) }
                return true
            }

            Divider()

            // Inspector Controls (Right)
            VStack(alignment: .leading, spacing: 18) {
                // Header
                HStack {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundColor(.orange)
                    Text("Photo Adjustments")
                        .font(.system(size: 15, weight: .bold))
                    Spacer()
                    Button("Reset") {
                        adjustments = PhotoAdjustments()
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11))
                }

                Divider()

                // Sliders
                VStack(alignment: .leading, spacing: 14) {
                    sliderRow(title: "Brightness", value: $adjustments.brightness, range: -0.5...0.5)
                    sliderRow(title: "Contrast", value: $adjustments.contrast, range: 0.5...1.8)
                    sliderRow(title: "Saturation", value: $adjustments.saturation, range: 0.0...2.0)
                }

                Divider()

                // Orientation Controls
                VStack(alignment: .leading, spacing: 8) {
                    Text("Orientation")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)

                    HStack(spacing: 8) {
                        Button {
                            adjustments.rotationDegrees = (adjustments.rotationDegrees + 90.0).truncatingRemainder(dividingBy: 360.0)
                        } label: {
                            Label("Rotate 90°", systemImage: "rotate.right")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .help("Rotate 90° clockwise")

                        Button {
                            adjustments.isFlippedHorizontal.toggle()
                        } label: {
                            Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                        }
                        .buttonStyle(.bordered)
                        .help("Flip horizontally")
                        .accessibilityLabel("Flip horizontally")

                        Button {
                            adjustments.isFlippedVertical.toggle()
                        } label: {
                            Image(systemName: "arrow.up.and.down.righttriangle.up.righttriangle.down")
                        }
                        .buttonStyle(.bordered)
                        .help("Flip vertically")
                        .accessibilityLabel("Flip vertically")
                    }
                }

                Spacer()

                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 11))
                        .foregroundColor(.red)
                }

                // Save Action
                Button {
                    saveEditedImage()
                } label: {
                    HStack {
                        if isSaving {
                            ProgressView()
                                .scaleEffect(0.7)
                        } else if saveSuccess {
                            Image(systemName: "checkmark.circle.fill")
                        }
                        Text(saveSuccess ? "Saved!" : "Save Edited Photo")
                            .font(.system(size: 13, weight: .bold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .keyboardShortcut("s", modifiers: .command)
                .help("Save an edited copy next to the original (⌘S)")
                .disabled(originalImage == nil || isSaving)
            }
            .padding(18)
            .frame(width: 280)
            .background(Color(nsColor: .controlBackgroundColor))
        }
        .frame(minWidth: 760, minHeight: 520)
        .onAppear {
            if originalImage == nil { loadImage(from: sourceURL) }
        }
        .onChange(of: adjustments) { _ in
            saveSuccess = false
            updatePreview()
        }
    }

    private func sliderRow(title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Text(String(format: "%.2f", value.wrappedValue))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
            }
            Slider(value: value, in: range) {
                Text(title)
            }
        }
    }

    private func loadImage(from url: URL?) {
        guard let url else { return }
        guard let img = NSImage(contentsOf: url), let cg = StudioImageIO.cgImage(img) else {
            errorMessage = "Couldn't open \(url.lastPathComponent)."
            return
        }
        sourceURL = url
        originalImage = cg

        let scale = min(1, Self.previewMaxPixels / CGFloat(max(cg.width, cg.height)))
        let small = CIImage(cgImage: cg).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        previewSource = Self.ciContext.createCGImage(small, from: small.extent.integral) ?? cg

        adjustments = PhotoAdjustments()
        saveSuccess = false
        errorMessage = nil
        updatePreview()
    }

    private func updatePreview() {
        guard let source = previewSource,
              let cg = Self.render(source, adjustments) else { return }
        previewImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    nonisolated private static func render(_ source: CGImage, _ adj: PhotoAdjustments) -> CGImage? {
        // 1. Color Controls (Brightness, Contrast, Saturation)
        var output = CIImage(cgImage: source).applyingFilter("CIColorControls", parameters: [
            kCIInputBrightnessKey: adj.brightness,
            kCIInputContrastKey: adj.contrast,
            kCIInputSaturationKey: adj.saturation
        ])

        // 2. Rotate clockwise (CI is y-up, so negative angle), then flip in the rotated (on-screen) axes
        if adj.rotationDegrees != 0 {
            output = output.transformed(by: CGAffineTransform(rotationAngle: CGFloat(-adj.rotationDegrees * .pi / 180.0)))
        }
        if adj.isFlippedHorizontal {
            output = output.transformed(by: CGAffineTransform(scaleX: -1, y: 1))
        }
        if adj.isFlippedVertical {
            output = output.transformed(by: CGAffineTransform(scaleX: 1, y: -1))
        }

        // Rotation leaves float noise in the extent; round so we don't gain a transparent edge row.
        let e = output.extent
        let rect = CGRect(x: e.minX.rounded(), y: e.minY.rounded(), width: e.width.rounded(), height: e.height.rounded())
        let space = source.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return ciContext.createCGImage(output, from: rect, format: .RGBA8, colorSpace: space)
    }

    private func saveEditedImage() {
        guard let original = originalImage, let sourceURL else { return }
        let adj = adjustments
        isSaving = true
        saveSuccess = false
        errorMessage = nil

        Task {
            do {
                // Full-resolution render happens off the main thread; preview stays downscaled.
                guard let output = await Task.detached(priority: .userInitiated, operation: { Self.render(original, adj) }).value else {
                    throw CocoaError(.fileWriteUnknown)
                }
                _ = try await StudioImageIO.save(output, nextTo: sourceURL, suffix: "edited")
                saveSuccess = true
            } catch {
                errorMessage = "Save failed: \(error.localizedDescription)"
            }
            isSaving = false
        }
    }
}
