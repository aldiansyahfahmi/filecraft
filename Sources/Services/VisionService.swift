import AppKit
import CoreImage
import Vision

public struct RecognizedBarcode: Sendable {
    public let payload: String
    public let symbology: String
}

public enum VisionService {

    // MARK: - Detect Barcodes / QR Codes
    // perform(_:) is synchronous, so results are read straight off the request (no continuation that
    // could be resumed twice when Vision both calls the completion handler and throws).
    public static func detectBarcodes(in image: NSImage) async -> [RecognizedBarcode] {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return []
        }
        let request = VNDetectBarcodesRequest()
        try? VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
        return (request.results ?? []).compactMap { obs -> RecognizedBarcode? in
            guard let payload = obs.payloadStringValue else { return nil }
            return RecognizedBarcode(payload: payload, symbology: obs.symbology.rawValue)
        }
    }

    // MARK: - Recognize Text (OCR)
    public static func recognizeText(in image: NSImage) async -> String {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return ""
        }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        try? VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    // MARK: - Generate QR Code
    public static func generateQRCode(from string: String, size: CGSize = CGSize(width: 512, height: 512)) -> NSImage? {
        guard let data = string.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else {
            return nil
        }

        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("H", forKey: "inputCorrectionLevel")

        guard let outputCI = filter.outputImage else { return nil }

        let scaleX = size.width / outputCI.extent.size.width
        let scaleY = size.height / outputCI.extent.size.height
        let transformed = outputCI.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))

        let rep = NSCIImageRep(ciImage: transformed)
        let nsImage = NSImage(size: size)
        nsImage.addRepresentation(rep)
        return nsImage
    }
}
