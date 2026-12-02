import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import PDFKit

public enum ImageProcessor {

    // MARK: - Format Conversion & Compression
    /// Converts an image, PDF, audio/video, document or archive to `targetFormat`.
    /// If `outputURL` keeps the input's extension (the Compress tool), the file is re-encoded smaller in its own format.
    /// Never overwrites anything: returns the URL actually written ("name 2.ext" when `outputURL` already exists).
    /// Synchronous and potentially slow (ffmpeg): call off the main thread.
    @discardableResult
    public static func convert(
        inputURL: URL,
        targetFormat: ConversionFormat,
        compressionQuality: Double = 0.85,
        outputURL requestedURL: URL
    ) throws -> URL {
        let outputURL = ToolRunner.uniqueURL(requestedURL)
        let inExt = inputURL.pathExtension.lowercased()

        if !inExt.isEmpty && inExt == requestedURL.pathExtension.lowercased() {
            try compress(inputURL: inputURL, outputURL: outputURL, quality: compressionQuality)
            return outputURL
        }

        switch targetFormat {
        case .zip:
            try ArchiveProcessor.zip(inputURL, to: outputURL)
        case .mp4, .mov, .mp3, .m4a, .wav, .aiff:
            try AudioVideoProcessor.transcode(inputURL: inputURL, outputURL: outputURL)
        case .gif where FileKind.video.contains(inExt):
            try AudioVideoProcessor.transcode(inputURL: inputURL, outputURL: outputURL)
        case .docx, .txt, .md, .html:
            try DocumentConverter.convert(inputURL: inputURL, to: targetFormat, outputURL: outputURL)
        case .pdf where FileKind.document.contains(inExt):
            try DocumentConverter.convert(inputURL: inputURL, to: .pdf, outputURL: outputURL)
        case .pdf:
            guard let image = NSImage(contentsOf: inputURL), let page = PDFPage(image: image) else {
                throw ToolRunner.error("Failed to create PDF from \(inputURL.lastPathComponent)")
            }
            let pdfDoc = PDFDocument()
            pdfDoc.insert(page, at: 0)
            guard pdfDoc.write(to: outputURL) else {
                throw ToolRunner.error("Failed to write \(outputURL.lastPathComponent)")
            }
        default:
            if inExt == "pdf" {
                try renderPDFPages(inputURL, to: outputURL, format: targetFormat, quality: compressionQuality)
            } else {
                try writeCGImage(loadImage(inputURL), to: outputURL, format: targetFormat, quality: compressionQuality)
            }
        }
        return outputURL
    }

    /// Re-encodes in the same format; fails (and leaves nothing behind) if the result isn't smaller.
    static func compress(inputURL: URL, outputURL: URL, quality: Double) throws {
        let ext = inputURL.pathExtension.lowercased()
        if FileKind.video.contains(ext) || FileKind.audio.contains(ext) {
            try AudioVideoProcessor.compressMedia(inputURL: inputURL, outputURL: outputURL)
        } else if ext == "pdf" {
            try PDFProcessor.compress(inputURL: inputURL, outputURL: outputURL)
        } else if ext == "webp" {
            try encodeWebP(cgImage: loadImage(inputURL), outputURL: outputURL, quality: quality)
        } else if FileKind.image.contains(ext),
                  let source = CGImageSourceCreateWithURL(inputURL as CFURL, nil),
                  let type = CGImageSourceGetType(source),
                  let destination = CGImageDestinationCreateWithURL(outputURL as CFURL, type, 1, nil) {
            // Original pixels and metadata (orientation, color profile), just a lower quality setting.
            let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
            CGImageDestinationAddImageFromSource(destination, source, 0, options as CFDictionary)
            guard CGImageDestinationFinalize(destination) else {
                try? FileManager.default.removeItem(at: outputURL)
                throw ToolRunner.error("Failed to encode \(outputURL.lastPathComponent)")
            }
        } else {
            throw ToolRunner.error("Compression isn't supported for .\(ext) files")
        }

        let size = { (url: URL) in (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
        if size(outputURL) >= size(inputURL) {
            try? FileManager.default.removeItem(at: outputURL)
            throw ToolRunner.error("\(inputURL.lastPathComponent) is already compact; re-encoding would not make it smaller")
        }
    }

    /// Full-resolution decode with EXIF orientation applied (so rotated phone photos stay upright).
    static func loadImage(_ url: URL) throws -> CGImage {
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = props[kCGImagePropertyPixelWidth] as? Int,
           let height = props[kCGImagePropertyPixelHeight] as? Int {
            if (props[kCGImagePropertyOrientation] as? Int ?? 1) == 1,
               let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                return image
            }
            // Rotated/flipped: let ImageIO apply the orientation at full size.
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(width, height)
            ]
            if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return image
            }
        }
        // ImageIO can't decode SVG; NSImage can on newer macOS.
        if let image = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return image
        }
        throw ToolRunner.error("Could not decode image at \(url.lastPathComponent)")
    }

    /// PDF → image: page 1 goes to `outputURL`, further pages to "name page N.ext" next to it.
    private static func renderPDFPages(_ pdfURL: URL, to outputURL: URL, format: ConversionFormat, quality: Double) throws {
        let document = try PDFProcessor.openDocument(pdfURL)
        let dir = outputURL.deletingLastPathComponent()
        let base = outputURL.deletingPathExtension().lastPathComponent
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            let pageURL = index == 0 ? outputURL
                : ToolRunner.uniqueURL(dir.appendingPathComponent("\(base) page \(index + 1).\(outputURL.pathExtension)"))
            try writeCGImage(render(page, scale: 2), to: pageURL, format: format, quality: quality)
        }
    }

    private static func render(_ page: PDFPage, scale: CGFloat) throws -> CGImage {
        let box = page.bounds(for: .cropBox)
        let sideways = (page.rotation / 90) % 2 != 0
        let width = Int(((sideways ? box.height : box.width) * scale).rounded())
        let height = Int(((sideways ? box.width : box.height) * scale).rounded())
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw ToolRunner.error("Could not allocate page bitmap")
        }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        page.transform(context, for: .cropBox)
        page.draw(with: .cropBox, to: context)
        guard let image = context.makeImage() else { throw ToolRunner.error("Could not render PDF page") }
        return image
    }

    private static func writeCGImage(
        _ cgImage: CGImage,
        to outputURL: URL,
        format: ConversionFormat,
        quality: Double
    ) throws {
        let type: UTType
        switch format {
        case .webp:
            try encodeWebP(cgImage: cgImage, outputURL: outputURL, quality: quality)
            return
        case .png: type = .png
        case .jpeg: type = .jpeg
        case .heic: type = .heic
        case .tiff: type = .tiff
        case .bmp: type = .bmp
        case .gif: type = .gif
        case .avif: type = UTType("public.avif") ?? .heic
        default:
            throw ToolRunner.error("\(format.rawValue) is not an image format")
        }
        try writeImage(cgImage, to: outputURL, type: type, quality: quality)
    }

    private static func writeImage(_ cgImage: CGImage, to outputURL: URL, type: UTType, quality: Double) throws {
        guard let destination = CGImageDestinationCreateWithURL(outputURL as CFURL, type.identifier as CFString, 1, nil) else {
            throw ToolRunner.error("This Mac can't encode \(type.preferredFilenameExtension?.uppercased() ?? type.identifier) images")
        }
        // JPEG has no alpha: composite onto white instead of letting transparent pixels turn black.
        let image = (type == .jpeg && hasAlpha(cgImage)) ? flattenedOnWhite(cgImage) : cgImage
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: outputURL)
            throw ToolRunner.error("Failed to encode \(outputURL.lastPathComponent)")
        }
    }

    private static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: return true
        }
    }

    private static func flattenedOnWhite(_ image: CGImage) -> CGImage {
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return image }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage() ?? image
    }

    // MARK: - WebP Encoder
    public static func findCWebP() -> String? {
        ToolRunner.path(for: "cwebp")
    }

    /// The bundled cwebp only reads PAM, so pixels are handed over as straight (non-premultiplied) RGBA.
    public static func encodeWebP(cgImage: CGImage, outputURL: URL, quality: Double = 0.85) throws {
        guard let cwebpPath = findCWebP() else {
            throw ToolRunner.error("cwebp executable not found. Ensure Tools/cwebp is bundled.", code: 404)
        }

        let width = cgImage.width
        let height = cgImage.height
        let bytesPerRow = width * 4
        var rawData = Data(count: height * bytesPerRow)
        let drawn = rawData.withUnsafeMutableBytes { ptr -> Bool in
            guard let context = CGContext(
                data: ptr.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            // Un-premultiply so semi-transparent edges don't darken.
            let px = ptr.bindMemory(to: UInt8.self)
            for i in stride(from: 0, to: px.count, by: 4) {
                let a = UInt32(px[i + 3])
                guard a > 0 && a < 255 else { continue }
                for c in 0..<3 { px[i + c] = UInt8(min(255, (UInt32(px[i + c]) * 255 + a / 2) / a)) }
            }
            return true
        }
        guard drawn else { throw ToolRunner.error("Could not allocate bitmap for WebP encoding") }

        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pam")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let header = "P7\nWIDTH \(width)\nHEIGHT \(height)\nDEPTH 4\nMAXVAL 255\nTUPLTYPE RGB_ALPHA\nENDHDR\n"
        FileManager.default.createFile(atPath: tempURL.path, contents: Data(header.utf8))
        let handle = try FileHandle(forWritingTo: tempURL)
        handle.seekToEndOfFile()
        handle.write(rawData)
        try handle.close()

        let qInt = max(1, min(100, Int(quality * 100)))
        do {
            try ToolRunner.run(cwebpPath, ["-quiet", "-q", "\(qInt)", "-alpha_q", "100", tempURL.path, "-o", outputURL.path])
        } catch {
            try? FileManager.default.removeItem(at: outputURL)
            throw error
        }
    }

    // MARK: - Frame Mockup Generator
    public static func generateMockup(
        sourceImage: NSImage,
        gradientPreset: FrameGradientPreset,
        padding: CGFloat = 64,
        cornerRadius: CGFloat = 20,
        shadowRadius: CGFloat = 28,
        canvasRatio: FrameCanvasRatio = .auto
    ) -> NSImage? {
        let imgSize = sourceImage.size
        guard imgSize.width > 0 && imgSize.height > 0 else { return nil }

        var targetWidth = imgSize.width + (padding * 2)
        var targetHeight = imgSize.height + (padding * 2)

        if let ratio = canvasRatio.ratio(originalWidth: imgSize.width, originalHeight: imgSize.height) {
            let currentRatio = targetWidth / targetHeight
            if currentRatio > ratio {
                targetHeight = targetWidth / ratio
            } else {
                targetWidth = targetHeight * ratio
            }
        }

        // Render into an explicit 1-point = 1-pixel bitmap: lockFocus would follow the screen scale
        // (2x pixels on Retina, with shadow blur/offset at half size).
        let canvasSize = NSSize(width: targetWidth.rounded(), height: targetHeight.rounded())
        guard let context = CGContext(
            data: nil,
            width: Int(canvasSize.width),
            height: Int(canvasSize.height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)

        // 1. Draw Background Gradient
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let cgColors = gradientPreset.colors.map { NSColor($0).cgColor } as CFArray
        let locations: [CGFloat] = [0.0, 1.0]

        if let gradient = CGGradient(colorsSpace: colorSpace, colors: cgColors, locations: locations) {
            // UnitPoint is top-left based; CoreGraphics is bottom-left based.
            let start = CGPoint(x: gradientPreset.startPoint.x * canvasSize.width, y: (1 - gradientPreset.startPoint.y) * canvasSize.height)
            let end = CGPoint(x: gradientPreset.endPoint.x * canvasSize.width, y: (1 - gradientPreset.endPoint.y) * canvasSize.height)
            context.drawLinearGradient(gradient, start: start, end: end, options: [])
        }

        // 2. Compute inner image frame centered
        let innerOriginX = (canvasSize.width - imgSize.width) / 2.0
        let innerOriginY = (canvasSize.height - imgSize.height) / 2.0
        let innerRect = NSRect(x: innerOriginX, y: innerOriginY, width: imgSize.width, height: imgSize.height)

        // 3. Draw Drop Shadow
        context.saveGState()
        let shadowColor = NSColor.black.withAlphaComponent(0.35).cgColor
        context.setShadow(offset: CGSize(width: 0, height: -shadowRadius * 0.4), blur: shadowRadius, color: shadowColor)

        // Clip to rounded rect
        let roundedPath = CGPath(roundedRect: innerRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        context.addPath(roundedPath)
        context.setFillColor(NSColor.black.cgColor)
        context.fillPath()
        context.restoreGState()

        // 4. Draw Image inside rounded clip
        context.saveGState()
        context.addPath(roundedPath)
        context.clip()

        sourceImage.draw(in: innerRect, from: NSRect(origin: .zero, size: imgSize), operation: .sourceOver, fraction: 1.0)

        // Subtle inner border
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.18).cgColor)
        context.setLineWidth(1.0)
        context.addPath(roundedPath)
        context.strokePath()

        context.restoreGState()

        guard let cgImage = context.makeImage() else { return nil }
        return NSImage(cgImage: cgImage, size: canvasSize)
    }
}
