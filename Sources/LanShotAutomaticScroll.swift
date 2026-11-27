import AppKit

/// Schedules small scroll steps and only calls a position the end after several settled probes.
struct ScrollProgress {
    enum Decision: Equatable { case wait, scroll, finish, manual }

    private var nextProbe: TimeInterval
    private var sentStep = false
    private var moved = false
    private var stationarySteps = 0
    private var firstMismatch: TimeInterval?

    init(now: TimeInterval) { nextProbe = now + 0.15 }

    mutating func observe(_ update: ScrollStitcher.Update, now: TimeInterval) -> Decision {
        switch update {
        case .limit: return .finish
        case .appended:
            moved = true
            stationarySteps = 0
            firstMismatch = nil
        case .unchanged, .started:
            firstMismatch = nil
        case .backward, .noOverlap:
            guard now >= nextProbe else { return .wait }
            if let firstMismatch { return now - firstMismatch >= 0.26 ? .manual : .wait }
            firstMismatch = now
            return .wait
        }
        guard now >= nextProbe else { return .wait }
        if sentStep && !moved {
            stationarySteps += 1
            if stationarySteps >= 3 { return .finish }
        }
        sentStep = true
        moved = false
        // Wait for animated browser scrolls to settle before sending another event.
        nextProbe = now + 0.38
        return .scroll
    }
}

@MainActor
struct AutomaticScrollTarget {
    static var hasPermission: Bool { CGPreflightPostEventAccess() }
    static func requestPermission() -> Bool { CGRequestPostEventAccess() }

    private let point: CGPoint
    private let appKitPoint: CGPoint
    private let windowID: CGWindowID
    private let step: Int32

    init?(displayID: CGDirectDisplayID, selection: CGRect, appKitSelection: CGRect, avoiding controls: CGRect) {
        let origin = CGDisplayBounds(displayID).origin
        let positions: [(CGFloat, CGFloat)] = [(0.5, 0.5), (0.33, 0.55), (0.62, 0.65), (0.23, 0.75), (0.74, 0.34)]
        for (x, y) in positions {
            let location = CGPoint(x: origin.x + selection.minX + selection.width * x,
                                   y: origin.y + selection.minY + selection.height * y)
            let appKit = CGPoint(x: appKitSelection.minX + appKitSelection.width * x,
                                 y: appKitSelection.maxY - appKitSelection.height * y)
            guard !controls.contains(appKit), let id = Self.window(at: location) else { continue }
            point = location; appKitPoint = appKit; windowID = id
            step = Int32(min(232, max(26, (selection.height * 0.30).rounded())))
            return
        }
        return nil
    }

    func sendDown(avoiding controls: CGRect) -> Bool {
        guard !controls.contains(appKitPoint), Self.window(at: point) == windowID, Self.hasPermission,
              let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -step, wheel2: 0, wheel3: 0)
        else { return false }
        // WindowServer dispatches at the selection point; never move the user's pointer.
        event.location = point
        event.post(tap: .cghidEventTap)
        return true
    }

    private static func window(at point: CGPoint) -> CGWindowID? {
        let entries = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let ownPID = ProcessInfo.processInfo.processIdentifier
        for entry in entries {
            guard let alpha = entry[kCGWindowAlpha as String] as? NSNumber, alpha.doubleValue > 0.05,
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  CGRect(dictionaryRepresentation: bounds as CFDictionary)?.contains(point) == true,
                  let id = (entry[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let layer = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue
            else { continue }
            // Our transparent frame doesn't receive mouse input. Other apps' floating windows still can.
            if pid == ownPID && layer != 0 { continue }
            return pid == ownPID || layer < 0 ? nil : id
        }
        return nil
    }
}
