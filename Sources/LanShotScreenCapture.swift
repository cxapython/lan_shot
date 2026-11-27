import AppKit
import CoreGraphics
import ScreenCaptureKit

struct CaptureDisplay: Equatable {
    let id: CGDirectDisplayID
    let frame: CGRect  // AppKit global coordinates, bottom-left origin.

    static func target(at point: CGPoint, in displays: [Self], fallbackID: CGDirectDisplayID) -> Self? {
        displays.first { $0.frame.contains(point) } ?? displays.first { $0.id == fallbackID } ?? displays.first
    }
}

struct DisplayShot {
    let target: CaptureDisplay
    let shot: Shot
    let windows: [CGRect]  // Window Server rectangles relative to this display, top-left origin.
    var frame: CGRect { target.frame }
}

@MainActor
struct ScreenGrabber {
    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }
    static func requestPermission() -> Bool { CGRequestScreenCaptureAccess() }

    static func isPermissionFailure(_ error: Error) -> Bool {
        !hasPermission || (error as? SCStreamError)?.code == .userDeclined
    }

    static var displays: [CaptureDisplay] {
        NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return CaptureDisplay(id: number.uint32Value, frame: screen.frame)
        }
    }

    static func targetDisplay(at point: CGPoint) -> CaptureDisplay? {
        CaptureDisplay.target(at: point, in: displays, fallbackID: CGMainDisplayID())
    }

    static func grab(on target: CaptureDisplay) async throws -> DisplayShot {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == target.id }), displays.contains(target) else {
            throw unavailableDisplay()
        }
        let windows = windowFrames(on: target)
        // Exclude this app's pinned images without hiding other applications.
        let excluded = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.width = max(1, Int((target.frame.width * CGFloat(filter.pointPixelScale)).rounded()))
        config.height = max(1, Int((target.frame.height * CGFloat(filter.pointPixelScale)).rounded()))
        config.showsCursor = false
        config.captureResolution = .best
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard displays.contains(target) else { throw unavailableDisplay() }
        return DisplayShot(target: target, shot: Shot(image: image, size: target.frame.size), windows: windows)
    }

    private static func unavailableDisplay() -> NSError {
        NSError(domain: "LanShot", code: 1, userInfo: [NSLocalizedDescriptionKey: "截图所在的屏幕已变更，请重新按快捷键。"])
    }

    static func rollingCapture(displayID: CGDirectDisplayID, rectangle: CGRect, pixels: CGRect) async throws -> RollingScreenCapture {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw NSError(domain: "LanShot", code: 2, userInfo: [NSLocalizedDescriptionKey: "找不到选区所在的屏幕。"])
        }
        let excluded = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter: SCContentFilter
        if excluded.isEmpty {
            // Own panels may be the only visible windows for this app in an accessory session.
            let own = content.windows.filter { $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier }
            filter = SCContentFilter(display: display, excludingWindows: own)
        } else {
            filter = SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: [])
        }
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = rectangle
        configuration.width = Int(pixels.width)
        configuration.height = Int(pixels.height)
        configuration.captureResolution = .best
        configuration.showsCursor = false
        return RollingScreenCapture(filter: filter, configuration: configuration)
    }

    private static func windowFrames(on target: CaptureDisplay) -> [CGRect] {
        let origin = CGDisplayBounds(target.id).origin
        let bounds = CGRect(origin: .zero, size: target.frame.size)
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return windows.compactMap { entry in
            guard (entry[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 0 > 0.05,
                  (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value != ProcessInfo.processInfo.processIdentifier,
                  let values = entry[kCGWindowBounds as String] as? NSDictionary,
                  let rectangle = CGRect(dictionaryRepresentation: values as CFDictionary),
                  rectangle.width > 30, rectangle.height > 25 else { return nil }
            let local = rectangle.offsetBy(dx: -origin.x, dy: -origin.y).intersection(bounds)
            return local.width >= 16 && local.height >= 16 ? local : nil
        }
    }
}

@MainActor
struct RollingScreenCapture {
    let filter: SCContentFilter
    let configuration: SCStreamConfiguration

    func frame() async throws -> CGImage {
        try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }
}
