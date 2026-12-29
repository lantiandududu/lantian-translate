import CoreGraphics
import CoreML
import CoreText
import Foundation
import Vision

public struct OCRTextBlock: Equatable, Sendable {
    public let text: String
    /// Normalized Vision bounding box (origin at bottom-left, range 0...1).
    public let boundingBox: CGRect

    public init(text: String, boundingBox: CGRect) {
        self.text = text
        self.boundingBox = boundingBox
    }
}

public enum OCRError: LocalizedError {
    case emptySelection
    case noTextDetected
    case recognitionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .emptySelection:
            return "选区过小，请重新框选包含文字的区域。"
        case .noTextDetected:
            return "未在选区内识别到文字，请重新框选。"
        case .recognitionFailed(let reason):
            return "文字识别失败：\(reason)"
        }
    }
}

public enum OCRService {
    /// Preferred multilingual recognition languages for Apple Vision.
    public static let preferredLanguages: [String] = [
        "zh-Hans",
        "zh-Hant",
        "en-US",
        "ja-JP",
        "ko-KR",
        "fr-FR",
        "de-DE",
        "es-ES",
        "ru-RU"
    ]

    /// Preloads both Vision's text detector AND multilingual text recognizer in the background
    /// using a synthetic image containing actual EN/ZH/JA/KO text.
    /// (A blank image only triggers the detector and leaves the recognizer cold for 10+ seconds!)
    public static func warmUp() {
        DispatchQueue.global(qos: .userInitiated).async {
            let activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep],
                reason: "Preload Apple Vision OCR models"
            )
            defer { ProcessInfo.processInfo.endActivity(activity) }

            guard let image = makeWarmUpTextImage() else {
                return
            }
            let request = makeTextRequest()
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            _ = try? handler.perform([request])
        }
    }

    private static func makeWarmUpTextImage() -> CGImage? {
        let width = 560
        let height = 160
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [1, 1, 1, 1])!)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // Draw crisp multilingual glyphs via CoreText (no AppKit dependency needed in Core library).
        let lines = [
            "Hello DeepSeek Flash",
            "岚天翻译 今日は 안녕"
        ]
        for (index, line) in lines.enumerated() {
            let font = CTFontCreateWithName("PingFangSC-Regular" as CFString, 30, nil)
            let attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(colorSpace: colorSpace, components: [0, 0, 0, 1])!
            ]
            let attrStr = NSAttributedString(string: line, attributes: attrs)
            let ctLine = CTLineCreateWithAttributedString(attrStr)
            ctx.textPosition = CGPoint(x: 24, y: CGFloat(height - 56 - index * 64))
            CTLineDraw(ctLine, ctx)
        }

        return ctx.makeImage()
    }

    private static func makeTextRequest() -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        request.recognitionLanguages = preferredLanguages

        // Pin Vision compute stages to CPU to avoid macOS Neural Engine/XPC 30s cold stalls.
        // Benchmarks on Apple Silicon: ~300ms cold, ~80ms warm with full multilingual accuracy.
        if let supported = try? request.supportedComputeStageDevices {
            for (stage, devices) in supported {
                if let cpu = devices.first(where: { if case .cpu = $0 { return true }; return false }) {
                    request.setComputeDevice(cpu, for: stage)
                }
            }
        }
        return request
    }

    /// Runs offline Apple Vision text recognition on a cropped CGImage.
    public static func recognizeText(in image: CGImage) async throws -> String {
        guard image.width >= 4, image.height >= 4 else {
            throw OCRError.emptySelection
        }

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = makeTextRequest()

                let handler = VNImageRequestHandler(cgImage: image, options: [:])
                do {
                    try handler.perform([request])
                    let observations = request.results ?? []
                    let blocks: [OCRTextBlock] = observations.compactMap { observation in
                        guard let candidate = observation.topCandidates(1).first else { return nil }
                        let cleaned = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !cleaned.isEmpty else { return nil }
                        return OCRTextBlock(text: cleaned, boundingBox: observation.boundingBox)
                    }

                    let joined = assembleReadingOrderText(from: blocks)
                    if joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        continuation.resume(throwing: OCRError.noTextDetected)
                    } else {
                        continuation.resume(returning: joined)
                    }
                } catch {
                    continuation.resume(throwing: OCRError.recognitionFailed(error.localizedDescription))
                }
            }
        }
    }

    /// Sorts Vision observations into natural reading order (top-to-bottom, left-to-right)
    /// and merges same-line fragments while preserving paragraph breaks.
    public static func assembleReadingOrderText(from blocks: [OCRTextBlock]) -> String {
        guard !blocks.isEmpty else { return "" }

        // Group into visual lines by vertical overlap / midY proximity.
        let sortedByTop = blocks.sorted { lhs, rhs in
            if abs(lhs.boundingBox.midY - rhs.boundingBox.midY) > 0.001 {
                return lhs.boundingBox.midY > rhs.boundingBox.midY
            }
            return lhs.boundingBox.minX < rhs.boundingBox.minX
        }

        struct VisualLine {
            var blocks: [OCRTextBlock]
            var minY: CGFloat
            var maxY: CGFloat
            var height: CGFloat { max(maxY - minY, 0.001) }
            var midY: CGFloat { (minY + maxY) * 0.5 }
        }

        var lines: [VisualLine] = []
        for block in sortedByTop {
            let b = block.boundingBox
            if let index = lines.firstIndex(where: { line in
                let overlap = min(line.maxY, b.maxY) - max(line.minY, b.minY)
                let minHeight = min(line.height, max(b.height, 0.001))
                let closeMid = abs(line.midY - b.midY) <= max(line.height, b.height) * 0.5
                return (overlap / minHeight) >= 0.45 || closeMid
            }) {
                lines[index].blocks.append(block)
                lines[index].minY = min(lines[index].minY, b.minY)
                lines[index].maxY = max(lines[index].maxY, b.maxY)
            } else {
                lines.append(VisualLine(blocks: [block], minY: b.minY, maxY: b.maxY))
            }
        }

        lines.sort { $0.midY > $1.midY }

        var renderedLines: [(text: String, minY: CGFloat, maxY: CGFloat, height: CGFloat, minX: CGFloat)] = []
        for line in lines {
            let ordered = line.blocks.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
            var lineText = ""
            for (idx, block) in ordered.enumerated() {
                if idx == 0 {
                    lineText = block.text
                } else {
                    let prev = ordered[idx - 1]
                    let gap = block.boundingBox.minX - prev.boundingBox.maxX
                    let separator = shouldInsertSpace(between: lineText, and: block.text, horizontalGap: gap, lineHeight: line.height) ? " " : ""
                    lineText += separator + block.text
                }
            }
            let minX = ordered.first?.boundingBox.minX ?? 0
            renderedLines.append((lineText, line.minY, line.maxY, line.height, minX))
        }

        var output = ""
        for (idx, current) in renderedLines.enumerated() {
            if idx == 0 {
                output = current.text
                continue
            }
            let prev = renderedLines[idx - 1]
            let verticalGap = prev.minY - current.maxY
            let avgHeight = (prev.height + current.height) * 0.5

            if verticalGap > avgHeight * 0.85 {
                output += "\n\n" + current.text
            } else {
                output += "\n" + current.text
            }
        }

        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func shouldInsertSpace(
        between left: String,
        and right: String,
        horizontalGap: CGFloat,
        lineHeight: CGFloat
    ) -> Bool {
        guard let lastScalar = left.unicodeScalars.last,
              let firstScalar = right.unicodeScalars.first else {
            return false
        }
        if CharacterSet.whitespaces.contains(lastScalar) || CharacterSet.whitespaces.contains(firstScalar) {
            return false
        }
        if isCJKScalar(lastScalar) && isCJKScalar(firstScalar) {
            // Only insert space if there is a clearly wide columnar gap.
            return horizontalGap > lineHeight * 0.8
        }
        return true
    }

    private static func isCJKScalar(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x3000...0x303F, // CJK punctuation
             0x3040...0x309F, // Hiragana
             0x30A0...0x30FF, // Katakana
             0x4E00...0x9FFF, // CJK Unified Ideographs
             0x3400...0x4DBF, // CJK Extension A
             0xAC00...0xD7AF, // Hangul Syllables
             0xFF00...0xFFEF: // Fullwidth forms
            return true
        default:
            return false
        }
    }
}
