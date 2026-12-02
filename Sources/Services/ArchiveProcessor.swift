import Foundation

public enum ArchiveProcessor {

    /// Extracts into a new "<name> Extracted" folder (never merges into an existing one).
    /// Synchronous: call off the main thread.
    public static func extractArchive(archiveURL: URL, destinationURL: URL? = nil) throws -> URL {
        let parentDir = archiveURL.deletingLastPathComponent()
        let ext = archiveURL.pathExtension.lowercased()
        var baseName = archiveURL.deletingPathExtension().lastPathComponent
        let isTarball = baseName.lowercased().hasSuffix(".tar")
        if isTarball { baseName = String(baseName.dropLast(4)) }
        let outputDir = destinationURL
            ?? ToolRunner.uniqueURL(parentDir.appendingPathComponent("\(baseName) Extracted", isDirectory: true))

        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        do {
            switch ext {
            case "zip":
                try ToolRunner.run("/usr/bin/ditto", ["-x", "-k", archiveURL.path, outputDir.path])
            case "gz" where !isTarball, "bz2" where !isTarball:
                // Single compressed file (not a tarball): bsdtar can't unwrap these.
                let outFile = outputDir.appendingPathComponent(baseName)
                FileManager.default.createFile(atPath: outFile.path, contents: nil)
                let handle = try FileHandle(forWritingTo: outFile)
                defer { try? handle.close() }
                try ToolRunner.run(ext == "gz" ? "/usr/bin/gzip" : "/usr/bin/bzip2", ["-dc", archiveURL.path], standardOutput: handle)
            default:
                // bsdtar/libarchive: tar, tgz, tbz, txz, 7z, rar. Refuses absolute and ".." paths by default.
                try ToolRunner.run("/usr/bin/tar", ["-xf", archiveURL.path, "-C", outputDir.path])
            }
        } catch {
            if destinationURL == nil { try? FileManager.default.removeItem(at: outputDir) }
            throw error
        }

        return outputDir
    }

    /// Zips a file or folder (Finder-compatible, keeps the item's name at the root).
    static func zip(_ itemURL: URL, to outputURL: URL) throws {
        let ext = itemURL.pathExtension.lowercased()
        if FileKind.archive.contains(ext) && ext != "zip" {
            try repackAsZip(itemURL, to: outputURL)
            return
        }
        try ToolRunner.run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", itemURL.path, outputURL.path])
    }

    /// tar/gz/7z/rar → zip with the same contents.
    static func repackAsZip(_ archiveURL: URL, to outputURL: URL) throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let extracted = try extractArchive(archiveURL: archiveURL, destinationURL: tempDir)
        try ToolRunner.run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", extracted.path, outputURL.path])
    }
}
