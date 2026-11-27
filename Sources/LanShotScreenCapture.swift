import AppKit
import CoreGraphics
import ScreenCaptureKit

struct DisplayShot {
    let frame: CGRect  // AppKit global coordinates, bottom-left origin.
    let shot: Shot
    let windows: [CGRect]  // Window Server rectangles relative to this display, top-left origin.
    let displayID: CGDirectDisplayID?

    init(frame: CGRect, shot: Shot, windows: [CGRect], displayID: CGDirectDisplayID? = nil) {
        self.frame = frame
        self.shot = shot
        self.windows = windows
        self.displayID = displayID
    }
}

@MainActor
struct ScreenGrabber {
    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }
    static func requestPermission() -> Bool { CGRequestScreenCaptureAccess() }

    static func isPermissionFailure(_ error: Error) -> Bool {
        !hasPermission || (error as? SCStreamError)?.code == .userDeclined
    }

    static func grab() async throws -> [DisplayShot] {
        let screens: [(CGDirectDisplayID, CGRect)] = NSScreen.screens.compactMap { screen in
            guard let n = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return (n.uint32Value, screen.frame)
        }
        let windows = windowFrames()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        var result = [DisplayShot]()
        var lastError: Error?
        for (id, frame) in screens {
            guard let display = content.displays.first(where: { $0.displayID == id }) else { continue }
            // Exclude this app's pinned images, without hiding or changing other applications.
            let excluded = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            let filter = SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: [])
            let config = SCStreamConfiguration()
            config.width = max(1, Int((frame.width * CGFloat(filter.pointPixelScale)).rounded()))
            config.height = max(1, Int((frame.height * CGFloat(filter.pointPixelScale)).rounded()))
            config.showsCursor = false
            config.captureResolution = .best
            do {
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                let origin = CGDisplayBounds(id).origin
                let localBounds = CGRect(origin: .zero, size: frame.size)
                let localWindows = windows.compactMap { rect -> CGRect? in
                    let r = rect.offsetBy(dx: -origin.x, dy: -origin.y).intersection(localBounds)
                    return r.isNull || r.width < 16 || r.height < 16 ? nil : r
                }
                result.append(DisplayShot(frame: frame, shot: Shot(image: image, size: frame.size), windows: localWindows, displayID: id))
            } catch { lastError = error }
        }
        if result.isEmpty {
            throw lastError ?? NSError(domain: "LanShot", code: 1, userInfo: [NSLocalizedDescriptionKey: "没有可截图的显示器。"])
        }
        return result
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

    private static func windowFrames() -> [CGRect] {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return windows.compactMap { entry in
            guard (entry[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 0 > 0.05,
                  (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value != ProcessInfo.processInfo.processIdentifier,
                  let values = entry[kCGWindowBounds as String] as? NSDictionary,
                  let rectangle = CGRect(dictionaryRepresentation: values as CFDictionary),
                  rectangle.width > 30, rectangle.height > 25 else { return nil }
            return rectangle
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
