import SwiftUI
import AppKit
import PDFKit

public struct PDFOrganizerEditorView: View {
    @State private var pdfPages: [PDFPageItem] = []
    @State private var selectedPageId: UUID? = nil
    @State private var statusMessage: String?
    @State private var statusIsError = false
    @State private var exportedURL: URL?
    @State private var isBusy = false
    @State private var documentName: String?
    // Rotation baked into each thumbnail at load time (PDFPage thumbnails already include page.rotation).
    @State private var thumbnailRotation: [UUID: Int] = [:]
    private let initialURL: URL?

    public init(initialURL: URL? = nil) {
        self.initialURL = initialURL
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Top Toolbar
            HStack(spacing: 12) {
                Image(systemName: "doc.on.doc.fill")
                    .font(.system(size: 24))
                    .foregroundColor(.red)

                VStack(alignment: .leading, spacing: 2) {
                    Text("PDF Organizer Studio")
                        .font(.system(size: 15, weight: .bold))

                    Text("\(pdfPages.count) pages loaded")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }

                Spacer()

                // Page Actions
                if isBusy {
                    ProgressView().controlSize(.small)
                }

                if let selectedId = selectedPageId,
                   let index = pdfPages.firstIndex(where: { $0.id == selectedId }) {
                    Button {
                        pdfPages.swapAt(index, index - 1)
                    } label: {
                        Image(systemName: "arrow.left")
                    }
                    .buttonStyle(.bordered)
                    .help("Move page earlier")
                    .disabled(index == 0)

                    Button {
                        pdfPages.swapAt(index, index + 1)
                    } label: {
                        Image(systemName: "arrow.right")
                    }
                    .buttonStyle(.bordered)
                    .help("Move page later")
                    .disabled(index == pdfPages.count - 1)

                    Button {
                        rotatePage(at: index, by: 90)
                    } label: {
                        Label("Rotate", systemImage: "rotate.right")
                    }
                    .buttonStyle(.bordered)

                    Button(role: .destructive) {
                        deletePage(at: index)
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.delete, modifiers: [])
                }

                Button("Add PDF...") {
                    addPDFPrompt()
                }
                .buttonStyle(.bordered)

                Button("Export PDF...") {
                    exportPDFPrompt()
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(pdfPages.isEmpty || isBusy)
            }
            .padding(14)
            .background(Color(NSColor.controlBackgroundColor))

            Divider()

            // Main Content Area: Thumbnails Grid
            if pdfPages.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "doc.text.fill")
                        .font(.system(size: 44))
                        .foregroundColor(.secondary.opacity(0.5))

                    Text("Drop a PDF here to reorder, rotate, or merge pages")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.secondary)

                    Button("Open PDF...") {
                        addPDFPrompt()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(NSColor.windowBackgroundColor))
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 180))], spacing: 16) {
                        ForEach(Array(pdfPages.enumerated()), id: \.element.id) { index, item in
                            VStack(spacing: 6) {
                                ZStack(alignment: .topTrailing) {
                                    Image(nsImage: item.thumbnail)
                                        .resizable()
                                        .aspectRatio(contentMode: .fit)
                                        .frame(height: 180)
                                        .rotationEffect(.degrees(Double(item.rotation - thumbnailRotation[item.id, default: item.rotation])))
                                        .background(Color.white)
                                        .clipShape(RoundedRectangle(cornerRadius: 6))
                                        .shadow(color: .black.opacity(0.2), radius: 6, y: 2)

                                    Text("\(index + 1)")
                                        .font(.system(size: 10, weight: .bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(.ultraThinMaterial)
                                        .clipShape(Capsule())
                                        .padding(6)
                                }
                                .padding(4)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(selectedPageId == item.id ? Color.red : Color.clear, lineWidth: 3)
                                )
                                .onTapGesture {
                                    selectedPageId = item.id
                                }

                                Text("Page \(index + 1)")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                    .padding(20)
                }
                .background(Color(NSColor.windowBackgroundColor))
            }

            if let msg = statusMessage {
                HStack {
                    Text(msg)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(statusIsError ? .red : .green)
                    Spacer()
                    if let url = exportedURL, !statusIsError {
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                        .controlSize(.small)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color(NSColor.controlBackgroundColor))
            }
        }
        .frame(minWidth: 700, minHeight: 500)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDrop(providers)
            return true
        }
        .onAppear {
            if let url = initialURL {
                loadPDFs([url])
            }
        }
    }

    /// Loads in order, rendering thumbnails off the main actor so big PDFs don't freeze the window.
    private func loadPDFs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        isBusy = true
        Task {
            var unreadable: [String] = []
            for url in urls {
                let pages = await Task.detached { PDFProcessor.loadPages(from: url) }.value
                if pages.isEmpty {
                    unreadable.append(url.lastPathComponent)
                    continue
                }
                for page in pages {
                    thumbnailRotation[page.id] = page.rotation
                }
                pdfPages.append(contentsOf: pages)
                if documentName == nil {
                    documentName = url.deletingPathExtension().lastPathComponent
                }
            }
            isBusy = false
            if !unreadable.isEmpty {
                statusIsError = true
                statusMessage = "Could not open \(unreadable.joined(separator: ", ")) (damaged, empty or password-protected)."
            }
        }
    }

    private func addPDFPrompt() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            loadPDFs(panel.urls)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) {
        Task {
            var urls: [URL] = []
            for p in providers {
                if let item = try? await p.loadItem(forTypeIdentifier: "public.file-url"),
                   let data = item as? Data,
                   let url = URL(dataRepresentation: data, relativeTo: nil),
                   url.pathExtension.lowercased() == "pdf" {
                    urls.append(url)
                }
            }
            loadPDFs(urls)
        }
    }

    private func rotatePage(at index: Int, by degrees: Int) {
        var page = pdfPages[index]
        page.rotation = (page.rotation + degrees) % 360
        pdfPages[index] = page
    }

    private func deletePage(at index: Int) {
        pdfPages.remove(at: index)
        selectedPageId = nil
    }

    private func exportPDFPrompt() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "\(documentName ?? "Document") (Organized).pdf"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let pages = pdfPages
        isBusy = true
        Task {
            do {
                // Write to a temporary file first, then swap it in: the destination may be one of the
                // source PDFs whose pages are still being read while writing.
                try await Task.detached {
                    let fm = FileManager.default
                    let tempDir = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
                    let tempURL = tempDir.appendingPathComponent(url.lastPathComponent)
                    try PDFProcessor.exportDocument(from: pages, to: tempURL)
                    if fm.fileExists(atPath: url.path) {
                        _ = try fm.replaceItemAt(url, withItemAt: tempURL)
                    } else {
                        try fm.moveItem(at: tempURL, to: url)
                    }
                    try? fm.removeItem(at: tempDir)
                }.value
                statusIsError = false
                exportedURL = url
                statusMessage = "Exported \(pages.count) page(s) to \(url.lastPathComponent)."
                SoundManager.shared.playActionComplete()
            } catch {
                statusIsError = true
                statusMessage = "Export failed: \(error.localizedDescription)"
            }
            isBusy = false
        }
    }
}
