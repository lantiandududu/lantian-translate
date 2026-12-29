import AppKit
import CoreGraphics
import Foundation
import XCTest
@testable import LantianTranslateCore

final class CoreTests: XCTestCase {
    // MARK: - HotkeyMatcher Tests

    func testOptionRightShiftQuoteTriggers() {
        var matcher = HotkeyMatcher()
        let rightShiftFlags = HotkeyMatcher.flagShiftMask | HotkeyMatcher.deviceRightShiftMask
        matcher.handleFlagsChanged(keyCode: HotkeyMatcher.keyCodeRightShift, rawFlags: rightShiftFlags)

        let combinedFlags = HotkeyMatcher.flagAlternateMask | rightShiftFlags
        XCTAssertTrue(
            matcher.matchesKeyDown(
                keyCode: HotkeyMatcher.keyCodeQuote,
                rawFlags: combinedFlags,
                isAutoRepeat: false
            )
        )
    }

    func testOptionLeftShiftQuoteDoesNotTrigger() {
        var matcher = HotkeyMatcher()
        let leftShiftFlags = HotkeyMatcher.flagShiftMask | HotkeyMatcher.deviceLeftShiftMask
        matcher.handleFlagsChanged(keyCode: HotkeyMatcher.keyCodeLeftShift, rawFlags: leftShiftFlags)

        let combinedFlags = HotkeyMatcher.flagAlternateMask | leftShiftFlags
        XCTAssertFalse(
            matcher.matchesKeyDown(
                keyCode: HotkeyMatcher.keyCodeQuote,
                rawFlags: combinedFlags,
                isAutoRepeat: false
            )
        )
    }

    func testAutoRepeatAndExtraModifiersAreRejected() {
        var matcher = HotkeyMatcher()
        let baseFlags = HotkeyMatcher.flagAlternateMask | HotkeyMatcher.flagShiftMask | HotkeyMatcher.deviceRightShiftMask

        // Autorepeat should be ignored
        XCTAssertFalse(
            matcher.matchesKeyDown(
                keyCode: HotkeyMatcher.keyCodeQuote,
                rawFlags: baseFlags,
                isAutoRepeat: true
            )
        )

        // Adding Command should be rejected
        XCTAssertFalse(
            matcher.matchesKeyDown(
                keyCode: HotkeyMatcher.keyCodeQuote,
                rawFlags: baseFlags | HotkeyMatcher.flagCommandMask,
                isAutoRepeat: false
            )
        )

        // Old slash key should no longer trigger
        XCTAssertFalse(
            matcher.matchesKeyDown(
                keyCode: 0x2C,
                rawFlags: baseFlags,
                isAutoRepeat: false
            )
        )
    }

    func testFallbackRightShiftTrackingWithoutDeviceMask() {
        var matcher = HotkeyMatcher()
        // Keyboard sends Right Shift keyCode without device mask bits
        matcher.handleFlagsChanged(keyCode: HotkeyMatcher.keyCodeRightShift, rawFlags: HotkeyMatcher.flagShiftMask)
        XCTAssertTrue(matcher.isRightShiftDown)

        let flagsWithoutDeviceBits = HotkeyMatcher.flagAlternateMask | HotkeyMatcher.flagShiftMask
        XCTAssertTrue(
            matcher.matchesKeyDown(
                keyCode: HotkeyMatcher.keyCodeQuote,
                rawFlags: flagsWithoutDeviceBits,
                isAutoRepeat: false
            )
        )

        // Releasing shift resets right shift state
        matcher.handleFlagsChanged(keyCode: HotkeyMatcher.keyCodeRightShift, rawFlags: 0)
        XCTAssertFalse(matcher.isRightShiftDown)
    }

    func testCustomHotkeyRecordingAndMatching() {
        // Cmd + Shift + T (Left Shift -> .any so either shift works)
        let cmdShiftTFlags = HotkeyMatcher.flagCommandMask | HotkeyMatcher.flagShiftMask | HotkeyMatcher.deviceLeftShiftMask
        let recorded = HotkeyShortcut.fromRecordedKeyEvent(keyCode: 0x11, rawFlags: cmdShiftTFlags)
        XCTAssertEqual(
            recorded,
            HotkeyShortcut(keyCode: 0x11, useCommand: true, useControl: false, useOption: false, shiftMode: .any)
        )
        XCTAssertEqual(recorded?.shortDisplayString, "⇧ ⌘ T")

        var matcher = HotkeyMatcher(shortcut: recorded!)
        XCTAssertTrue(matcher.matchesKeyDown(keyCode: 0x11, rawFlags: cmdShiftTFlags, isAutoRepeat: false))
        // Right shift should also work when shiftMode is .any
        let rightVariant = HotkeyMatcher.flagCommandMask | HotkeyMatcher.flagShiftMask | HotkeyMatcher.deviceRightShiftMask
        XCTAssertTrue(matcher.matchesKeyDown(keyCode: 0x11, rawFlags: rightVariant, isAutoRepeat: false))
        // Extra Option should reject
        XCTAssertFalse(matcher.matchesKeyDown(keyCode: 0x11, rawFlags: cmdShiftTFlags | HotkeyMatcher.flagAlternateMask, isAutoRepeat: false))

        // Bare key without primary modifiers must be rejected
        XCTAssertNil(HotkeyShortcut.fromRecordedKeyEvent(keyCode: 0x00, rawFlags: 0))
        XCTAssertNil(HotkeyShortcut.fromRecordedKeyEvent(keyCode: 0x00, rawFlags: HotkeyMatcher.flagShiftMask))
    }

    func testLegacyConfigJSONDecodesWithDefaultHotkey() throws {
        let legacyJSON = #"{"apiKey":"sk-legacy","baseURL":"https://api.deepseek.com","model":"deepseek-flash","timeoutSeconds":25,"autoExpandSourceText":false}"#
        let decoded = try JSONDecoder().decode(AppConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.apiKey, "sk-legacy")
        XCTAssertEqual(decoded.hotkey, .default)
    }

    // MARK: - AppConfig & ConfigStore Tests

    func testChatCompletionsURLNormalization() throws {
        XCTAssertEqual(
            try AppConfig(baseURL: "https://api.deepseek.com").chatCompletionsURL().absoluteString,
            "https://api.deepseek.com/v1/chat/completions"
        )
        XCTAssertEqual(
            try AppConfig(baseURL: "https://api.deepseek.com/").chatCompletionsURL().absoluteString,
            "https://api.deepseek.com/v1/chat/completions"
        )
        XCTAssertEqual(
            try AppConfig(baseURL: "https://api.deepseek.com/v1").chatCompletionsURL().absoluteString,
            "https://api.deepseek.com/v1/chat/completions"
        )
        XCTAssertEqual(
            try AppConfig(baseURL: "https://ark.cn-beijing.volces.com/api/v3").chatCompletionsURL().absoluteString,
            "https://ark.cn-beijing.volces.com/api/v3/chat/completions"
        )
        XCTAssertEqual(
            try AppConfig(baseURL: "https://api.deepseek.com/chat/completions").chatCompletionsURL().absoluteString,
            "https://api.deepseek.com/chat/completions"
        )
        XCTAssertThrowsError(try AppConfig(baseURL: "not-a-url").chatCompletionsURL())
    }

    func testConfigStoreRoundTripAndRestrictivePermissions() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lantian-translate-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("config.json")
        let store = ConfigStore(fileURL: fileURL)

        let expected = AppConfig(
            apiKey: "sk-test-placeholder",
            baseURL: "https://api.deepseek.com",
            model: "deepseek-flash",
            timeoutSeconds: 20,
            autoExpandSourceText: true
        )
        try store.save(expected)
        let loaded = store.load()
        XCTAssertEqual(loaded, expected)

        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let posix = (attrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(posix, 0o600)
    }

    // MARK: - SSE Stream Parser Tests

    func testSSEStreamParsing() {
        XCTAssertEqual(SSEStreamParser.parseLine(""), .ignore)
        XCTAssertEqual(SSEStreamParser.parseLine(": keep-alive"), .ignore)
        XCTAssertEqual(SSEStreamParser.parseLine("data: [DONE]"), .done)

        let chunkLine = #"data: {"id":"1","choices":[{"index":0,"delta":{"content":"你好"}}]}"#
        XCTAssertEqual(SSEStreamParser.parseLine(chunkLine), .delta("你好"))

        let noSpaceLine = #"data:{"id":"2","choices":[{"index":0,"delta":{"content":"世界"}}]}"#
        XCTAssertEqual(SSEStreamParser.parseLine(noSpaceLine), .delta("世界"))

        let reasoningOnly = #"data: {"id":"3","choices":[{"index":0,"delta":{"reasoning_content":"思考中"}}]}"#
        XCTAssertEqual(SSEStreamParser.parseLine(reasoningOnly), .ignore)
    }

    func testDeepSeekRequestDisablesThinkingMode() throws {
        let client = DeepSeekClient()
        let url = URL(string: "https://api.deepseek.com/v1/chat/completions")!
        let request = try client.buildChatRequest(
            url: url,
            apiKey: "sk-placeholder",
            model: "deepseek-flash",
            systemPrompt: "Translate",
            userText: "Hello",
            stream: true,
            maxTokens: nil,
            timeout: 25
        )
        let bodyData = try XCTUnwrap(request.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        let thinking = try XCTUnwrap(json["thinking"] as? [String: Any])
        XCTAssertEqual(thinking["type"] as? String, "disabled")
        XCTAssertEqual(json["model"] as? String, "deepseek-flash")
        XCTAssertEqual(json["stream"] as? Bool, true)
    }

    func testClientRejectsMissingKeyAndEmptyInputBeforeNetwork() async {
        let client = DeepSeekClient()

        do {
            _ = try await client.streamTranslate(text: "Hello", config: AppConfig(apiKey: "")) { _ in }
            XCTFail("Expected missingAPIKey error")
        } catch let error as TranslationError {
            XCTAssertEqual(error, .missingAPIKey)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        do {
            _ = try await client.streamTranslate(text: "   \n  ", config: AppConfig(apiKey: "sk-placeholder")) { _ in }
            XCTFail("Expected emptyInput error")
        } catch let error as TranslationError {
            XCTAssertEqual(error, .emptyInput)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - Geometry Tests

    func testRetinaImageCropCoordinateConversion() {
        // 1440x900 logical view mapped to 2880x1800 Retina image (2x)
        let viewBounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
        // Top-left quadrant in AppKit coords (bottom-left origin): x=100..300, y=700..800
        let selection = CGRect(x: 100, y: 700, width: 200, height: 100)

        let crop = GeometryHelpers.imageCropRect(
            selectionInView: selection,
            viewBounds: viewBounds,
            imageWidth: 2880,
            imageHeight: 1800
        )

        // In top-left pixel coords: x=200, y=(900-800)*2=200, w=400, h=200
        XCTAssertEqual(crop, CGRect(x: 200, y: 200, width: 400, height: 200))
    }

    func testToolbarNeverClipsOutsideScreenBounds() {
        let container = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let toolbarSize = CGSize(width: 246, height: 40)

        // Selection near bottom edge -> toolbar flips above selection
        let bottomSelection = CGRect(x: 500, y: 10, width: 300, height: 120)
        let frame = GeometryHelpers.toolbarFrame(for: bottomSelection, toolbarSize: toolbarSize, in: container)
        XCTAssertTrue(container.contains(frame))
        XCTAssertGreaterThan(frame.minY, bottomSelection.maxY)

        // Fullscreen selection -> toolbar fits inside bounds
        let fullFrame = GeometryHelpers.toolbarFrame(for: container, toolbarSize: toolbarSize, in: container)
        XCTAssertTrue(container.contains(fullFrame))
    }

    func testResultWindowStaysInsideVisibleFrame() {
        let visible = CGRect(x: 0, y: 40, width: 1440, height: 835)
        let windowSize = CGSize(width: 440, height: 300)

        let topRightAnchor = CGRect(x: 1250, y: 760, width: 180, height: 100)
        let placed = GeometryHelpers.resultWindowFrame(
            anchorScreenRect: topRightAnchor,
            windowSize: windowSize,
            visibleFrame: visible
        )
        XCTAssertTrue(visible.contains(placed))
    }

    func testWindowResizesForSourceExpansionWithoutLeavingVisibleFrame() {
        let visible = CGRect(x: 0, y: 40, width: 1440, height: 835)
        let current = CGRect(x: 400, y: 60, width: 520, height: 360)

        let expanded = GeometryHelpers.resizedWindowFrame(
            currentFrame: current,
            heightDelta: 132,
            minHeight: 240,
            maxHeight: 780,
            visibleFrame: visible
        )
        XCTAssertEqual(expanded.height, 492)
        XCTAssertTrue(visible.contains(expanded))

        let collapsed = GeometryHelpers.resizedWindowFrame(
            currentFrame: expanded,
            heightDelta: -132,
            minHeight: 240,
            maxHeight: 780,
            visibleFrame: visible
        )
        XCTAssertEqual(collapsed.height, 360)
        XCTAssertTrue(visible.contains(collapsed))
    }

    // MARK: - OCR Assembly & Real Vision OCR Test

    func testOCRReadingOrderAssembly() {
        let blocks = [
            OCRTextBlock(text: "World", boundingBox: CGRect(x: 0.45, y: 0.80, width: 0.2, height: 0.08)),
            OCRTextBlock(text: "Hello", boundingBox: CGRect(x: 0.10, y: 0.80, width: 0.2, height: 0.08)),
            OCRTextBlock(text: "Second paragraph", boundingBox: CGRect(x: 0.10, y: 0.40, width: 0.5, height: 0.08))
        ]
        let joined = OCRService.assembleReadingOrderText(from: blocks)
        XCTAssertEqual(joined, "Hello World\n\nSecond paragraph")
    }

    func testRealAppleVisionOCRRecognizesMultilingualFast() async throws {
        let image = try makeSyntheticTextImage(lines: [
            "Hello DeepSeek Flash",
            "今日はいい天気ですね",
            "안녕하세요 반갑습니다",
            "岚天翻译多语言测试"
        ])
        let start = CFAbsoluteTimeGetCurrent()
        let recognized = try await OCRService.recognizeText(in: image)
        let elapsed = CFAbsoluteTimeGetCurrent() - start

        XCTAssertLessThan(elapsed, 5.0, "OCR unexpectedly slow: \(elapsed)s")
        XCTAssertTrue(recognized.localizedCaseInsensitiveContains("DeepSeek"), "Unexpected OCR result: \(recognized)")
        XCTAssertTrue(recognized.contains("天気"), "Unexpected OCR result: \(recognized)")
        XCTAssertTrue(recognized.contains("안녕"), "Unexpected OCR result: \(recognized)")
        XCTAssertTrue(recognized.contains("翻译"), "Unexpected OCR result: \(recognized)")
    }

    private func makeSyntheticTextImage(lines: [String]) throws -> CGImage {
        let width = 900
        let height = 360
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 36, weight: .medium),
            .foregroundColor: NSColor.black
        ]
        for (index, line) in lines.enumerated() {
            let y = CGFloat(height) - CGFloat(72 + index * 70)
            NSAttributedString(string: line, attributes: attrs).draw(at: NSPoint(x: 36, y: y))
        }
        NSGraphicsContext.restoreGraphicsState()

        guard let cgImage = rep.cgImage else {
            throw NSError(domain: "CoreTests", code: 1)
        }
        return cgImage
    }
}
