import AppKit
import PDFKit
import Quartz

public struct PDFPageItem: Identifiable, @unchecked Sendable {
    public let id = UUID()
    public var pageIndex: Int
    public var page: PDFPage
    public var thumbnail: NSImage
    public var rotation: Int
}

public enum PDFProcessor {

    public static func loadPages(from documentURL: URL, thumbnailSize: CGSize = CGSize(width: 160, height: 220)) -> [PDFPageItem] {
        guard let document = PDFDocument(url: documentURL) else { return [] }

        var items: [PDFPageItem] = []
        for i in 0..<document.pageCount {
            if let page = document.page(at: i) {
                let thumb = page.thumbnail(of: thumbnailSize, for: .mediaBox)
                items.append(PDFPageItem(
                    pageIndex: i,
                    page: page,
                    thumbnail: thumb,
                    rotation: page.rotation
                ))
            }
        }
        return items
    }

    /// Pages are copied, so the source documents (and the organizer's thumbnails) are left untouched.
    /// Written atomically, so exporting over the file the pages came from is safe.
    public static func exportDocument(
        from pages: [PDFPageItem],
        to outputURL: URL
    ) throws {
        guard !pages.isEmpty else {
            throw NSError(domain: "PDFProcessor", code: 1, userInfo: [NSLocalizedDescriptionKey: "There are no pages to export."])
        }
        let newDoc = PDFDocument()
        for (index, item) in pages.enumerated() {
            let pageCopy = (item.page.copy() as? PDFPage) ?? item.page
            pageCopy.rotation = item.rotation
            newDoc.insert(pageCopy, at: index)
        }
        try write(newDoc, to: outputURL)
    }

    /// Never overwrites: returns the URL actually written.
    @discardableResult
    public static func mergePDFs(urls: [URL], to outputURL: URL) throws -> URL {
        let mergedDoc = PDFDocument()
        for url in urls {
            let doc = try openDocument(url)
            for i in 0..<doc.pageCount {
                if let page = doc.page(at: i)?.copy() as? PDFPage {
                    mergedDoc.insert(page, at: mergedDoc.pageCount)
                }
            }
        }
        guard mergedDoc.pageCount > 0 else {
            throw NSError(domain: "PDFProcessor", code: 2, userInfo: [NSLocalizedDescriptionKey: "No pages to merge."])
        }
        let out = ToolRunner.uniqueURL(outputURL)
        try write(mergedDoc, to: out)
        return out
    }

    /// One PDF per page next to the source ("name page 1.pdf", …). Returns the files written.
    public static func splitPDF(url: URL) throws -> [URL] {
        let doc = try openDocument(url)
        let dir = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        var outputs: [URL] = []
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i)?.copy() as? PDFPage else { continue }
            let single = PDFDocument()
            single.insert(page, at: 0)
            let out = ToolRunner.uniqueURL(dir.appendingPathComponent("\(base) page \(i + 1).pdf"))
            try write(single, to: out)
            outputs.append(out)
        }
        return outputs
    }

    /// All images in order, one page each. Never overwrites: returns the URL actually written.
    @discardableResult
    public static func createPDF(fromImages imageURLs: [URL], to outputURL: URL) throws -> URL {
        let doc = PDFDocument()
        for url in imageURLs {
            guard let image = NSImage(contentsOf: url), let page = PDFPage(image: image) else {
                throw NSError(domain: "PDFProcessor", code: 4, userInfo: [NSLocalizedDescriptionKey: "Could not read image \(url.lastPathComponent)"])
            }
            doc.insert(page, at: doc.pageCount)
        }
        let out = ToolRunner.uniqueURL(outputURL)
        try write(doc, to: out)
        return out
    }

    /// Runs macOS's "Reduce File Size" Quartz filter (the same one Preview uses) over the document.
    static func compress(inputURL: URL, outputURL: URL) throws {
        let doc = try openDocument(inputURL)
        guard let filter = QuartzFilter(url: URL(fileURLWithPath: "/System/Library/Filters/Reduce File Size.qfilter")),
              let data = doc.dataRepresentation(options: ["QuartzFilter": filter]) else {
            throw NSError(domain: "PDFProcessor", code: 5, userInfo: [NSLocalizedDescriptionKey: "Failed to compress \(inputURL.lastPathComponent)"])
        }
        try data.write(to: outputURL, options: .withoutOverwriting)
    }

    static func openDocument(_ url: URL) throws -> PDFDocument {
        guard let doc = PDFDocument(url: url) else {
            throw NSError(domain: "PDFProcessor", code: 6, userInfo: [NSLocalizedDescriptionKey: "Could not open \(url.lastPathComponent) as a PDF"])
        }
        guard !doc.isLocked else {
            throw NSError(domain: "PDFProcessor", code: 7, userInfo: [NSLocalizedDescriptionKey: "\(url.lastPathComponent) is password-protected"])
        }
        return doc
    }

    static func write(_ doc: PDFDocument, to url: URL) throws {
        guard let data = doc.dataRepresentation() else {
            throw NSError(domain: "PDFProcessor", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to write PDF file to destination."])
        }
        try data.write(to: url, options: .atomic)
    }
}
