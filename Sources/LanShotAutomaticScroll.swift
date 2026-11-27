import AppKit

/// Schedules small scroll steps and only calls a position the end after several settled probes.
struct ScrollProgress {
    enum End: Equatable { case interrupted, bottom, limit, mismatch }
    enum Decision: Equatable { case wait, scroll, rewind, finish(End) }

    private(set) var end: End?

    mutating func stop() { end = end ?? .interrupted }

    private mutating func finish(_ reason: End) -> Decision {
        end = reason
        return .finish(reason)
    }

    private var nextProbe: TimeInterval
    private var sentStep = false
    private var moved = false
    private var stationarySteps = 0
    private var firstMismatch: TimeInterval?
    private var recoveryDeadline: TimeInterval?
    private var retried = false

    init(now: TimeInterval) { nextProbe = now + 0.15 }

    mutating func observe(_ update: ScrollStitcher.Update, now: TimeInterval) -> Decision {
        if let end { return .finish(end) }
        if let deadline = recoveryDeadline {
            switch update {
            case .limit: return finish(.limit)
            case .unchanged, .appended:
                guard now >= nextProbe else { return .wait }
                recoveryDeadline = nil
                stationarySteps = 0
                sentStep = false
            default:
                return now >= deadline ? finish(.mismatch) : .wait
            }
        }
        switch update {
        case .limit: return finish(.limit)
        case .started:
            nextProbe = now + 0.15
            return .wait
        case .appended:
            moved = true
            stationarySteps = 0
            firstMismatch = nil
            retried = false
        case .unchanged:
            firstMismatch = nil
        case .backward, .noOverlap:
            guard now >= nextProbe else { return .wait }
            guard let firstMismatch else { self.firstMismatch = now; return .wait }
            guard now - firstMismatch >= 0.75 else { return .wait }
            // Undo only the last step, and only if nothing from it was stitched.
            guard sentStep, !moved, !retried else { return finish(.mismatch) }
            retried = true
            self.firstMismatch = nil
            nextProbe = now + 0.38
            recoveryDeadline = now + 1.25
            return .rewind
        }
        guard now >= nextProbe else { return .wait }
        if sentStep && !moved {
            stationarySteps += 1
            if stationarySteps >= 3 { return finish(.bottom) }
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
    enum SendResult { case sent, notAuthorized, targetChanged, eventUnavailable }

    static var hasPermission: Bool { CGPreflightPostEventAccess() }

    private let point: CGPoint
    private let windowID: CGWindowID
    private var step: Int32

    init?(displayID: CGDirectDisplayID, selection: CGRect) {
        let origin = CGDisplayBounds(displayID).origin
        let positions: [(CGFloat, CGFloat)] = [(0.5, 0.5), (0.33, 0.55), (0.62, 0.65), (0.23, 0.75), (0.74, 0.34)]
        for (x, y) in positions {
            let location = CGPoint(x: origin.x + selection.minX + selection.width * x,
                                   y: origin.y + selection.minY + selection.height * y)
            guard let id = Self.window(at: location) else { continue }
            point = location; windowID = id
            step = Int32(min(232, max(26, (selection.height * 0.30).rounded())))
            return
        }
        return nil
    }

    mutating func sendStep(rewind: Bool) -> SendResult {
        guard Self.hasPermission else { return .notAuthorized }
        guard Self.window(at: point) == windowID else { return .targetChanged }
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                  wheel1: rewind ? step : -step, wheel2: 0, wheel3: 0)
        else { return .eventUnavailable }
        // WindowServer dispatches at the selection point; never move the user's pointer.
        event.location = point
        event.post(tap: .cghidEventTap)
        if rewind { step = max(8, step / 2) }
        return .sent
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
