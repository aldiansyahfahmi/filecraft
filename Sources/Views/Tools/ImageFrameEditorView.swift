import SwiftUI
import AppKit

public struct ImageFrameEditorView: View {
    @State private var sourceImage: NSImage?
    /// Downscaled copy (pixel-sized) re-rendered on every slider tick; full res only on export.
    @State private var previewSource: NSImage?
    @State private var selectedPreset: FrameGradientPreset = FrameGradientPreset.presets[0]
    @State private var padding: CGFloat = 48
    @State private var cornerRadius: CGFloat = 16
    @State private var shadowRadius: CGFloat = 24
    @State private var canvasRatio: FrameCanvasRatio = .auto
    @State private var renderedMockup: NSImage?
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    private static let previewMaxPixels: CGFloat = 1400

    public init(initialImage: NSImage? = nil) {
        _sourceImage = State(initialValue: initialImage)
    }

    public var body: some View {
        HStack(spacing: 0) {
            // Left: Live Canvas Preview
            VStack {
                if let mockup = renderedMockup {
                    Image(nsImage: mockup)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(24)
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "square.inset.filled")
                            .font(.system(size: 48))
                            .foregroundColor(.orange.opacity(0.8))

                        Text("Drop an image or choose a file")
                            .font(.system(size: 14, weight: .semibold))

                        Button("Select Image...") {
                            selectImagePrompt()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if let msg = errorMessage {
                    Text(msg)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.red)
                        .padding(.bottom, 8)
                } else if let msg = statusMessage {
                    Text(msg)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.green)
                        .padding(.bottom, 8)
                }
            }
            .frame(minWidth: 460)
            .background(Color(NSColor.windowBackgroundColor))
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                Task {
                    if let url = await StudioImageIO.droppedURLs(providers).first {
                        loadImage(from: url)
                    }
                }
                return true
            }

            Divider()

            // Right: Settings Sidebar
            VStack(alignment: .leading, spacing: 18) {
                Text("Mockup Frame Studio")
                    .font(.system(size: 16, weight: .bold))

                // Presets
                VStack(alignment: .leading, spacing: 8) {
                    Text("Background Preset")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.secondary)

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 44))], spacing: 8) {
                        ForEach(FrameGradientPreset.presets) { preset in
                            Circle()
                                .fill(
                                    LinearGradient(
                                        colors: preset.colors,
                                        startPoint: preset.startPoint,
                                        endPoint: preset.endPoint
                                    )
                                )
                                .frame(width: 36, height: 36)
                                .overlay(
                                    Circle()
                                        .stroke(Color.white, lineWidth: selectedPreset.id == preset.id ? 3 : 0)
                                )
                                .shadow(radius: 2)
                                .onTapGesture {
                                    selectedPreset = preset
                                    updateMockup()
                                }
                                .help(preset.name)
                                .accessibilityLabel(preset.name)
                                .accessibilityAddTraits(.isButton)
                        }
                    }
                }

                // Aspect Ratio
                VStack(alignment: .leading, spacing: 6) {
                    Text("Aspect Ratio")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.secondary)

                    Picker("", selection: $canvasRatio) {
                        ForEach(FrameCanvasRatio.allCases) { ratio in
                            Text(ratio.rawValue).tag(ratio)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: canvasRatio) { _ in
                        updateMockup()
                    }
                }

                // Controls: Padding, Corner, Shadow
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("Padding")
                            Spacer()
                            Text("\(Int(padding)) pt").foregroundColor(.secondary)
                        }
                        .font(.system(size: 11, weight: .medium))

                        Slider(value: $padding, in: 16...120, step: 4)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("Corner Radius")
                            Spacer()
                            Text("\(Int(cornerRadius)) pt").foregroundColor(.secondary)
                        }
                        .font(.system(size: 11, weight: .medium))

                        Slider(value: $cornerRadius, in: 0...48, step: 2)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("Shadow")
                            Spacer()
                            Text("\(Int(shadowRadius)) pt").foregroundColor(.secondary)
                        }
                        .font(.system(size: 11, weight: .medium))

                        Slider(value: $shadowRadius, in: 0...64, step: 2)
                    }
                }

                Spacer()

                // Export Button
                Button {
                    exportMockup()
                } label: {
                    HStack {
                        Image(systemName: "square.and.arrow.down.fill")
                        Text("Export Framed Image...")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.large)
                .keyboardShortcut("s", modifiers: .command)
                .help("Export the framed image as PNG (⌘S)")
                .disabled(renderedMockup == nil)
            }
            .padding(20)
            .frame(width: 280)
            .background(Color(NSColor.controlBackgroundColor))
        }
        .frame(minWidth: 760, minHeight: 520)
        .onAppear {
            makePreviewSource()
            updateMockup()
        }
        // live updates while dragging (Slider's editing callback only fires on press/release)
        .onChange(of: padding) { _ in updateMockup() }
        .onChange(of: cornerRadius) { _ in updateMockup() }
        .onChange(of: shadowRadius) { _ in updateMockup() }
    }

    /// Mockup of `source` (an NSImage whose point size == its pixel size). Slider values are in
    /// points of the original image, so they're scaled to keep the look identical at any resolution.
    private func mockup(from source: NSImage) -> NSImage? {
        guard let original = sourceImage, original.size.width > 0 else { return nil }
        let scale = source.size.width / original.size.width
        return ImageProcessor.generateMockup(
            sourceImage: source,
            gradientPreset: selectedPreset,
            padding: padding * scale,
            cornerRadius: cornerRadius * scale,
            shadowRadius: shadowRadius * scale,
            canvasRatio: canvasRatio
        )
    }

    private func updateMockup() {
        guard let source = previewSource ?? sourceImage else { return }
        renderedMockup = mockup(from: source)
    }

    private func makePreviewSource() {
        guard let img = sourceImage, let cg = StudioImageIO.cgImage(img) else {
            previewSource = nil
            return
        }
        let scale = min(1, Self.previewMaxPixels / CGFloat(max(cg.width, cg.height)))
        let w = Int((CGFloat(cg.width) * scale).rounded())
        let h = Int((CGFloat(cg.height) * scale).rounded())
        guard let ctx = StudioImageIO.makeContext(width: w, height: h, colorSpace: cg.colorSpace) else { return }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        previewSource = ctx.makeImage().map { NSImage(cgImage: $0, size: NSSize(width: w, height: h)) }
    }

    private func loadImage(from url: URL) {
        guard let img = NSImage(contentsOf: url) else {
            errorMessage = "Couldn't open \(url.lastPathComponent)."
            return
        }
        sourceImage = img
        statusMessage = nil
        errorMessage = nil
        makePreviewSource()
        updateMockup()
    }

    private func selectImagePrompt() {
        if let url = StudioImageIO.openPanel().first {
            loadImage(from: url)
        }
    }

    private func exportMockup() {
        guard let img = sourceImage, let cg = StudioImageIO.cgImage(img) else { return }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Mockup.png"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        // Render at the source's full pixel size, then rasterize 1 pt = 1 px
        // (NSImage.lockFocus would otherwise follow the screen's backing scale).
        let fullRes = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        guard let framed = mockup(from: fullRes),
              let ctx = StudioImageIO.makeContext(width: Int(framed.size.width.rounded()), height: Int(framed.size.height.rounded())) else {
            errorMessage = "Couldn't render the framed image."
            return
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        framed.draw(in: NSRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        NSGraphicsContext.restoreGraphicsState()

        do {
            guard let output = ctx.makeImage() else { throw CocoaError(.fileWriteUnknown) }
            try StudioImageIO.write(output, to: url)
            errorMessage = nil
            statusMessage = "Exported to \(url.lastPathComponent)!"
            SoundManager.shared.playActionComplete()
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            errorMessage = "Export failed: \(error.localizedDescription)"
        }
    }
}
