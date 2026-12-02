import AppKit
import CoreText
import PDFKit

/// TXT / MD / RTF / DOCX / HTML / PDF text ↔ TXT / MD / HTML / DOCX / PDF using AppKit's document importers.
enum DocumentConverter {

    static func convert(inputURL: URL, to format: ConversionFormat, outputURL: URL) throws {
        let text = try read(inputURL)
        switch format {
        case .txt:
            try text.string.write(to: outputURL, atomically: true, encoding: .utf8)
        case .md:
            try markdown(from: text).write(to: outputURL, atomically: true, encoding: .utf8)
        case .html:
            try export(text, as: .html).write(to: outputURL, options: .atomic)
        case .docx:
            try export(text, as: .officeOpenXML).write(to: outputURL, options: .atomic)
        case .pdf:
            try writePDF(text, to: outputURL)
        default:
            throw ToolRunner.error("Can't convert a document to \(format.rawValue)")
        }
    }

    // MARK: - Reading

    static func read(_ url: URL) throws -> NSAttributedString {
        switch url.pathExtension.lowercased() {
        case "pdf":
            let document = try PDFProcessor.openDocument(url)
            let result = NSMutableAttributedString()
            for index in 0..<document.pageCount {
                guard let pageText = document.page(at: index)?.attributedString else { continue }
                if result.length > 0 { result.append(NSAttributedString(string: "\n\n")) }
                result.append(pageText)
            }
            guard !result.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ToolRunner.error("\(url.lastPathComponent) has no selectable text (scanned pages need OCR first)")
            }
            return result
        case "md", "markdown":
            return markdownAttributed(try readPlainText(url))
        case "html", "htm":
            // The HTML importer uses WebKit and must run on the main thread.
            let load = {
                try NSAttributedString(url: url, options: [.documentType: NSAttributedString.DocumentType.html,
                                                           .characterEncoding: String.Encoding.utf8.rawValue],
                                       documentAttributes: nil)
            }
            return Thread.isMainThread ? try load() : try DispatchQueue.main.sync(execute: load)
        case "rtf":
            return try NSAttributedString(url: url, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
        case "docx":
            return try NSAttributedString(url: url, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML], documentAttributes: nil)
        default:
            return NSAttributedString(string: try readPlainText(url), attributes: [.font: bodyFont(12)])
        }
    }

    /// A named family: the system UI font comes out as Times in CoreText PDFs and is unknown to Word.
    private static func bodyFont(_ size: CGFloat) -> NSFont {
        NSFont(name: "Helvetica", size: size) ?? NSFont.systemFont(ofSize: size)
    }

    private static func readPlainText(_ url: URL) throws -> String {
        var encoding = String.Encoding.utf8
        return try String(contentsOf: url, usedEncoding: &encoding)
    }

    /// Headings (# …) plus inline bold/italic/code/links. Block structure stays as plain lines.
    static func markdownAttributed(_ source: String) -> NSAttributedString {
        let body = bodyFont(12)
        let headingSizes: [CGFloat] = [24, 20, 17, 15, 13, 12]
        let result = NSMutableAttributedString()
        for rawLine in source.components(separatedBy: .newlines) {
            var line = Substring(rawLine)
            var font = body
            let level = line.prefix(while: { $0 == "#" }).count
            if (1...6).contains(level), line.dropFirst(level).first == " " {
                line = line.dropFirst(level + 1)
                font = NSFont(name: "Helvetica-Bold", size: headingSizes[level - 1]) ?? NSFont.boldSystemFont(ofSize: headingSizes[level - 1])
            }
            let parsed = (try? AttributedString(markdown: String(line), options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                ?? AttributedString(String(line))
            let styled = NSMutableAttributedString(parsed)
            let full = NSRange(location: 0, length: styled.length)
            styled.addAttribute(.font, value: font, range: full)
            styled.enumerateAttribute(.inlinePresentationIntent, in: full) { value, range, _ in
                guard let raw = (value as? NSNumber)?.uintValue else { return }
                let intent = InlinePresentationIntent(rawValue: raw)
                var runFont = intent.contains(.code) ? (NSFont(name: "Menlo", size: font.pointSize) ?? font) : font
                var traits = runFont.fontDescriptor.symbolicTraits
                if intent.contains(.stronglyEmphasized) { traits.insert(.bold) }
                if intent.contains(.emphasized) { traits.insert(.italic) }
                runFont = NSFont(descriptor: runFont.fontDescriptor.withSymbolicTraits(traits), size: runFont.pointSize) ?? runFont
                styled.addAttribute(.font, value: runFont, range: range)
            }
            result.append(styled)
            result.append(NSAttributedString(string: "\n", attributes: [.font: body]))
        }
        return result
    }

    // MARK: - Writing

    private static func export(_ text: NSAttributedString, as type: NSAttributedString.DocumentType) throws -> Data {
        try text.data(from: NSRange(location: 0, length: text.length), documentAttributes: [.documentType: type])
    }

    /// Bold / italic / links become Markdown; everything else is plain text.
    static func markdown(from text: NSAttributedString) -> String {
        let string = text.string as NSString
        var output = ""
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, range, _ in
            let traits = (attributes[.font] as? NSFont)?.fontDescriptor.symbolicTraits ?? []
            let link = (attributes[.link] as? URL)?.absoluteString ?? attributes[.link] as? String
            let lines = string.substring(with: range).components(separatedBy: "\n").map { line -> String in
                let core = line.trimmingCharacters(in: .whitespaces)
                guard !core.isEmpty else { return line }
                var styled = core
                if traits.contains(.italic) { styled = "*\(styled)*" }
                if traits.contains(.bold) { styled = "**\(styled)**" }
                if let link { styled = "[\(styled)](\(link))" }
                return line.replacingOccurrences(of: core, with: styled)
            }
            output += lines.joined(separator: "\n")
        }
        return output
    }

    /// Paginates onto US Letter pages with CoreText (thread-safe, unlike NSTextView printing).
    static func writePDF(_ text: NSAttributedString, to url: URL) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
            throw ToolRunner.error("Could not create \(url.lastPathComponent)")
        }
        let framesetter = CTFramesetterCreateWithAttributedString(text)
        let textPath = CGPath(rect: mediaBox.insetBy(dx: 54, dy: 54), transform: nil)
        var location = 0
        repeat {
            context.beginPDFPage(nil)
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: location, length: 0), textPath, nil)
            CTFrameDraw(frame, context)
            context.endPDFPage()
            let visible = CTFrameGetVisibleStringRange(frame).length
            if visible == 0 { break } // nothing fits (e.g. a giant glyph): stop instead of looping forever
            location += visible
        } while location < text.length
        context.closePDF()
    }
}
