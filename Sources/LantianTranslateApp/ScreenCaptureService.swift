import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit

struct CapturedScreen {
    let screen: NSScreen
    let displayID: CGDirectDisplayID
    let image: CGImage
}

enum ScreenCaptureError: LocalizedError {
    case permissionDenied
    case noDisplaysFound
    case captureFailed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "需要「录屏与系统录音」权限才能框选屏幕内容。请在系统设置中勾选「岚天翻译」后重试。"
        case .noDisplaysFound:
            return "未检测到可截取的显示器。"
        case .captureFailed(let reason):
            return "屏幕截取失败：\(reason)"
        }
    }
}

enum ScreenCaptureService {
    @MainActor
    static func captureAllScreens() async throws -> [CapturedScreen] {
        guard PermissionsManager.isScreenRecordingGranted() else {
            PermissionsManager.requestScreenRecordingPrompt()
            throw ScreenCaptureError.permissionDenied
        }

        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            throw ScreenCaptureError.noDisplaysFound
        }

        var screensByID: [CGDirectDisplayID: NSScreen] = [:]
        var scaleByID: [CGDirectDisplayID: CGFloat] = [:]
        for screen in screens {
            if let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                let displayID = CGDirectDisplayID(screenNumber.uint32Value)
                screensByID[displayID] = screen
                scaleByID[displayID] = screen.backingScaleFactor
            }
        }

        let shareable: SCShareableContent
        do {
            shareable = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            if !PermissionsManager.isScreenRecordingGranted() {
                throw ScreenCaptureError.permissionDenied
            }
            throw ScreenCaptureError.captureFailed(error.localizedDescription)
        }

        let currentPID = ProcessInfo.processInfo.processIdentifier
        let ownWindows = shareable.windows.filter { $0.owningApplication?.processID == currentPID }

        let matchedDisplays = shareable.displays.filter { screensByID[$0.displayID] != nil }
        guard !matchedDisplays.isEmpty else {
            throw ScreenCaptureError.noDisplaysFound
        }

        let capturedPairs: [(CGDirectDisplayID, CGImage)] = try await withThrowingTaskGroup(of: (CGDirectDisplayID, CGImage).self) { group in
            for display in matchedDisplays {
                let scale = scaleByID[display.displayID] ?? 2.0
                let filter = SCContentFilter(display: display, excludingWindows: ownWindows)
                let config = SCStreamConfiguration()
                config.width = max(1, Int((CGFloat(display.width) * scale).rounded()))
                config.height = max(1, Int((CGFloat(display.height) * scale).rounded()))
                config.showsCursor = false
                config.scalesToFit = false
                config.pixelFormat = kCVPixelFormatType_32BGRA

                group.addTask {
                    let image = try await SCScreenshotManager.captureImage(
                        contentFilter: filter,
                        configuration: config
                    )
                    return (display.displayID, image)
                }
            }

            var results: [(CGDirectDisplayID, CGImage)] = []
            for try await item in group {
                results.append(item)
            }
            return results
        }

        return capturedPairs.compactMap { displayID, image in
            guard let screen = screensByID[displayID] else { return nil }
            return CapturedScreen(screen: screen, displayID: displayID, image: image)
        }
    }
}
