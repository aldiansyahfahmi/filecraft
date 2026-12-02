import AppKit
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

@MainActor
public class FloatingFileItem: Identifiable, ObservableObject {
    public let id: UUID
    public let url: URL
    public let name: String
    public let fileSize: Int64
    public let fileExtension: String
    public let utType: UTType?
    @Published public var thumbnail: NSImage?
    @Published public var isSelected: Bool = false

    public init(url: URL) {
        self.id = UUID()
        self.url = url
        self.name = url.lastPathComponent
        self.fileExtension = url.pathExtension.lowercased()
        self.utType = UTType(filenameExtension: url.pathExtension)

        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        self.fileSize = Int64(values?.fileSize ?? 0)

        self.thumbnail = nil
        loadThumbnail()
    }

    public var formattedSize: String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: fileSize)
    }

    /// QuickLook renders a small, aspect-correct thumbnail off the main thread for any file type
    /// (instead of decoding the full image on the main actor); falls back to the Finder icon.
    public func loadThumbnail() {
        thumbnail = NSWorkspace.shared.icon(forFile: url.path)
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: 120, height: 120),
            scale: scale,
            representationTypes: .thumbnail
        )
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, _ in
            guard let cgImage = representation?.cgImage else { return }
            let size = NSSize(width: CGFloat(cgImage.width) / scale, height: CGFloat(cgImage.height) / scale)
            Task { @MainActor in
                self?.thumbnail = NSImage(cgImage: cgImage, size: size)
            }
        }
    }
}
