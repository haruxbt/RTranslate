import Vision
import CoreImage
import ImageIO
import WebinarCore

struct SlideBlock: Identifiable {
    let id: Int
    let english: String
    let bounds: CGRect
    let lineHeight: CGFloat
    let container: CGRect?
    var japanese: String?
}
enum SlideEvent { case changed; case ready([SlideBlock]) }
actor SlideOCR {
    private var stability = SlideStability()
    private let ci = CIContext(options: [.useSoftwareRenderer: false])
    private var previousJPEG: Data?
    private var browserBlocks: [SlideBlock] = []
    private var browserFrame: SlideEdgeMap?
    func reset() {
        stability = SlideStability()
        previousJPEG = nil
        browserBlocks.removeAll()
        browserFrame = nil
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
        let frame = SlideEdgeMap(image)
        defer { if browserFrame == nil { browserFrame = frame } }
        guard !unchanged else { return nil }
        if let frame, let previous = browserFrame, !browserBlocks.isEmpty,
           !frame.changed(from: previous, in: (browserBlocks + blocks).map(\.bounds)) {
            return nil
        }
        browserFrame = frame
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
        let rectangles = VNDetectRectanglesRequest()
        rectangles.minimumConfidence = 0.55
        rectangles.minimumSize = 0.06
        rectangles.minimumAspectRatio = 0.14
        rectangles.maximumObservations = 32
        let handler = VNImageRequestHandler(cgImage: cropped)
        try handler.perform([request])
        // Rectangle detection is optional. A failed layout request must not lose OCR.
        if groupLines { try? handler.perform([rectangles]) }
        let rectangleBounds: [CGRect] = (rectangles.results ?? []).map { $0.boundingBox }
        let candidates = rectangleBounds.filter { $0.width >= 0.12 && $0.height >= 0.045 }
        let boxes = candidates.sorted { first, second in
            first.width * first.height < second.width * second.height
        }
        func box(for bounds: CGRect) -> CGRect? {
            boxes.first { $0.insetBy(dx: -0.008, dy: -0.008).contains(bounds) }
        }
        let observations = (request.results ?? []).sorted {
            if abs($0.boundingBox.midY - $1.boundingBox.midY) > 0.02 { return $0.boundingBox.midY > $1.boundingBox.midY }
            return $0.boundingBox.minX < $1.boundingBox.minX
        }
        let recognized = observations.prefix(40).flatMap { observation -> [(String, String?, CGRect, CGRect?)] in
            let candidates = observation.topCandidates(groupLines ? 3 : 1)
            guard let candidate = candidates.first, candidate.string.contains(where: \.isLetter) else { return [] }
            let text = candidate.string
            let bounds = observation.boundingBox
            let container = box(for: bounds)
            let narrower = boxes.filter {
                $0 != container && $0.width < bounds.width * 0.96 &&
                    $0.minY < bounds.midY && $0.maxY > bounds.midY && $0.intersects(bounds)
            }
            if !narrower.isEmpty {
                // Vision can join words across several cards into one text observation.
                // Reconstruct the runs from word positions before grouping lines.
                var runs: [(String, String?, CGRect, CGRect?)] = []
                for word in text.split(whereSeparator: \.isWhitespace) {
                    guard let range = try? candidate.boundingBox(for: word.startIndex..<word.endIndex) else { continue }
                    let location = range.boundingBox
                    let owner = box(for: location)
                    if let last = runs.last, last.3 == owner {
                        runs[runs.count - 1] = (last.0 + " " + word, nil, last.2.union(location), owner)
                    } else {
                        runs.append((String(word), nil, location, owner))
                    }
                }
                if runs.count > 1 { return runs.filter { $0.0.contains(where: \.isLetter) } }
            }
            // Some typefaces make capital I indistinguishable from lower-case l.
            let ai = text.replacingOccurrences(of: #"\bAl\b"#, with: "AI", options: .regularExpression)
            let alternative = ai != text && candidates.dropFirst().contains { $0.string == ai } ? ai : nil
            return [(text, alternative, bounds, container)]
        }
        let technicalSlide = groupLines && recognized.contains { entry in
            entry.0.range(of: #"\b(cybersecurity|governance|artificial intelligence|machine learning|generative)\b"#,
                       options: [.regularExpression, .caseInsensitive]) != nil
        }
        let lines = recognized.map { text, alternative, bounds, container in
            SlideTextRegion(text: technicalSlide ? (alternative ?? text) : text, bounds: bounds, container: container)
        }
        // Embedded slides can be letterboxed beside the speaker. Prefer the
        // visible slide's bottom edge when a large panel contains most text.
        let slide = boxes.last { box in
            box.width > 0.5 && box.height > 0.45 &&
                lines.filter { box.contains($0.bounds) }.count * 2 > lines.count
        }
        let footer = slide.map { $0.minY + $0.height * 0.08 } ?? 0.05
        let regions = groupLines
            ? SlideTextRegion.group(lines.filter { $0.bounds.midY > footer && !$0.isActionLabel }).filter(\.hasMultipleWords)
            : lines
        return regions.enumerated().map { index, region in
            SlideBlock(id: index + 1, english: groupLines ? region.translationSource : region.text, bounds: region.bounds, lineHeight: region.lineHeight, container: region.container)
        }
    }
}


// Ignore OCR jitter when the pixels under the old and newly recognized text
// have the same edges. Motion elsewhere (such as a speaker inset) is irrelevant.
private struct SlideEdgeMap {
    private static let width = 384
    private static let height = 216
    private let edges: [UInt8]

    init?(_ image: CGImage) {
        let width = Self.width, height = Self.height
        var pixels = [UInt8](repeating: 0, count: width * height)
        let rendered = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard rendered else { return nil }
        var map = pixels
        for y in 0..<(height - 1) {
            for x in 0..<(width - 1) {
                let i = y * width + x
                let pixel = Int(pixels[i])
                map[i] = UInt8(max(abs(pixel - Int(pixels[i + 1])), abs(pixel - Int(pixels[i + width]))))
            }
        }
        edges = map
    }

    func changed(from previous: Self, in regions: [CGRect]) -> Bool {
        let width = Self.width, height = Self.height
        return regions.contains { rect in
            let x0 = max(0, Int(rect.minX * CGFloat(width)))
            let x1 = min(width - 1, Int(ceil(rect.maxX * CGFloat(width))))
            let y0 = max(0, Int((1 - rect.maxY) * CGFloat(height)))
            let y1 = min(height - 1, Int(ceil((1 - rect.minY) * CGFloat(height))))
            guard x0 < x1, y0 < y1 else { return false }
            var different = 0
            for y in y0..<y1 {
                for x in x0..<x1 {
                    let i = y * width + x
                    if abs(Int(edges[i]) - Int(previous.edges[i])) > 35 { different += 1 }
                }
            }
            return different >= max(5, (x1 - x0) * (y1 - y0) / 18)
        }
    }
}
