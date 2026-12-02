import Foundation
import CoreGraphics
import ImageIO
import PDFKit
import UniformTypeIdentifiers

public struct MetadataReport: Sendable {
    public let strippedKeys: [String]
    public let hadGPS: Bool
    public let cameraModel: String?
    public let originalSize: Int64
    public let cleanedSize: Int64
}

public enum MetadataCleaner {
    public static func inspect(fileURL: URL) -> [String: Any] {
        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else {
            return [:]
        }
        return props
    }

    /// Images: EXIF/GPS/IPTC/XMP/MakerNotes. Audio/video: container + stream tags, chapters and data
    /// (timed GPS) tracks via ffmpeg stream copy. PDF: document info. Synchronous: call off the main thread.
    @discardableResult
    public static func cleanMetadata(at inputURL: URL, outputURL: URL) throws -> MetadataReport {
        let ext = inputURL.pathExtension.lowercased()
        if FileKind.video.contains(ext) || FileKind.audio.contains(ext) {
            return try cleanMedia(inputURL: inputURL, outputURL: outputURL)
        }
        if ext == "pdf" {
            return try cleanPDF(inputURL: inputURL, outputURL: outputURL)
        }
        return try cleanImage(inputURL: inputURL, outputURL: outputURL)
    }

    public static func cleanImage(inputURL: URL, outputURL requestedURL: URL) throws -> MetadataReport {
        guard let source = CGImageSourceCreateWithURL(inputURL as CFURL, nil),
              let sourceType = CGImageSourceGetType(source) else {
            throw NSError(domain: "MetadataCleaner", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to read image source"])
        }
        let outputURL = ToolRunner.uniqueURL(requestedURL)

        let originalProps = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] ?? [:]
        let hadGPS = originalProps[kCGImagePropertyGPSDictionary as String] != nil

        var cameraModel: String? = nil
        if let tiffDict = originalProps[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            cameraModel = tiffDict[kCGImagePropertyTIFFModel as String] as? String
        }

        // 1. Lossless: copy the compressed image data with a metadata block holding only the orientation.
        let metadata = CGImageMetadataCreateMutable()
        if let orientation = originalProps[kCGImagePropertyOrientation as String] {
            CGImageMetadataSetValueMatchingImageProperty(metadata, kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFOrientation, orientation as CFTypeRef)
        }
        let copyOptions: [CFString: Any] = [
            kCGImageDestinationMetadata: metadata,
            kCGImageDestinationMergeMetadata: false,
            kCGImageMetadataShouldExcludeGPS: true,
            kCGImageMetadataShouldExcludeXMP: true
        ]
        if let destination = CGImageDestinationCreateWithURL(outputURL as CFURL, sourceType, 1, nil),
           CGImageDestinationCopyImageSource(destination, source, copyOptions as CFDictionary, nil),
           isClean(outputURL) {
            return report(inputURL, outputURL, originalProps, hadGPS, cameraModel)
        }

        // 2. Fallback: re-encode the pixels, explicitly nulling every metadata dictionary.
        guard let destination = CGImageDestinationCreateWithURL(outputURL as CFURL, sourceType, 1, nil) else {
            throw NSError(domain: "MetadataCleaner", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to create destination"])
        }
        var cleanProps: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.95,
            kCGImageMetadataShouldExcludeGPS: true,
            kCGImageMetadataShouldExcludeXMP: true,
            kCGImagePropertyExifDictionary: kCFNull as Any,
            kCGImagePropertyGPSDictionary: kCFNull as Any,
            kCGImagePropertyIPTCDictionary: kCFNull as Any,
            kCGImagePropertyTIFFDictionary: kCFNull as Any,
            kCGImagePropertyMakerAppleDictionary: kCFNull as Any
        ]
        if let orientation = originalProps[kCGImagePropertyOrientation as String] {
            cleanProps[kCGImagePropertyOrientation] = orientation
        }
        CGImageDestinationAddImageFromSource(destination, source, 0, cleanProps as CFDictionary)
        guard CGImageDestinationFinalize(destination), isClean(outputURL) else {
            try? FileManager.default.removeItem(at: outputURL)
            throw NSError(domain: "MetadataCleaner", code: 4, userInfo: [NSLocalizedDescriptionKey: "Failed to write clean image"])
        }
        return report(inputURL, outputURL, originalProps, hadGPS, cameraModel)
    }

    /// Verifies the written file really has no GPS, camera, IPTC or maker data left.
    private static func isClean(_ url: URL) -> Bool {
        let props = inspect(fileURL: url)
        guard !props.isEmpty else { return false }
        let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
        return props[kCGImagePropertyGPSDictionary as String] == nil
            && props[kCGImagePropertyIPTCDictionary as String] == nil
            && props[kCGImagePropertyMakerAppleDictionary as String] == nil
            && tiff[kCGImagePropertyTIFFModel as String] == nil
            && tiff[kCGImagePropertyTIFFMake as String] == nil
    }

    private static func report(_ inputURL: URL, _ outputURL: URL, _ originalProps: [String: Any], _ hadGPS: Bool, _ cameraModel: String?) -> MetadataReport {
        let origSize = (try? inputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let cleanSize = (try? outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0

        var stripped: [String] = []
        if originalProps[kCGImagePropertyExifDictionary as String] != nil { stripped.append("EXIF Metadata") }
        if hadGPS { stripped.append("GPS Coordinates & Location") }
        if originalProps[kCGImagePropertyMakerAppleDictionary as String] != nil { stripped.append("Apple MakerNotes & Sensor Data") }
        if originalProps[kCGImagePropertyTIFFDictionary as String] != nil { stripped.append("Camera & Software Tags") }
        if originalProps[kCGImagePropertyIPTCDictionary as String] != nil { stripped.append("IPTC / Author Tags") }

        return MetadataReport(
            strippedKeys: stripped,
            hadGPS: hadGPS,
            cameraModel: cameraModel,
            originalSize: Int64(origSize),
            cleanedSize: Int64(cleanSize)
        )
    }

    private static func cleanMedia(inputURL: URL, outputURL: URL) throws -> MetadataReport {
        let out = ToolRunner.uniqueURL(outputURL)
        try ToolRunner.ffmpeg(input: inputURL, output: out, [
            "-map", "0:v?", "-map", "0:a?", "-map", "0:s?",
            "-map_metadata", "-1", "-map_chapters", "-1", "-c", "copy"
        ])
        return report(inputURL, out, [:], false, nil, stripped: ["Container & Stream Tags (title, location, device, dates)", "Chapters & Timed Metadata Tracks"])
    }

    private static func cleanPDF(inputURL: URL, outputURL: URL) throws -> MetadataReport {
        let doc = try PDFProcessor.openDocument(inputURL)
        let keys = (doc.documentAttributes ?? [:]).keys.map { "\($0)" }.sorted()
        doc.documentAttributes = [:]
        let out = ToolRunner.uniqueURL(outputURL)
        try PDFProcessor.write(doc, to: out)
        return report(inputURL, out, [:], false, nil, stripped: keys.isEmpty ? [] : ["Document Info (\(keys.joined(separator: ", ")))"])
    }

    private static func report(_ inputURL: URL, _ outputURL: URL, _ originalProps: [String: Any], _ hadGPS: Bool, _ cameraModel: String?, stripped: [String]) -> MetadataReport {
        let base = report(inputURL, outputURL, originalProps, hadGPS, cameraModel)
        return MetadataReport(strippedKeys: stripped, hadGPS: hadGPS, cameraModel: cameraModel,
                              originalSize: base.originalSize, cleanedSize: base.cleanedSize)
    }
}
