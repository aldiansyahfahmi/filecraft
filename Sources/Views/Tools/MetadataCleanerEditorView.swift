import SwiftUI
import AppKit
import ImageIO

private struct CleanResult: Identifiable {
    let id = UUID()
    let source: URL
    let output: URL?
    let removed: [String]
    let gpsStillPresent: Bool
    let error: String?
}

public struct MetadataCleanerEditorView: View {
    @State private var fileURLs: [URL]
    @State private var inspectedURL: URL?
    @State private var inspectedMetadata: [String: Any] = [:]
    @State private var cleaningReports: [CleanResult] = []
    @State private var isProcessing: Bool = false
    @State private var completionMessage: String?

    public init(initialURLs: [URL] = []) {
        _fileURLs = State(initialValue: initialURLs)
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 12) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 28))
                    .foregroundColor(.green)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Privacy & Metadata Cleaner")
                        .font(.system(size: 16, weight: .bold))

                    Text("Strip GPS locations, camera serials, and tracking tags from photos")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }

                Spacer()

                Button("Add Images...") {
                    selectFiles()
                }
                .buttonStyle(.bordered)
            }
            .padding(18)
            .background(Color(NSColor.controlBackgroundColor))

            Divider()

            // Main Content
            if fileURLs.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.system(size: 40))
                        .foregroundColor(.secondary.opacity(0.6))

                    Text("Drop images here to inspect and clean metadata")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(NSColor.windowBackgroundColor))
            } else {
                HSplitView {
                    // Left: File List
                    List(fileURLs, id: \.self) { url in
                        HStack {
                            Image(systemName: "photo")
                                .foregroundColor(.orange)
                            Text(url.lastPathComponent)
                                .font(.system(size: 12))
                            Spacer()
                        }
                        .contentShape(Rectangle())
                        .listRowBackground(inspectedURL == url ? Color.accentColor.opacity(0.2) : Color.clear)
                        .onTapGesture {
                            inspectFile(url)
                        }
                    }
                    .frame(minWidth: 200, maxWidth: 280)

                    // Right: Metadata Inspection & Results
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Metadata Inspection" + (inspectedURL.map { ": \($0.lastPathComponent)" } ?? ""))
                            .font(.system(size: 13, weight: .bold))
                            .lineLimit(1)

                        if inspectedMetadata.isEmpty {
                            Text(inspectedURL == nil ? "Select an image to inspect its metadata tags." : "No readable image metadata in this file.")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        } else {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 8) {
                                    ForEach(inspectedMetadata.keys.sorted(), id: \.self) { key in
                                        HStack(alignment: .top) {
                                            Text(key)
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundColor(.orange)
                                                .frame(width: 130, alignment: .leading)

                                            Text("\(String(describing: inspectedMetadata[key] ?? ""))")
                                                .font(.system(size: 11, design: .monospaced))
                                                .foregroundColor(.primary)
                                                .lineLimit(2)

                                            Spacer()
                                        }
                                        Divider()
                                    }
                                }
                            }
                            .frame(maxHeight: 240)
                        }

                        if !cleaningReports.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Cleaned Results (click to inspect the cleaned copy):")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundColor(.green)

                                ScrollView {
                                    VStack(alignment: .leading, spacing: 4) {
                                        ForEach(cleaningReports) { result in
                                            resultRow(result)
                                        }
                                    }
                                }
                                .frame(maxHeight: 120)
                            }
                        }

                        Spacer()

                        // Action Buttons
                        HStack {
                            if let msg = completionMessage {
                                Text(msg)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(cleaningReports.contains { $0.error != nil || $0.gpsStillPresent } ? .orange : .green)
                            }

                            Spacer()

                            if isProcessing {
                                ProgressView().controlSize(.small)
                            } else if cleaningReports.contains(where: { $0.output != nil }) {
                                Button("Show in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting(cleaningReports.compactMap(\.output))
                                }
                            }

                            Button {
                                cleanAllFiles()
                            } label: {
                                HStack {
                                    Image(systemName: "sparkles")
                                    Text("Strip All Metadata")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.green)
                            .controlSize(.large)
                            .disabled(fileURLs.isEmpty || isProcessing)
                        }
                    }
                    .padding(16)
                    .frame(minWidth: 340)
                }
            }
        }
        .frame(minWidth: 680, minHeight: 460)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDrop(providers)
            return true
        }
        .onAppear {
            if let first = fileURLs.first {
                inspectFile(first)
            }
        }
    }

    @ViewBuilder
    private func resultRow(_ result: CleanResult) -> some View {
        Group {
            if let err = result.error {
                Text("✗ \(result.source.lastPathComponent): \(err)")
                    .foregroundColor(.red)
            } else if result.gpsStillPresent {
                Text("⚠ \(result.source.lastPathComponent): GPS data still present in the cleaned copy!")
                    .foregroundColor(.orange)
            } else {
                Text("✓ \(result.source.lastPathComponent): " + (result.removed.isEmpty ? "no metadata found" : "removed \(result.removed.joined(separator: ", "))") + " · GPS verified absent")
                    .foregroundColor(.secondary)
            }
        }
        .font(.system(size: 11))
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(Rectangle())
        .onTapGesture {
            if let out = result.output { inspectFile(out) }
        }
    }

    private func inspectFile(_ url: URL) {
        inspectedURL = url
        inspectedMetadata = MetadataCleaner.inspect(fileURL: url)
    }

    private func selectFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            fileURLs.append(contentsOf: panel.urls)
            if let first = panel.urls.first {
                inspectFile(first)
            }
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) {
        Task {
            var urls: [URL] = []
            for p in providers {
                if let item = try? await p.loadItem(forTypeIdentifier: "public.file-url"),
                   let data = item as? Data,
                   let url = URL(dataRepresentation: data, relativeTo: nil) {
                    urls.append(url)
                }
            }
            await MainActor.run {
                fileURLs.append(contentsOf: urls)
                if let first = urls.first {
                    inspectFile(first)
                }
            }
        }
    }

    private func cleanAllFiles() {
        let savePanel = NSOpenPanel()
        savePanel.canChooseDirectories = true
        savePanel.canChooseFiles = false
        savePanel.canCreateDirectories = true
        savePanel.prompt = "Choose Destination Folder"

        guard savePanel.runModal() == .OK, let destFolder = savePanel.url else { return }

        let inputs = fileURLs
        isProcessing = true
        completionMessage = nil
        cleaningReports = []

        Task {
            // Off the main actor: re-encoding many photos can take a while.
            let results = await Task.detached {
                inputs.map { url -> CleanResult in
                    let outURL = ToolRunner.uniqueURL(destFolder.appendingPathComponent("Cleaned_" + url.lastPathComponent))
                    do {
                        let report = try MetadataCleaner.cleanImage(inputURL: url, outputURL: outURL)
                        // Verify by reading the written file back rather than trusting the report.
                        let gpsLeft = MetadataCleaner.inspect(fileURL: outURL)[kCGImagePropertyGPSDictionary as String] != nil
                        return CleanResult(source: url, output: outURL, removed: report.strippedKeys, gpsStillPresent: gpsLeft, error: nil)
                    } catch {
                        return CleanResult(source: url, output: nil, removed: [], gpsStillPresent: false, error: error.localizedDescription)
                    }
                }
            }.value

            cleaningReports = results
            isProcessing = false
            let cleaned = results.filter { $0.error == nil }.count
            let failed = results.count - cleaned
            completionMessage = "Cleaned \(cleaned) file(s) to \(destFolder.lastPathComponent)" + (failed > 0 ? ", \(failed) failed." : ".")
            if cleaned > 0 {
                SoundManager.shared.playActionComplete()
            }
        }
    }
}
