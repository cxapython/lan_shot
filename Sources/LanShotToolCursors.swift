import AppKit

@MainActor
enum LanShotToolCursors {
    private static let annotations = Dictionary(uniqueKeysWithValues: Tool.allCases
        .filter { $0 != .select && $0 != .text }
        .map { ($0, makeCursor(for: $0)) })
    static let diagonalNWSE = diagonalCursor(from: .init(x: 5, y: 5), to: .init(x: 19, y: 19))
    static let diagonalNESW = diagonalCursor(from: .init(x: 19, y: 5), to: .init(x: 5, y: 19))

    static func annotation(_ tool: Tool) -> NSCursor {
        if tool == .text { return .iBeam }
        return annotations[tool] ?? .crosshair
    }

    private static func makeCursor(for tool: Tool) -> NSCursor {
        let image = NSImage(size: .init(width: 31, height: 31), flipped: true) { _ in
            let cross = NSBezierPath()
            cross.lineCapStyle = .round
            cross.move(to: .init(x: 2, y: 8)); cross.line(to: .init(x: 14, y: 8))
            cross.move(to: .init(x: 8, y: 2)); cross.line(to: .init(x: 8, y: 14))
            stroke(cross)
            let badge = NSBezierPath(roundedRect: .init(x: 13, y: 13, width: 17, height: 17), xRadius: 4, yRadius: 4)
            NSColor(srgbRed: 0.07, green: 0.11, blue: 0.13, alpha: 1).setFill()
            badge.fill()
            NSColor.white.withAlphaComponent(0.95).setStroke(); badge.lineWidth = 1; badge.stroke()
            if let glyph = NSImage(systemSymbolName: tool.icon, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold)
                    .applying(.init(paletteColors: [.white]))) {
                let rect = CGRect(x: 21.5 - glyph.size.width / 2, y: 21.5 - glyph.size.height / 2,
                                  width: glyph.size.width, height: glyph.size.height)
                glyph.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            return true
        }
        return NSCursor(image: image, hotSpot: .init(x: 8, y: 8))
    }

    private static func diagonalCursor(from a: CGPoint, to b: CGPoint) -> NSCursor {
        let image = NSImage(size: .init(width: 24, height: 24), flipped: true) { _ in
            let path = NSBezierPath()
            path.lineCapStyle = .round; path.lineJoinStyle = .round
            path.move(to: a); path.line(to: b)
            let dx: CGFloat = b.x > a.x ? 6 : -6, dy: CGFloat = b.y > a.y ? 6 : -6
            path.move(to: .init(x: a.x, y: a.y + dy)); path.line(to: a); path.line(to: .init(x: a.x + dx, y: a.y))
            path.move(to: .init(x: b.x, y: b.y - dy)); path.line(to: b); path.line(to: .init(x: b.x - dx, y: b.y))
            stroke(path)
            return true
        }
        return NSCursor(image: image, hotSpot: .init(x: 12, y: 12))
    }

    private static func stroke(_ path: NSBezierPath) {
        path.lineWidth = 3.5; NSColor.black.setStroke(); path.stroke()
        path.lineWidth = 1.5; NSColor.white.setStroke(); path.stroke()
    }
}
