import SwiftUI
import AppKit

public struct MediaConverterEditorView: View {
    @State private var fileURLs: [URL]
    @State private var selectedFormat: ConversionFormat = .png
    @State private var compressionQuality: Double = 0.85
    @State private var isConverting: Bool = false
    @State private var progressText: String?
    @State private var failures: [String] = []
    @State private var outputURLs: [URL] = []
    @State private var conversionTask: Task<Void, Never>?

    public init(initialURLs: [URL] = []) {
        _fileURLs = State(initialValue: initialURLs)
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 12) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 26))
                    .foregroundColor(.orange)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Batch Media & Format Converter")
                        .font(.system(size: 15, weight: .bold))

                    Text("Fast local conversion between image and document formats")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }

                Spacer()

                Button("Add Files...") {
                    addFilesPrompt()
                }
                .buttonStyle(.bordered)
            }
            .padding(16)
            .background(Color(NSColor.controlBackgroundColor))

            Divider()

            // Main Layout
            HStack(spacing: 0) {
                // Left File List
                VStack {
                    if fileURLs.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "photo.stack")
                                .font(.system(size: 36))
                                .foregroundColor(.secondary.opacity(0.5))

                            Text("Drop files here to convert")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        List {
                            ForEach(fileURLs, id: \.self) { url in
                                HStack {
                                    Image(systemName: "doc.fill")
                                        .foregroundColor(.orange)
                                    Text(url.lastPathComponent)
                                        .font(.system(size: 12))
                                    Spacer()
                                    Button {
                                        fileURLs.removeAll(where: { $0 == url })
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 9))
                                            .foregroundColor(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .help("Remove from list")
                                    .disabled(isConverting)
                                }
                            }
                        }
                    }
                }
                .frame(minWidth: 260)
                .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                    handleDrop(providers)
                    return true
                }

                Divider()

                // Right Options
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Target Format")
                            .font(.system(size: 12, weight: .bold))

                        Picker("", selection: $selectedFormat) {
                            ForEach(ConversionFormat.allCases) { format in
                                Text(format.rawValue).tag(format)
                            }
                        }
                        .labelsHidden()
                    }

                    if selectedFormat == .jpeg || selectedFormat == .heic || selectedFormat == .webp {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Quality / Compression")
                                Spacer()
                                Text("\(Int(compressionQuality * 100))%").foregroundColor(.secondary)
                            }
                            .font(.system(size: 11, weight: .medium))

                            Slider(value: $compressionQuality, in: 0.1...1.0, step: 0.05)
                        }
                    }

                    Spacer()

                    if let prog = progressText {
                        Text(prog)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.orange)
                    }

                    if !failures.isEmpty {
                        ScrollView {
                            Text(failures.joined(separator: "\n"))
                                .font(.system(size: 10))
                                .foregroundColor(.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(maxHeight: 80)
                    }

                    if isConverting {
                        Button("Cancel") {
                            conversionTask?.cancel()
                        }
                        .keyboardShortcut(.cancelAction)
                    } else if !outputURLs.isEmpty {
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting(outputURLs)
                        }
                    }

                    Button {
                        startConversion()
                    } label: {
                        HStack {
                            if isConverting {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "bolt.fill")
                            }
                            Text("Convert \(fileURLs.count) Files")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.large)
                    .disabled(fileURLs.isEmpty || isConverting)
                }
                .padding(18)
                .frame(width: 250)
                .background(Color(NSColor.controlBackgroundColor))
            }
        }
        .frame(minWidth: 620, minHeight: 440)
    }

    private func addFilesPrompt() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        if panel.runModal() == .OK {
            fileURLs.append(contentsOf: panel.urls)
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
            }
        }
    }

    private func startConversion() {
        let savePanel = NSOpenPanel()
        savePanel.canChooseDirectories = true
        savePanel.canChooseFiles = false
        savePanel.canCreateDirectories = true
        savePanel.prompt = "Select Output Folder"

        guard savePanel.runModal() == .OK, let destFolder = savePanel.url else { return }

        let inputs = fileURLs
        let format = selectedFormat
        let quality = compressionQuality
        isConverting = true
        failures = []
        outputURLs = []

        conversionTask = Task {
            var outputs: [URL] = []
            var failed: [String] = []
            for (idx, url) in inputs.enumerated() {
                if Task.isCancelled { break }
                progressText = "Converting (\(idx + 1)/\(inputs.count))..."

                let requested = destFolder.appendingPathComponent(url.deletingPathExtension().lastPathComponent).appendingPathExtension(format.fileExtension)
                do {
                    // Off the main actor so the window stays responsive; convert() picks a unique name itself.
                    let written = try await Task.detached {
                        try ImageProcessor.convert(inputURL: url, targetFormat: format, compressionQuality: quality, outputURL: requested)
                    }.value
                    outputs.append(written)
                } catch {
                    failed.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }

            outputURLs = outputs
            failures = failed
            isConverting = false
            conversionTask = nil
            var summary = "Converted \(outputs.count) file(s)"
            if !failed.isEmpty { summary += ", \(failed.count) failed" }
            if outputs.count + failed.count < inputs.count { summary += " (cancelled)" }
            progressText = summary + "."
            if !outputs.isEmpty {
                SoundManager.shared.playActionComplete()
            }
        }
    }
}
