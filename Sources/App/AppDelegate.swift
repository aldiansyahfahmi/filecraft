import AppKit
import SwiftUI
import PDFKit
import Carbon.HIToolbox

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var isWorking: Bool = false
    private var activeJobs: Int = 0
    private var activeWindows: [String: NSWindowController] = [:]

    public func applicationDidFinishLaunching(_ notification: Notification) {
        // Run as accessory / menu bar app (LSUIElement = true)
        NSApp.setActivationPolicy(.accessory)
        ProcessInfo.processInfo.disableAutomaticTermination("FileCraft active background monitor")

        setupStatusBar()
        setupMainMenu()
        setupDragMonitoring()
        setupGlobalHotKeys()

        NSLog("[FileCraft] Application initialized and ready.")
    }

    // MARK: - Main Menu
    /// Never shown (accessory app), but its key equivalents make ⌘C/⌘V/⌘X/⌘A/⌘Z/⌘W work in tool windows.
    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        appItem.submenu = NSMenu()
        appItem.submenu?.addItem(withTitle: "Quit FileCraft", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        mainMenu.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        mainMenu.addItem(editItem)

        let windowItem = NSMenuItem()
        windowItem.submenu = NSMenu(title: "Window")
        windowItem.submenu?.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu?.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        mainMenu.addItem(windowItem)

        NSApp.mainMenu = mainMenu
    }

    // MARK: - Status Bar Setup
    private func setupStatusBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "circle.hexagongrid.fill", accessibilityDescription: "FileCraft")
            button.imagePosition = .imageLeft
        }

        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        self.statusItem = item
    }

    private func updateStatusWorking(_ working: Bool) {
        // Count jobs so one finishing job doesn't mark others as done.
        activeJobs = max(0, activeJobs + (working ? 1 : -1))
        self.isWorking = activeJobs > 0
        if let button = statusItem?.button {
            let symbol = isWorking ? "arrow.triangle.2.circlepath" : "circle.hexagongrid.fill"
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "FileCraft")
        }
    }

    // MARK: - Drag Monitoring Setup (Shift: Conversions, Command: Tools, Control: Actions)
    private func setupDragMonitoring() {
        DragGestureMonitor.shared.onDragDetected = { [weak self] urls, mousePoint, mode in
            self?.handleDragDetected(urls: urls, mousePoint: mousePoint, mode: mode)
        }
        DragGestureMonitor.shared.onModeSwitched = { mode in
            RadialFanOverlayController.shared.switchMode(to: mode)
        }
        DragGestureMonitor.shared.onEscapeDismiss = {
            RadialFanOverlayController.shared.close()
        }
        DragGestureMonitor.shared.isEnabled = UserDefaults.standard.object(forKey: "enableDragMonitor") as? Bool ?? true
        DragGestureMonitor.shared.startMonitoring()

        FloatingShelfPanel.shared.onTriggerTool = { [weak self] action, urls in
            self?.executeAction(action, urls: urls)
        }
    }

    private func handleDragDetected(urls: [URL], mousePoint: CGPoint, mode: ConversionFanMode) {
        RadialFanOverlayController.shared.show(at: mousePoint, urls: urls, initialMode: mode) { [weak self] action, selectedURLs in
            self?.executeAction(action, urls: selectedURLs)
        }
    }

    // MARK: - Global Keyboard Shortcuts
    // Carbon hot keys fire system-wide (a local NSEvent monitor only sees keys while this accessory app is
    // frontmost, which is almost never) and need no Accessibility permission.
    private func setupGlobalHotKeys() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            let keyCode = Int(hotKeyID.id)
            // Carbon delivers hot key events on the main thread.
            MainActor.assumeIsolated {
                (NSApp.delegate as? AppDelegate)?.handleHotKey(keyCode)
            }
            return noErr
        }, 1, &eventType, nil, nil)

        for keyCode in [kVK_ANSI_F, kVK_ANSI_W, kVK_ANSI_I, kVK_ANSI_M, kVK_ANSI_P, kVK_ANSI_Q, kVK_ANSI_C] {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: OSType(0x4643_4654), id: UInt32(keyCode)) // 'FCFT'
            let status = RegisterEventHotKey(UInt32(keyCode), UInt32(controlKey | optionKey | cmdKey), id, GetApplicationEventTarget(), 0, &ref)
            if status != noErr {
                NSLog("[FileCraft] Could not register ⌃⌥⌘ hot key (keyCode \(keyCode)), status \(status)")
            }
        }
    }

    private func handleHotKey(_ keyCode: Int) {
        switch keyCode {
        case kVK_ANSI_F: FloatingShelfPanel.shared.toggle()
        case kVK_ANSI_W: openRadialWheelAtMouse()
        case kVK_ANSI_I: openImageFrameStudio()
        case kVK_ANSI_M: openMetadataCleanerStudio()
        case kVK_ANSI_P: openPDFOrganizerStudio()
        case kVK_ANSI_Q: openQRCodeOCRStudio()
        case kVK_ANSI_C: openMediaConverterStudio()
        default: break
        }
    }

    // MARK: - Comprehensive Action Execution
    public func executeAction(_ action: RadialPetalAction, urls: [URL]) {
        NSLog("[FileCraft] Executing action: \(action.rawValue) on \(urls.count) files")

        switch action {
        // 6 File Actions (Control ⌃)
        case .airDrop:
            NSApp.activate(ignoringOtherApps: true) // sharing picker would otherwise open behind other apps
            FileActionService.airDrop(urls: urls)
        case .floatShelf:
            if urls.isEmpty {
                FloatingShelfPanel.shared.show()
            } else {
                FileActionService.float(urls: urls)
            }
        case .copyFiles:
            FileActionService.copy(urls: urls)
        case .moveFiles:
            NSApp.activate(ignoringOtherApps: true) // folder picker would otherwise open behind other apps
            FileActionService.move(urls: urls)
        case .copyPath:
            FileActionService.copyPath(urls: urls)
        case .openTerminal:
            FileActionService.openTerminal(urls: urls)

        // 26 Advanced File Tools (Command ⌘)
        case .compress:
            if urls.isEmpty { openMediaConverterStudio() } else { compressMediaFiles(urls: urls) }
        case .removeMetadata:
            if urls.isEmpty { openMetadataCleanerStudio() } else { cleanMetadataInPlace(urls: urls) }
        case .editImage:
            openPhotoEditorStudio(with: urls.first)
        case .cropImage:
            openCropStudio(with: urls.first)
        case .annotateImage:
            openAnnotationStudio(with: urls.first)
        case .frameImage:
            openImageFrameStudio(with: urls.first)
        case .redactImage:
            openRedactStudio(with: urls.first)
        case .createCollage:
            openCollageStudio(with: urls)
        case .createPDF:
            createPDFFromImages(urls: urls)
        case .normalizeAudio:
            normalizeAudioInPlace(urls: urls)
        case .trimAudio:
            openVideoTrimStudio(with: urls.first)
        case .audioChannels:
            convertAudioChannelsInPlace(urls: urls)
        case .audioToVideo:
            processEach(urls, suffix: "_Visualized", ext: "mp4") { try await AudioVideoProcessor.visualizeAudio(inputURL: $0, outputURL: $1) }
        case .redactAudio, .redactVideo:
            // ponytail: no bleep/blur implementation yet; these aren't offered in the wheels.
            showError("This tool isn't available yet.")
        case .muteVideo:
            muteVideoInPlace(urls: urls)
        case .trimVideo:
            openVideoTrimStudio(with: urls.first)
        case .cropVideo:
            openVideoCropStudio(with: urls.first)
        case .splitVideo:
            splitVideoInPlace(urls: urls)
        case .joinVideos:
            joinVideosInPlace(urls: urls)
        case .changeVideoSpeed:
            changeSpeedVideoInPlace(urls: urls)
        case .videoSnapshots:
            snapshotVideoInPlace(urls: urls)
        case .splitPDF:
            splitPDFInPlace(urls: urls)
        case .organizePDF:
            openPDFOrganizerStudio(with: urls.first)
        case .mergePDF:
            mergePDFsInPlace(urls: urls)
        case .extractArchive:
            extractArchiveInPlace(urls: urls)

        // In-Place Conversions (Shift ⇧)
        case .convertToJPG:
            convertDirectly(urls: urls, format: .jpeg)
        case .convertToPNG:
            convertDirectly(urls: urls, format: .png)
        case .convertToWebP:
            convertDirectly(urls: urls, format: .webp)
        case .convertToHEIC:
            convertDirectly(urls: urls, format: .heic)
        case .convertToTIFF:
            convertDirectly(urls: urls, format: .tiff)
        case .convertToAVIF:
            convertDirectly(urls: urls, format: .avif)
        case .convertToBMP:
            convertDirectly(urls: urls, format: .bmp)
        case .convertToPDF:
            convertDirectly(urls: urls, format: .pdf)
        case .convertToMP4:
            convertDirectly(urls: urls, format: .mp4)
        case .convertToMOV:
            convertDirectly(urls: urls, format: .mov)
        case .convertToGIF:
            convertDirectly(urls: urls, format: .gif)
        case .convertToMP3:
            convertDirectly(urls: urls, format: .mp3)
        case .convertToM4A:
            convertDirectly(urls: urls, format: .m4a)
        case .convertToWAV:
            convertDirectly(urls: urls, format: .wav)
        case .convertToAIFF:
            convertDirectly(urls: urls, format: .aiff)
        case .convertToDOCX:
            convertDirectly(urls: urls, format: .docx)
        case .convertToTXT:
            convertDirectly(urls: urls, format: .txt)
        case .convertToMD:
            convertDirectly(urls: urls, format: .md)
        case .convertToHTML:
            convertDirectly(urls: urls, format: .html)
        case .convertToZIP:
            if urls.count > 1 { zipTogether(urls: urls) } else { convertDirectly(urls: urls, format: .zip) }
        }
    }

    // MARK: - Direct In-Place Background Conversion
    // Jobs run in Task.detached so synchronous image/PDF/process work stays off the main thread.
    private func convertDirectly(urls: [URL], format: ConversionFormat) {
        guard !urls.isEmpty else {
            openMediaConverterStudio()
            return
        }

        updateStatusWorking(true)

        Task.detached {
            var convertedURLs: [URL] = []
            var failures: [String] = []
            for url in urls {
                let dir = url.deletingLastPathComponent()
                let baseName = url.deletingPathExtension().lastPathComponent
                let outURL = self.generateUniqueURL(dir: dir, baseName: baseName, ext: format.fileExtension)

                do {
                    let written = try ImageProcessor.convert(
                        inputURL: url,
                        targetFormat: format,
                        compressionQuality: 0.9,
                        outputURL: outURL
                    )
                    convertedURLs.append(written)
                    NSLog("[FileCraft] Converted: \(url.lastPathComponent) -> \(written.lastPathComponent)")
                } catch {
                    NSLog("[FileCraft] Direct conversion failed for \(url): \(error)")
                    failures.append(Self.describe(url, error))
                }
            }
            await self.finishJob(outputs: convertedURLs, failures: failures)
        }
    }

    // MARK: - In-Place Processing Implementations
    private func cleanMetadataInPlace(urls: [URL]) {
        updateStatusWorking(true)
        Task.detached {
            var cleanedURLs: [URL] = []
            var failures: [String] = []
            for url in urls {
                let dir = url.deletingLastPathComponent()
                let baseName = url.deletingPathExtension().lastPathComponent
                let ext = url.pathExtension
                let outURL = self.generateUniqueURL(dir: dir, baseName: "\(baseName)_Clean", ext: ext)
                do {
                    _ = try MetadataCleaner.cleanMetadata(at: url, outputURL: outURL)
                    cleanedURLs.append(outURL)
                } catch {
                    NSLog("[FileCraft] Metadata clean failed: \(error)")
                    failures.append(Self.describe(url, error))
                }
            }
            await self.finishJob(outputs: cleanedURLs, failures: failures)
        }
    }

    private func compressMediaFiles(urls: [URL]) {
        updateStatusWorking(true)
        Task.detached {
            var compressedURLs: [URL] = []
            var failures: [String] = []
            for url in urls {
                let dir = url.deletingLastPathComponent()
                let baseName = url.deletingPathExtension().lastPathComponent
                // Same extension in and out tells ImageProcessor.convert to compress in the file's own format.
                let outURL = self.generateUniqueURL(dir: dir, baseName: "\(baseName)_Compressed", ext: url.pathExtension)
                do {
                    let written = try ImageProcessor.convert(inputURL: url, targetFormat: .jpeg, compressionQuality: 0.65, outputURL: outURL)
                    compressedURLs.append(written)
                } catch {
                    NSLog("[FileCraft] Compression failed: \(error)")
                    failures.append(Self.describe(url, error))
                }
            }
            await self.finishJob(outputs: compressedURLs, failures: failures)
        }
    }

    /// Runs `operation` for each URL, writing to `<name><suffix>.<ext>` next to the source.
    private func processEach(
        _ urls: [URL],
        suffix: String,
        ext: String,
        operation: @escaping @Sendable (URL, URL) async throws -> Void
    ) {
        updateStatusWorking(true)
        Task.detached {
            var outURLs: [URL] = []
            var failures: [String] = []
            for url in urls {
                let dir = url.deletingLastPathComponent()
                let baseName = url.deletingPathExtension().lastPathComponent
                let outURL = self.generateUniqueURL(dir: dir, baseName: "\(baseName)\(suffix)", ext: ext)
                do {
                    try await operation(url, outURL)
                    outURLs.append(outURL)
                } catch {
                    NSLog("[FileCraft] \(suffix) failed for \(url.lastPathComponent): \(error)")
                    failures.append(Self.describe(url, error))
                }
            }
            await self.finishJob(outputs: outURLs, failures: failures)
        }
    }

    private func muteVideoInPlace(urls: [URL]) {
        processEach(urls, suffix: "_Muted", ext: "mov") { try await AudioVideoProcessor.muteVideo(inputURL: $0, outputURL: $1) }
    }

    private func snapshotVideoInPlace(urls: [URL]) {
        processEach(urls, suffix: "_Snapshot", ext: "png") { try await AudioVideoProcessor.extractSnapshot(inputURL: $0, outputURL: $1) }
    }

    private func changeSpeedVideoInPlace(urls: [URL]) {
        processEach(urls, suffix: "_Speed2x", ext: "mp4") { try await AudioVideoProcessor.changeVideoSpeed(inputURL: $0, outputURL: $1, rate: 2.0) }
    }

    private func normalizeAudioInPlace(urls: [URL]) {
        processEach(urls, suffix: "_Normalized", ext: "m4a") { try await AudioVideoProcessor.normalizeAudio(inputURL: $0, outputURL: $1) }
    }

    private func convertAudioChannelsInPlace(urls: [URL]) {
        processEach(urls, suffix: "_Mono", ext: "m4a") { try await AudioVideoProcessor.convertAudioToMono(inputURL: $0, outputURL: $1) }
    }

    private func extractArchiveInPlace(urls: [URL]) {
        updateStatusWorking(true)
        Task.detached {
            var extractedDirs: [URL] = []
            var failures: [String] = []
            for url in urls {
                do {
                    let outDir = try ArchiveProcessor.extractArchive(archiveURL: url)
                    extractedDirs.append(outDir)
                } catch {
                    NSLog("[FileCraft] Archive extraction failed: \(error)")
                    failures.append(Self.describe(url, error))
                }
            }
            await self.finishJob(outputs: extractedDirs, failures: failures)
        }
    }

    private func splitPDFInPlace(urls: [URL]) {
        guard !urls.isEmpty else { return }
        updateStatusWorking(true)
        Task.detached {
            var pageURLs: [URL] = []
            var failures: [String] = []
            for url in urls {
                do {
                    pageURLs += try PDFProcessor.splitPDF(url: url)
                } catch {
                    failures.append(Self.describe(url, error))
                }
            }
            await self.finishJob(outputs: pageURLs, failures: failures)
        }
    }

    private func mergePDFsInPlace(urls: [URL]) {
        guard urls.count > 1 else {
            showError("Select at least two PDF files to merge.")
            return
        }
        updateStatusWorking(true)
        Task.detached {
            let outURL = self.generateUniqueURL(dir: urls[0].deletingLastPathComponent(), baseName: "Merged", ext: "pdf")
            do {
                let written = try PDFProcessor.mergePDFs(urls: urls, to: outURL)
                await self.finishJob(outputs: [written], failures: [])
            } catch {
                await self.finishJob(outputs: [], failures: ["Merge PDF: \(error.localizedDescription)"])
            }
        }
    }

    /// Several files/folders → one "Archive.zip" next to the first item.
    private func zipTogether(urls: [URL]) {
        updateStatusWorking(true)
        Task.detached {
            let fm = FileManager.default
            let stage = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("Archive")
            defer { try? fm.removeItem(at: stage.deletingLastPathComponent()) }
            let outURL = self.generateUniqueURL(dir: urls[0].deletingLastPathComponent(), baseName: "Archive", ext: "zip")
            do {
                try fm.createDirectory(at: stage, withIntermediateDirectories: true)
                for url in urls {
                    // copyItem clones on APFS, so staging costs no extra disk space.
                    try fm.copyItem(at: url, to: ToolRunner.uniqueURL(stage.appendingPathComponent(url.lastPathComponent)))
                }
                try ToolRunner.run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", stage.path, outURL.path])
                await self.finishJob(outputs: [outURL], failures: [])
            } catch {
                await self.finishJob(outputs: [], failures: ["ZIP: \(error.localizedDescription)"])
            }
        }
    }

    /// Several images → one combined PDF (a single image still goes through convertDirectly-style output).
    private func createPDFFromImages(urls: [URL]) {
        guard !urls.isEmpty else { return }
        updateStatusWorking(true)
        Task.detached {
            let first = urls[0]
            let baseName = urls.count == 1 ? first.deletingPathExtension().lastPathComponent : "Images"
            let outURL = self.generateUniqueURL(dir: first.deletingLastPathComponent(), baseName: baseName, ext: "pdf")
            do {
                let written = try PDFProcessor.createPDF(fromImages: urls, to: outURL)
                await self.finishJob(outputs: [written], failures: [])
            } catch {
                await self.finishJob(outputs: [], failures: ["Create PDF: \(error.localizedDescription)"])
            }
        }
    }

    private func joinVideosInPlace(urls: [URL]) {
        guard urls.count > 1 else {
            showError("Select at least two videos to join.")
            return
        }
        updateStatusWorking(true)
        Task.detached {
            let dir = urls[0].deletingLastPathComponent()
            let outURL = self.generateUniqueURL(dir: dir, baseName: "Joined_Video", ext: "mp4")
            do {
                try await AudioVideoProcessor.joinVideos(inputURLs: urls, outputURL: outURL)
                await self.finishJob(outputs: [outURL], failures: [])
            } catch {
                NSLog("[FileCraft] Join videos failed: \(error)")
                await self.finishJob(outputs: [], failures: ["Join videos: \(error.localizedDescription)"])
            }
        }
    }

    private func splitVideoInPlace(urls: [URL]) {
        guard let firstURL = urls.first else { return }
        updateStatusWorking(true)
        Task.detached {
            let dir = firstURL.deletingLastPathComponent()
            let baseName = firstURL.deletingPathExtension().lastPathComponent
            let out1 = self.generateUniqueURL(dir: dir, baseName: "\(baseName)_Part1", ext: "mp4")
            let out2 = self.generateUniqueURL(dir: dir, baseName: "\(baseName)_Part2", ext: "mp4")
            do {
                try await AudioVideoProcessor.splitVideo(inputURL: firstURL, outputURL1: out1, outputURL2: out2)
                await self.finishJob(outputs: [out1, out2], failures: [])
            } catch {
                NSLog("[FileCraft] Split video failed: \(error)")
                await self.finishJob(outputs: [], failures: [Self.describe(firstURL, error)])
            }
        }
    }

    /// Ends a background job: clears the busy state, reveals results, and reports any failures.
    private func finishJob(outputs: [URL], failures: [String]) {
        updateStatusWorking(false)
        if !outputs.isEmpty {
            SoundManager.shared.playActionComplete()
            NSWorkspace.shared.activateFileViewerSelecting(outputs)
        }
        if !failures.isEmpty {
            showError(failures.joined(separator: "\n"))
        }
    }

    private func showError(_ message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "FileCraft couldn't finish the action"
        alert.informativeText = message
        alert.runModal()
    }

    nonisolated private static func describe(_ url: URL, _ error: any Error) -> String {
        "\(url.lastPathComponent): \(error.localizedDescription)"
    }

    nonisolated private func generateUniqueURL(dir: URL, baseName: String, ext: String) -> URL {
        ToolRunner.uniqueURL(dir.appendingPathComponent(ext.isEmpty ? baseName : "\(baseName).\(ext)"))
    }

    // MARK: - Tool Windows
    public func openRadialWheelAtMouse() {
        RadialFanOverlayController.shared.show { [weak self] action, urls in
            self?.executeAction(action, urls: urls)
        }
    }

    public func openImageFrameStudio(with url: URL? = nil) {
        let initialImg = url.flatMap { NSImage(contentsOf: $0) }
        presentWindow(id: "ImageFrame", title: "FileCraft — Mockup Frame Studio", size: CGSize(width: 820, height: 560), replaceContent: url != nil) {
            ImageFrameEditorView(initialImage: initialImg)
        }
    }

    public func openPhotoEditorStudio(with url: URL? = nil) {
        presentWindow(id: "PhotoEditor", title: "FileCraft — Photo Editor", size: CGSize(width: 780, height: 540), replaceContent: url != nil) {
            PhotoEditorStudioView(imageURL: url)
        }
    }

    public func openCropStudio(with url: URL? = nil) {
        presentWindow(id: "CropStudio", title: "FileCraft — Crop Image", size: CGSize(width: 740, height: 520), replaceContent: url != nil) {
            CropStudioView(imageURL: url)
        }
    }

    public func openRedactStudio(with url: URL? = nil) {
        presentWindow(id: "RedactStudio", title: "FileCraft — Redact Image", size: CGSize(width: 760, height: 520), replaceContent: url != nil) {
            RedactStudioView(imageURL: url)
        }
    }

    public func openAnnotationStudio(with url: URL? = nil) {
        presentWindow(id: "AnnotationStudio", title: "FileCraft — Annotate Image", size: CGSize(width: 780, height: 540), replaceContent: url != nil) {
            AnnotationStudioView(imageURL: url)
        }
    }

    public func openCollageStudio(with urls: [URL] = []) {
        presentWindow(id: "CollageStudio", title: "FileCraft — Photo Collage", size: CGSize(width: 760, height: 520), replaceContent: !urls.isEmpty) {
            CollageStudioView(imageURLs: urls)
        }
    }

    public func openVideoTrimStudio(with url: URL? = nil) {
        presentWindow(id: "VideoTrimStudio", title: "FileCraft — Trim Video", size: CGSize(width: 780, height: 520), replaceContent: url != nil) {
            VideoTrimStudioView(videoURL: url)
        }
    }

    public func openVideoCropStudio(with url: URL? = nil) {
        presentWindow(id: "VideoCropStudio", title: "FileCraft — Crop Video", size: CGSize(width: 780, height: 520), replaceContent: url != nil) {
            VideoCropStudioView(videoURL: url)
        }
    }

    public func openMetadataCleanerStudio(with urls: [URL] = []) {
        presentWindow(id: "MetadataCleaner", title: "FileCraft — Privacy & Metadata Cleaner", size: CGSize(width: 720, height: 500), replaceContent: !urls.isEmpty) {
            MetadataCleanerEditorView(initialURLs: urls)
        }
    }

    public func openPDFOrganizerStudio(with url: URL? = nil) {
        presentWindow(id: "PDFOrganizer", title: "FileCraft — PDF Organizer Studio", size: CGSize(width: 760, height: 540), replaceContent: url != nil) {
            PDFOrganizerEditorView(initialURL: url)
        }
    }

    public func openQRCodeOCRStudio() {
        presentWindow(id: "QRCodeOCR", title: "FileCraft — QR Code & OCR Studio", size: CGSize(width: 620, height: 500)) {
            QRCodeOCRStudioView()
        }
    }

    public func openMediaConverterStudio(with urls: [URL] = []) {
        presentWindow(id: "MediaConverter", title: "FileCraft — Media & Format Converter", size: CGSize(width: 660, height: 480), replaceContent: !urls.isEmpty) {
            MediaConverterEditorView(initialURLs: urls)
        }
    }

    public func openSettingsWindow() {
        presentWindow(id: "Settings", title: "FileCraft — Settings", size: CGSize(width: 460, height: 340)) {
            SettingsView()
        }
    }

    public func openAboutWindow() {
        presentWindow(id: "About", title: "About FileCraft", size: CGSize(width: 400, height: 280)) {
            AboutView()
        }
    }

    private func presentWindow<Content: View>(
        id: String,
        title: String,
        size: CGSize,
        replaceContent: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        if let existing = activeWindows[id] {
            // A new file for an already-open studio replaces what it shows instead of being ignored.
            if replaceContent {
                existing.window?.contentView = NSHostingView(rootView: content())
            }
            existing.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.center()
        window.title = title
        window.titlebarAppearsTransparent = false
        window.contentView = NSHostingView(rootView: content())
        window.isReleasedWhenClosed = false
        window.delegate = self

        let controller = NSWindowController(window: window)
        activeWindows[id] = controller

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

// MARK: - NSWindowDelegate
extension AppDelegate: NSWindowDelegate {
    public func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        activeWindows = activeWindows.filter { $0.value.window !== window }
    }
}

// MARK: - NSMenuDelegate
extension AppDelegate: NSMenuDelegate {
    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        // 1. Status Indicator Header
        let statusTitle = isWorking ? "FileCraft is working..." : "FileCraft is ready"
        let statusIcon = isWorking ? "arrow.triangle.2.circlepath" : "checkmark.circle.fill"
        let statusItem = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        statusItem.image = NSImage(systemSymbolName: statusIcon, accessibilityDescription: "Status")
        statusItem.isEnabled = false
        menu.addItem(statusItem)

        menu.addItem(NSMenuItem.separator())

        // 2. Floating Shelf Action
        let shelfItem = NSMenuItem(title: "Toggle Drop Shelf", action: #selector(menuToggleShelf), keyEquivalent: "f")
        shelfItem.keyEquivalentModifierMask = [.control, .option, .command]
        shelfItem.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: nil)
        shelfItem.target = self
        menu.addItem(shelfItem)

        // 3. Tool Wheel Action
        let wheelItem = NSMenuItem(title: "Show Tool Wheel", action: #selector(menuShowWheel), keyEquivalent: "w")
        wheelItem.keyEquivalentModifierMask = [.control, .option, .command]
        wheelItem.image = NSImage(systemSymbolName: "circle.hexagongrid.fill", accessibilityDescription: nil)
        wheelItem.target = self
        menu.addItem(wheelItem)

        menu.addItem(NSMenuItem.separator())

        // 4. Creative Utilities
        let frameItem = NSMenuItem(title: "Mockup Frame Studio...", action: #selector(menuOpenImageFrame), keyEquivalent: "i")
        frameItem.keyEquivalentModifierMask = [.control, .option, .command]
        frameItem.image = NSImage(systemSymbolName: "photo.artframe", accessibilityDescription: nil)
        frameItem.target = self
        menu.addItem(frameItem)

        let metadataItem = NSMenuItem(title: "Clean Privacy & EXIF...", action: #selector(menuOpenMetadataCleaner), keyEquivalent: "m")
        metadataItem.keyEquivalentModifierMask = [.control, .option, .command]
        metadataItem.image = NSImage(systemSymbolName: "tag", accessibilityDescription: nil)
        metadataItem.target = self
        menu.addItem(metadataItem)

        let pdfItem = NSMenuItem(title: "PDF Organizer Studio...", action: #selector(menuOpenPDFOrganizer), keyEquivalent: "p")
        pdfItem.keyEquivalentModifierMask = [.control, .option, .command]
        pdfItem.image = NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: nil)
        pdfItem.target = self
        menu.addItem(pdfItem)

        let qrItem = NSMenuItem(title: "QR Code & OCR Studio...", action: #selector(menuOpenQRCodeOCR), keyEquivalent: "q")
        qrItem.keyEquivalentModifierMask = [.control, .option, .command]
        qrItem.image = NSImage(systemSymbolName: "qrcode.viewfinder", accessibilityDescription: nil)
        qrItem.target = self
        menu.addItem(qrItem)

        let convertItem = NSMenuItem(title: "Batch Format Converter...", action: #selector(menuOpenMediaConverter), keyEquivalent: "c")
        convertItem.keyEquivalentModifierMask = [.control, .option, .command]
        convertItem.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: nil)
        convertItem.target = self
        menu.addItem(convertItem)

        menu.addItem(NSMenuItem.separator())

        // 5. Settings, About, Quit
        let settingsItem = NSMenuItem(title: "Settings...", action: #selector(menuOpenSettings), keyEquivalent: ",")
        settingsItem.keyEquivalentModifierMask = [.command]
        settingsItem.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        settingsItem.target = self
        menu.addItem(settingsItem)

        let aboutItem = NSMenuItem(title: "About FileCraft", action: #selector(menuOpenAbout), keyEquivalent: "")
        aboutItem.image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil)
        aboutItem.target = self
        menu.addItem(aboutItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "Quit FileCraft", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.keyEquivalentModifierMask = [.command]
        quitItem.image = NSImage(systemSymbolName: "power", accessibilityDescription: nil)
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func menuToggleShelf() {
        FloatingShelfPanel.shared.toggle()
    }

    @objc private func menuShowWheel() {
        openRadialWheelAtMouse()
    }

    @objc private func menuOpenImageFrame() {
        openImageFrameStudio()
    }

    @objc private func menuOpenMetadataCleaner() {
        openMetadataCleanerStudio()
    }

    @objc private func menuOpenPDFOrganizer() {
        openPDFOrganizerStudio()
    }

    @objc private func menuOpenQRCodeOCR() {
        openQRCodeOCRStudio()
    }

    @objc private func menuOpenMediaConverter() {
        openMediaConverterStudio()
    }

    @objc private func menuOpenSettings() {
        openSettingsWindow()
    }

    @objc private func menuOpenAbout() {
        openAboutWindow()
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }
}
