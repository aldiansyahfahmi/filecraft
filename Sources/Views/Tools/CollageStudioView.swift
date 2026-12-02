import SwiftUI
import AppKit

public struct CollageStudioView: View {
    public let imageURLs: [URL]
    @State private var sourceURLs: [URL] = []
    @State private var images: [NSImage] = []
    /// On-screen width of the collage preview, so exported spacing/corners match what's shown.
    @State private var previewWidth: CGFloat = 0
    @State private var spacing: CGFloat = 16
    @State private var cornerRadius: CGFloat = 12

    @State private var isSaving: Bool = false
    @State private var saveSuccess: Bool = false
    @State private var errorMessage: String?

    private let exportWidth: CGFloat = 1600
    private let backgroundGray: CGFloat = 0.95

    public init(imageURLs: [URL]) {
        self.imageURLs = imageURLs
    }

    public var body: some View {
        HStack(spacing: 0) {
            // Collage Preview (Left)
            ZStack {
                Color(nsColor: .windowBackgroundColor).opacity(0.6)

                if images.isEmpty {
                    StudioEmptyState(multiple: true) { addImages($0) }
                } else {
                    let columns = Array(repeating: GridItem(.flexible(), spacing: spacing), count: images.count > 2 ? 2 : images.count)

                    ScrollView {
                        // Mirrors the export: 4:3 aspect-fill cells, outer margin = spacing, light gray backdrop.
                        LazyVGrid(columns: columns, spacing: spacing) {
                            ForEach(0..<images.count, id: \.self) { i in
                                Color.clear
                                    .aspectRatio(4.0 / 3.0, contentMode: .fit)
                                    .overlay(
                                        Image(nsImage: images[i])
                                            .resizable()
                                            .scaledToFill()
                                    )
                                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
                            }
                        }
                        .padding(spacing)
                        .background(Color(white: backgroundGray))
                        .background(GeometryReader { g in
                            Color.clear
                                .onAppear { previewWidth = g.size.width }
                                .onChange(of: g.size.width) { previewWidth = $0 }
                        })
                        .padding(24)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                Task { addImages(await StudioImageIO.droppedURLs(providers)) }
                return true
            }

            Divider()

            // Inspector (Right)
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Image(systemName: "square.grid.2x2")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundColor(.orange)
                    Text("Photo Collage")
                        .font(.system(size: 15, weight: .bold))
                }

                Divider()

                HStack {
                    Text("\(images.count) Photo\(images.count == 1 ? "" : "s") Included")
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                    Button {
                        addImages(StudioImageIO.openPanel(multiple: true))
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.borderless)
                    .help("Add photos")
                    .accessibilityLabel("Add photos")
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Grid Spacing")
                            .font(.system(size: 12))
                        Spacer()
                        Text("\(Int(spacing)) pt")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                    Slider(value: $spacing, in: 0...40)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Corner Radius")
                            .font(.system(size: 12))
                        Spacer()
                        Text("\(Int(cornerRadius)) pt")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                    Slider(value: $cornerRadius, in: 0...32)
                }

                Spacer()

                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 11))
                        .foregroundColor(.red)
                }

                Button {
                    saveCollage()
                } label: {
                    HStack {
                        if isSaving {
                            ProgressView().scaleEffect(0.7)
                        } else if saveSuccess {
                            Image(systemName: "checkmark.circle.fill")
                        }
                        Text(saveSuccess ? "Saved!" : "Save Collage")
                            .font(.system(size: 13, weight: .bold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .keyboardShortcut("s", modifiers: .command)
                .help("Save the collage next to the first photo (⌘S)")
                .disabled(images.isEmpty || isSaving)
            }
            .padding(18)
            .frame(width: 250)
            .background(Color(nsColor: .controlBackgroundColor))
        }
        .frame(minWidth: 760, minHeight: 520)
        .onAppear {
            if images.isEmpty { addImages(imageURLs) }
        }
    }

    private func addImages(_ urls: [URL]) {
        var failed: [String] = []
        for url in urls {
            if let img = NSImage(contentsOf: url) {
                sourceURLs.append(url)
                images.append(img)
            } else {
                failed.append(url.lastPathComponent)
            }
        }
        errorMessage = failed.isEmpty ? nil : "Couldn't open \(failed.joined(separator: ", "))."
        saveSuccess = false
    }

    private func saveCollage() {
        guard let firstURL = sourceURLs.first, !images.isEmpty else { return }

        let totalW = exportWidth
        // Spacing/corner sliders are in preview points; scale them to export pixels.
        let scale = previewWidth > 0 ? totalW / previewWidth : 1
        let gap = spacing * scale
        let radius = cornerRadius * scale

        let colCount = images.count > 2 ? 2 : images.count
        let rowCount = (images.count + colCount - 1) / colCount

        let cellW = (totalW - (CGFloat(colCount + 1) * gap)) / CGFloat(colCount)
        let cellH = cellW * 0.75
        let totalH = (CGFloat(rowCount) * cellH) + (CGFloat(rowCount + 1) * gap)

        guard let context = StudioImageIO.makeContext(width: Int(totalW), height: Int(totalH.rounded())) else {
            errorMessage = "Couldn't prepare the collage."
            return
        }
        context.interpolationQuality = .high

        // Background
        context.setFillColor(CGColor(gray: backgroundGray, alpha: 1.0))
        context.fill(CGRect(x: 0, y: 0, width: totalW, height: totalH))

        // Draw cells
        for (i, img) in images.enumerated() {
            guard let cg = StudioImageIO.cgImage(img) else { continue }

            let col = i % colCount
            let row = i / colCount

            let x = gap + CGFloat(col) * (cellW + gap)
            // Flip Y for CoreGraphics
            let y = totalH - (gap + CGFloat(row + 1) * cellH + CGFloat(row) * gap)
            let rect = CGRect(x: x, y: y, width: cellW, height: cellH)

            // Aspect-fill: scale to cover the cell, centered, clipped (matches .scaledToFill in the preview)
            let fill = max(cellW / CGFloat(cg.width), cellH / CGFloat(cg.height))
            let drawW = CGFloat(cg.width) * fill
            let drawH = CGFloat(cg.height) * fill
            let drawRect = CGRect(x: rect.midX - drawW / 2, y: rect.midY - drawH / 2, width: drawW, height: drawH)

            context.saveGState()
            let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            context.addPath(path)
            context.clip()
            context.draw(cg, in: drawRect)
            context.restoreGState()
        }

        guard let outputCG = context.makeImage() else {
            errorMessage = "Couldn't render the collage."
            return
        }

        // "<first photo>-collage.jpg" next to the first photo
        let jpgSource = firstURL.deletingPathExtension().appendingPathExtension("jpg")
        isSaving = true
        saveSuccess = false
        errorMessage = nil
        Task {
            do {
                _ = try await StudioImageIO.save(outputCG, nextTo: jpgSource, suffix: "collage")
                saveSuccess = true
            } catch {
                errorMessage = "Save failed: \(error.localizedDescription)"
            }
            isSaving = false
        }
    }
}
