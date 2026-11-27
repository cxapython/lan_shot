import AppKit
import ImageIO

@MainActor
func runSelfTest() -> Int32 {
    struct Failure: Error { let message: String }
    func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(message: message) }
    }
    func pixel(_ image: CGImage, x: Int, y: Int) -> [UInt8] {
        let cropped = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1))!
        let ctx = bitmap(1, 1)!
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: 4))
    }
    func test() throws {
        let ctx = bitmap(320, 240)!
        let red = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        let blue = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
        let green = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
        ctx.setFillColor(red.cgColor); ctx.fill(CGRect(x: 0, y: 120, width: 320, height: 120))
        ctx.setFillColor(blue.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: 320, height: 120))
        ctx.setFillColor(green.cgColor); ctx.fill(CGRect(x: 49, y: 126, width: 2, height: 32))
        let shot = Shot(image: ctx.makeImage()!, size: CGSize(width: 160, height: 120))
        let crop = CGRect(x: 10, y: 10, width: 80, height: 90)
        try check(shot.pixels(CGRect(x: -1, y: 1.25, width: 21.3, height: 50.1)) == CGRect(x: 0, y: 2, width: 41, height: 101), "Retina crop rounding and clipping")
        let original = shot.rendered(crop, marks: [], mosaic: nil)!
        try check(original.width == 160 && original.height == 180, "Retina dimensions")
        try check(pixel(original, x: 5, y: 10) == [255, 0, 0, 255], "top-left crop orientation")
        try check(pixel(original, x: 5, y: 175) == [0, 0, 255, 255], "bottom crop orientation")
        let box = Mark(tool: .rectangle, start: .init(x: 20, y: 20), end: .init(x: 65, y: 75), color: green, width: 3)
        let text = Mark(tool: .text, start: .init(x: 24, y: 24), end: .init(x: 24, y: 24), color: green, width: 3, text: "文字 ABC")
        let painted = shot.rendered(crop, marks: [box, text], mosaic: nil)!
        try check(pixel(painted, x: 40, y: 20) == [0, 255, 0, 255], "annotation orientation and offset")
        try check(pixel(painted, x: 5, y: 10) == [255, 0, 0, 255], "painted background orientation")
        let boxed = shot.rendered(crop, marks: [box], mosaic: nil)!
        try check(png(boxed) != png(painted), "CoreText draws glyphs")
        let moz = Mark(tool: .mosaic, start: .init(x: 15, y: 35), end: .init(x: 60, y: 80), color: green, width: 3)
        let obscured = shot.rendered(crop, marks: [moz], mosaic: shot.mosaicImage())!
        try check(pixel(obscured, x: 6, y: 100) == pixel(original, x: 6, y: 100), "mosaic does not affect outside selection")
        try check(pixel(obscured, x: 30, y: 78) != pixel(original, x: 30, y: 78), "mosaic smooths and then pixelates")
        let encoded = png(painted)!
        let source = CGImageSourceCreateWithData(encoded as CFData, nil)!
        let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil)!
        try check(decoded.width == painted.width && decoded.height == painted.height, "PNG round trip")
        let resize = ResizeEdges.hit(at: .init(x: 10, y: 10), in: crop)
        try check(resize == [.left, .top], "resize top-left corner")
        try check(resize.resized(crop, by: .init(x: -100, y: 200), within: shot.canvas) == CGRect(x: 0, y: 92, width: 90, height: 8), "resize minimum size/bounds")

        let full = CGRect(x: 0, y: 0, width: 900, height: 650)
        let win = CGRect(x: 90, y: 80, width: 500, height: 300)
        let display = DisplayShot(frame: full, shot: Shot(image: shot.image, size: full.size), windows: [win])
        let session = CaptureSession(displays: [display])
        let view = session.canvases[0]
        let window = session.windows[0]
        func mouse(_ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: .init(x: p.x, y: full.height - p.y), modifierFlags: [], timestamp: 0,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        func key(_ character: String, _ code: UInt16, flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                             context: nil, characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code)!
        }
        let start = CGPoint(x: 100, y: 100)
        view.mouseDown(with: mouse(.leftMouseDown, start)); view.mouseUp(with: mouse(.leftMouseUp, start))
        try check(view.selection == win, "click selects window bounds")
        let border = view.subviews.first!
        try check(!border.isHidden && border.frame.width > 400 && border.frame.width < full.width, "toolbar measured and visible")
        let center = CGPoint(x: win.midX, y: win.midY)
        let resizeCorner = CGPoint(x: win.minX, y: win.minY)
        try check(view.selectionCursor(at: center) === NSCursor.openHand, "move tool cursor")
        try check(view.selectionCursor(at: resizeCorner) === LanShotToolCursors.diagonalNWSE, "diagonal resize cursor")
        let tools = (border.subviews.first as? NSStackView)?.arrangedSubviews.compactMap { $0 as? NSButton } ?? []
        try check(tools.count >= 7, "annotation toolbar buttons available")
        tools[2].performClick(nil)
        let ellipseCursor = view.selectionCursor(at: center)
        view.keyDown(with: key("4", 21))
        let arrowCursor = view.selectionCursor(at: center)
        try check(ellipseCursor === LanShotToolCursors.annotation(.ellipse) && arrowCursor === LanShotToolCursors.annotation(.arrow)
                  && ellipseCursor !== arrowCursor && arrowCursor !== NSCursor.crosshair, "toolbar and shortcut switch annotation cursors")
        tools[6].performClick(nil)
        try check(view.selectionCursor(at: center) === NSCursor.iBeam, "text tool cursor")
        try check(view.selectionCursor(at: CGPoint(x: border.frame.midX, y: border.frame.midY)) === NSCursor.arrow, "toolbar retains arrow cursor")
        tools[3].performClick(nil)
        let end = CGPoint(x: 250, y: 190)
        view.mouseDown(with: mouse(.leftMouseDown, start)); view.mouseDragged(with: mouse(.leftMouseDragged, end)); view.mouseUp(with: mouse(.leftMouseUp, end))
        try check(view.marks.count == 1 && view.marks[0].tool == .arrow, "key selects annotation tool and drag draws arrow")
        try check(view.performKeyEquivalent(with: key("z", 6, flags: .command)) && view.marks.isEmpty, "undo shortcut")
        try check(view.performKeyEquivalent(with: key("z", 6, flags: [.command, .shift])) && view.marks.count == 1, "redo shortcut")
        var copied = false
        session.onFinish = { _, action in copied = action == .copy }
        view.keyDown(with: key("\r", 36))
        try check(copied && view.export() != nil, "Enter triggers export")
        view.rightMouseDown(with: mouse(.rightMouseDown, start))
        try check(view.selection == nil && view.marks.isEmpty, "right-click clears select and marks")
        view.mouseDown(with: mouse(.leftMouseDown, start)); view.mouseDragged(with: mouse(.leftMouseDragged, end)); view.mouseUp(with: mouse(.leftMouseUp, end))
        try check(view.selection == CGRect(corner: start, to: end), "drag overrides window snapping")
        view.keyDown(with: key("f", 3))
        try check(view.selection == full, "F selects whole display")
        if let url = ProcessInfo.processInfo.environment["LANSHOT_TEST_PREVIEW"] {
            view.select(CGRect(x: 196, y: 122, width: 572, height: 330))
            view.keyDown(with: key("4", 21))
            view.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: 240, y: 190)))
            view.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: 490, y: 268)))
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: url))
            }
        }
    }
    do { try test(); print("PASS: Retina crop, bitmap orientation, annotation, text, mosaic, PNG, selection, toolbar, tool cursors, undo/redo and export dispatch"); return 0 }
    catch let failure as Failure { print("FAIL: \(failure.message)"); return 1 }
    catch { print("FAIL: \(error)"); return 1 }
}
