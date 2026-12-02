import Foundation

/// Runs bundled / system command-line tools (ffmpeg, cwebp, ditto, tar) with argument arrays.
enum ToolRunner {

    /// App bundle `Resources/Tools`, then the repo's `Resources/Tools` (for `swift run`), then Homebrew.
    static func path(for name: String) -> String? {
        var candidates: [String] = []
        if let resources = Bundle.main.resourceURL {
            candidates.append(resources.appendingPathComponent("Tools/\(name)").path)
        }
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        candidates.append(repoRoot.appendingPathComponent("Resources/Tools/\(name)").path)
        candidates.append(contentsOf: ["/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)"])
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Runs synchronously (call off the main thread). Throws with the tool's stderr on non-zero exit.
    static func run(_ executable: String, _ arguments: [String], standardOutput: FileHandle? = nil) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = standardOutput ?? FileHandle.nullDevice
        let errPipe = Pipe()
        process.standardError = errPipe
        try process.run()
        // Drain stderr before waiting, otherwise a full pipe buffer deadlocks the child.
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let tool = URL(fileURLWithPath: executable).lastPathComponent
            let message = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw error("\(tool) failed (exit \(process.terminationStatus)): \(message.suffix(600))", code: Int(process.terminationStatus))
        }
    }

    /// `ffmpeg [preInput] -i input [args] output`. Never overwrites (`-n`); removes partial output on failure.
    static func ffmpeg(input: URL, output: URL, _ args: [String], preInput: [String] = []) throws {
        guard let ffmpeg = path(for: "ffmpeg") else {
            throw error("ffmpeg not found. Expected in FileCraft.app/Contents/Resources/Tools.")
        }
        let full = ["-hide_banner", "-nostdin", "-loglevel", "error", "-n"]
            + preInput + ["-i", input.path] + args + [output.path]
        do {
            try run(ffmpeg, full)
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    /// Returns `url` if free, else "name 2.ext", "name 3.ext", … so nothing is ever overwritten.
    static func uniqueURL(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let dir = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var index = 2
        while true {
            let name = ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)"
            let candidate = dir.appendingPathComponent(name)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            index += 1
        }
    }

    static func error(_ message: String, code: Int = 1) -> NSError {
        NSError(domain: "FileCraft", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
