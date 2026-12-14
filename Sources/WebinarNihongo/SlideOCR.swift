import Vision
import CoreImage
import ImageIO
import WebinarCore

struct SlideBlock: Identifiable {
    let id: Int
    let english: String
    let bounds: CGRect
    let lineHeight: CGFloat
    var japanese: String?
}
enum SlideEvent { case changed; case ready([SlideBlock]) }
actor SlideOCR {
    private var stability = SlideStability()
    private let ci = CIContext(options: [.useSoftwareRenderer: false])
    private var previousJPEG: Data?
    private var browserBlocks: [SlideBlock] = []
    func reset() {
        stability = SlideStability()
        previousJPEG = nil
        browserBlocks.removeAll()
    }
    // Unit rectangle in Vision coordinates: origin bottom-left.
    func detect(_ pixel: CVPixelBuffer, region: CGRect) throws -> SlideEvent? {
        guard region.minX.isFinite, region.minY.isFinite, region.width.isFinite, region.height.isFinite,
              region.minX >= 0, region.minY >= 0, region.width > 0, region.height > 0,
              region.maxX <= 1, region.maxY <= 1 else { throw AppError.message("OCR領域は0〜1の範囲で指定してください") }
        let image = CIImage(cvPixelBuffer: pixel)
        let rect = CGRect(x: image.extent.width * region.minX, y: image.extent.height * region.minY,
                          width: image.extent.width * region.width, height: image.extent.height * region.height)
        guard let cropped = ci.createCGImage(image.cropped(to: rect), from: rect) else { return nil }
        return try detect(cropped)
    }

    func detect(jpeg: Data) throws -> SlideEvent? {
        guard jpeg != previousJPEG else { return nil }
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...800).contains(width), (1...800).contains(height),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw AppError.message("スライド画像の形式を確認できません")
        }
        // Speaker motion can prevent the full video from becoming visually still.
        // Compare recognized slide text and retain a little tolerance for OCR box jitter.
        let blocks = try recognize(image, groupLines: true)
        previousJPEG = jpeg
        let unchanged = blocks.count == browserBlocks.count && zip(blocks, browserBlocks).allSatisfy { a, b in
            a.english == b.english && abs(a.bounds.midX - b.bounds.midX) < 0.025 &&
                abs(a.bounds.midY - b.bounds.midY) < 0.025
        }
        guard !unchanged else { return nil }
        browserBlocks = blocks
        return .ready(blocks)
    }

    private func detect(_ cropped: CGImage) throws -> SlideEvent? {
        var fingerprint = [UInt8](repeating: 0, count: 64 * 36)
        let ready = fingerprint.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: 64, height: 36, bitsPerComponent: 8,
                bytesPerRow: 64, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(cropped, in: CGRect(x: 0, y: 0, width: 64, height: 36)); return true
        }
        guard ready else { return nil }
        let previousRevision = stability.revision
        let stable = stability.observe(fingerprint)
        if stability.revision != previousRevision { return .changed }
        guard stable else { return nil }
        return .ready(try recognize(cropped))
    }

    private func recognize(_ cropped: CGImage, groupLines: Bool = false) throws -> [SlideBlock] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate; request.recognitionLanguages = ["en-US"]
        request.usesLanguageCorrection = true
        try VNImageRequestHandler(cgImage: cropped).perform([request])
        let observations = (request.results ?? []).sorted {
            if abs($0.boundingBox.midY - $1.boundingBox.midY) > 0.02 { return $0.boundingBox.midY > $1.boundingBox.midY }
            return $0.boundingBox.minX < $1.boundingBox.minX
        }
        let recognized = observations.prefix(40).compactMap { observation -> (String, String?, CGRect)? in
            let candidates = observation.topCandidates(groupLines ? 3 : 1).map(\.string)
            guard let text = candidates.first, text.contains(where: \.isLetter) else { return nil }
            // Some typefaces make a capital I indistinguishable from a lower-case l.
            // Only take the correction when Vision also recognized that alternative.
            let ai = text.replacingOccurrences(of: #"\bAl\b"#, with: "AI", options: .regularExpression)
            let alternative = ai != text && candidates.dropFirst().contains(ai) ? ai : nil
            return (text, alternative, observation.boundingBox)
        }
        let technicalSlide = groupLines && recognized.contains { text, _, _ in
            text.range(of: #"\b(cybersecurity|governance|artificial intelligence|machine learning|generative)\b"#,
                       options: [.regularExpression, .caseInsensitive]) != nil
        }
        let lines = recognized.map { text, alternative, bounds in
            SlideTextRegion(text: technicalSlide ? (alternative ?? text) : text, bounds: bounds)
        }
        let regions = groupLines ? SlideTextRegion.group(lines) : lines
        return regions.enumerated().map { index, region in
            SlideBlock(id: index + 1, english: region.text, bounds: region.bounds, lineHeight: region.lineHeight)
        }
    }
}
