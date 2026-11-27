import AppKit
import Carbon.HIToolbox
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
    func testCaptureDisplayTarget() throws {
        let primary = CaptureDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        let left = CaptureDisplay(id: 2, frame: CGRect(x: -1920, y: -120, width: 1920, height: 1080))
        let above = CaptureDisplay(id: 3, frame: CGRect(x: 0, y: 900, width: 1024, height: 768))
        let displays = [left, primary, above]
        func target(_ x: CGFloat, _ y: CGFloat) -> CaptureDisplay? {
            CaptureDisplay.target(at: CGPoint(x: x, y: y), in: displays, fallbackID: primary.id)
        }
        try check(target(-10, 50) == left && target(20, 901) == above && target(800, 600) == primary,
                  "capture targets only the display under the pointer, including negative and stacked coordinates")
        try check(target(2000, 1300) == primary &&
                  CaptureDisplay.target(at: .zero, in: [], fallbackID: primary.id) == nil,
                  "unmapped pointer positions use the primary display and an empty desktop has no target")
    }
    func testCaptureShortcuts() throws {
        func key(_ code: Int, _ characters: String, flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                             context: nil, characters: characters, charactersIgnoringModifiers: characters,
                             isARepeat: false, keyCode: UInt16(code))!
        }
        try check(CaptureShortcut.record(key(kVK_ANSI_A, "a")) == nil &&
                  CaptureShortcut.record(key(kVK_ANSI_A, "A", flags: .shift)) == nil,
                  "recording does not accept unmodified typing or Shift alone")
        let letter = CaptureShortcut.record(key(kVK_ANSI_A, "A", flags: [.control, .shift]))
        try check(CaptureShortcut.standard.matches(letter) && letter?.keyName.isEmpty == false,
                  "recording maps a regular key to its physical code and display name")
        let f6 = String(UnicodeScalar(NSF6FunctionKey)!)
        guard let custom = CaptureShortcut.record(key(kVK_F6, f6, flags: [.command, .shift, .option, .function, .capsLock])) else {
            throw Failure(message: "recording supports modified function keys")
        }
        try check(custom.displayName == "⌥⇧⌘F6" && custom.code == UInt32(kVK_F6) &&
                  custom.modifiers == UInt32(optionKey | shiftKey | cmdKey),
                  "recording ignores incidental modifier flags and labels the key")

        let suite = "LanShot.ShortcutTest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let presets = CaptureShortcut.presets
        var attempts: [CaptureShortcut] = []
        var blocked: CaptureShortcut?
        func makeSettings() -> CaptureShortcutSettings {
            CaptureShortcutSettings(defaults: defaults) { item in
                attempts.append(item)
                return !item.matches(blocked)
            }
        }

        defaults.set(2, forKey: "captureHotKey")
        let settings = makeSettings()
        settings.activate()
        try check(settings.active == presets[2], "existing preset preferences still work")
        try check(settings.select(custom) && settings.active == custom, "a custom shortcut takes effect immediately")
        let relaunched = makeSettings()
        relaunched.activate()
        try check(relaunched.active == custom, "the custom shortcut survives relaunch")
        blocked = .standard
        try check(!relaunched.select(.standard) && !relaunched.restoreDefault() && relaunched.active == custom &&
                  makeSettings().preferred == custom, "an occupied combination cannot replace the live or saved shortcut")

        blocked = custom
        attempts.removeAll()
        let fallback = makeSettings()
        fallback.activate()
        try check(attempts == [custom, .standard] && fallback.active == .standard && fallback.preferred == custom &&
                  makeSettings().preferred == custom, "a startup fallback does not overwrite the saved custom shortcut")
        attempts.removeAll()
        try check(fallback.restoreDefault() && makeSettings().preferred == .standard && attempts.isEmpty,
                  "reset clears the stored choice without re-registering an already active default")
    }
    func testPermissionPrompts() throws {
        let rolling = CapturePermission.accessibility.makeAlert(retainedImage: true)
        try check(rolling.messageText == "需要辅助功能权限", "the rolling prompt identifies the missing permission")
        try check(rolling.informativeText.contains("已截取的内容仍可复制或保存"), "the prompt preserves the long capture")
        try check(rolling.buttons.map(\.title) == ["打开系统设置", "稍后"], "the prompt can open settings or be deferred")
        let capture = CapturePermission.screenRecording.makeAlert(retainedImage: false)
        try check(capture.messageText == "需要屏幕录制权限" && !capture.informativeText.contains("仍可复制"),
                  "a failed initial screenshot prompts for screen recording without claiming to have an image")

        let window = LanShotControlWindow()
        defer { window.close() }
        guard let content = window.contentView else { throw Failure(message: "startup permissions window has content") }
        let buttons = content.subviews.compactMap { $0 as? NSButton }
        guard let screenSettings = buttons.first(where: { $0.title == "打开屏幕录制设置" }),
              let scrollSettings = buttons.first(where: { $0.title == "打开辅助功能设置" }) else {
            throw Failure(message: "startup permissions window provides separate permission actions")
        }
        var actions: [String] = []
        window.onPermissionSettings = { actions.append("screen") }
        window.onScrollPermissionSettings = { actions.append("scroll") }
        window.onCapture = { actions.append("capture") }
        content.layoutSubtreeIfNeeded()
        try check(!screenSettings.frame.intersects(scrollSettings.frame), "permission actions fit side by side")
        screenSettings.performClick(nil)
        scrollSettings.performClick(nil)
        window.update(permissionGranted: true, scrollPermissionGranted: false, shortcut: "⌃⇧A")
        try check(screenSettings.title == "开始截图" && !scrollSettings.isHidden,
                  "missing accessibility permission does not block regular screenshots")
        screenSettings.performClick(nil)
        window.update(permissionGranted: true, scrollPermissionGranted: true, shortcut: "⌃⇧A")
        try check(scrollSettings.isHidden && actions == ["screen", "scroll", "capture"],
                  "the permission window updates independently and routes each action correctly")
    }
    func testScrollProgress() throws {
        var progress = ScrollProgress(now: 10)
        try check(progress.observe(.started(500), now: 10) == .wait, "automatic scrolling waits for the initial frame")
        try check(progress.observe(.unchanged, now: 10.2) == .scroll, "automatic scrolling sends the first step")
        try check(progress.observe(.appended(640), now: 10.4) == .wait, "a moving page is allowed to settle before the next step")
        try check(progress.observe(.unchanged, now: 10.6) == .scroll, "automatic scrolling continues after a successful stitch")
        try check(progress.observe(.unchanged, now: 11.0) == .scroll, "one stationary probe is not treated as the bottom")
        try check(progress.observe(.unchanged, now: 11.4) == .scroll, "two stationary probes are not treated as the bottom")
        try check(progress.observe(.unchanged, now: 11.8) == .finish(.bottom), "the bottom opens a preview after three stationary probes")
        try check(progress.observe(.appended(800), now: 12.5) == .finish(.bottom), "the bottom never sends another scroll")
        var lost = ScrollProgress(now: 0)
        try check(lost.observe(.noOverlap, now: 0.2) == .wait, "transient mismatches can settle without stopping")
        try check(lost.observe(.noOverlap, now: 0.5) == .wait, "a slow redraw does not end the capture")
        try check(lost.observe(.noOverlap, now: 1.0) == .finish(.mismatch), "without a previous step there is nothing to rewind")
        var retry = ScrollProgress(now: 0)
        try check(retry.observe(.unchanged, now: 0.2) == .scroll, "recovery starts from a known good position")
        try check(retry.observe(.noOverlap, now: 0.6) == .wait, "wait for the overlap to settle")
        try check(retry.observe(.noOverlap, now: 1.4) == .rewind, "rewind an unmatched step once")
        var stranded = retry
        try check(stranded.observe(.backward, now: 2.7) == .finish(.mismatch), "failed rewind preserves the last valid image")
        var stopped = retry
        stopped.stop()
        try check(stopped.observe(.unchanged, now: 1.9) == .finish(.interrupted), "Esc never sends a recovery scroll")
        try check(retry.observe(.unchanged, now: 1.5) == .wait, "do not retry while the rewind is settling")
        try check(retry.observe(.unchanged, now: 1.9) == .scroll, "a validated anchor resumes with a smaller step")
        try check(retry.observe(.noOverlap, now: 2.3) == .wait && retry.observe(.noOverlap, now: 3.1) == .finish(.mismatch),
                  "the same interruption never loops")
        var late = ScrollProgress(now: 0)
        try check(late.observe(.unchanged, now: 0.2) == .scroll && late.observe(.noOverlap, now: 0.6) == .wait &&
                  late.observe(.appended(620), now: 1.12) == .scroll, "a late matching frame avoids a rewind")
        var limited = ScrollProgress(now: 0)
        try check(limited.observe(.limit, now: 0.01) == .finish(.limit), "reaching the size cap immediately finalizes the long capture")
        try check(limited.observe(.unchanged, now: 1) == .finish(.limit), "the size cap never sends another scroll")
        var early = ScrollProgress(now: 0)
        early.stop()
        try check(early.observe(.started(500), now: 0.1) == .finish(.interrupted), "Esc before the first frame prevents any scroll")
        var interrupted = ScrollProgress(now: 0)
        try check(interrupted.observe(.unchanged, now: 0.2) == .scroll, "an in-progress capture can send scroll steps")
        interrupted.stop()
        try check(interrupted.observe(.appended(600), now: 0.7) == .finish(.interrupted), "Esc keeps a late stitched frame without sending another scroll")
        try check(interrupted.observe(.unchanged, now: 1.2) == .finish(.interrupted), "Esc finalization is sticky")
    }
    func testScrollStitching() throws {
        let width = 360, pageHeight = 1_500, viewport = 260
        let context = bitmap(width, pageHeight)!
        context.setFillColor(gray(0.97)); context.fill(CGRect(x: 0, y: 0, width: width, height: pageHeight))
        // Mimic a light page with irregular text-like lines, small gaps and full-width section breaks.
        var seed: UInt64 = 42
        func random(_ modulus: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int((seed >> 32) % UInt64(modulus))
        }
        func gray(_ white: CGFloat) -> CGColor { CGColor(red: white, green: white, blue: white, alpha: 1) }
        var y = 6
        while y < pageHeight - 10 {
            let x = 10 + random(46)
            context.setFillColor(gray(CGFloat(random(40)) / 100))
            context.fill(CGRect(x: x, y: pageHeight - y - 7, width: 55 + random(220), height: 3 + random(5)))
            y += 10 + random(16)
        }
        let page = context.makeImage()!
        func frame(_ offset: Int) -> CGImage {
            page.cropping(to: CGRect(x: 0, y: offset, width: width, height: viewport))!
        }
        func frameWithOverlay(_ offset: Int, alternate: Bool = false) -> CGImage {
            let canvas = bitmap(width, viewport)!
            canvas.draw(frame(offset), in: CGRect(x: 0, y: 0, width: width, height: viewport))
            // Fixed/animated column with much greater contrast than the page itself.
            canvas.setFillColor(gray(alternate ? 0.07 : 0.18))
            canvas.fill(CGRect(x: 241, y: 0, width: 119, height: viewport))
            canvas.setFillColor(gray(0.91))
            for row in stride(from: alternate ? 12 : 5, to: viewport, by: alternate ? 21 : 35) {
                canvas.fill(CGRect(x: 260, y: row, width: 80, height: 9))
            }
            return canvas.makeImage()!
        }
        var failure: Error?
        var completed = false
        Task { @MainActor in
            do {
                let overlay = ScrollStitcher()
                _ = await overlay.add(frameWithOverlay(0))
                let changedOverlay = await overlay.add(frameWithOverlay(0, alternate: true))
                try check(changedOverlay == .unchanged, "an animated sidebar does not count as page motion")
                let overlayScroll = await overlay.add(frameWithOverlay(113, alternate: true))
                try check(overlayScroll == .appended(viewport + 113), "independent patches find the exact seam under a changing sidebar")
                let distractor = await overlay.add(frameWithOverlay(1000))
                try check(distractor == .noOverlap, "a fixed region alone cannot produce a false seam")
                guard let composite = await overlay.image() else { throw Failure(message: "a clear body overlap produces a result") }
                let body = CGRect(x: 0, y: 0, width: 240, height: viewport + 113)
                try check(png(composite.cropping(to: body)!) == png(page.cropping(to: body)!), "page body agrees pixel for pixel across the recovered seam")
                @MainActor func frameWithHeader(_ offset: Int) -> CGImage {
                    let canvas = bitmap(width, viewport)!
                    canvas.draw(frame(offset), in: CGRect(x: 0, y: 0, width: width, height: viewport))
                    canvas.setFillColor(gray(0.12)); canvas.fill(CGRect(x: 0, y: viewport - 39, width: width, height: 39))
                    canvas.setFillColor(gray(0.95)); canvas.fill(CGRect(x: 12, y: viewport - 27, width: 290, height: 11))
                    return canvas.makeImage()!
                }
                let header = ScrollStitcher()
                _ = await header.add(frameWithHeader(0))
                let underHeader = await header.add(frameWithHeader(67))
                try check(underHeader == .appended(viewport + 67), "a fixed toolbar does not derail the scrolling body")
                let stitcher = ScrollStitcher()
                let start = await stitcher.add(frame(0))
                try check(start == .started(viewport), "first scroll frame starts a result")
                let repeated = await stitcher.add(frame(0))
                try check(repeated == .unchanged, "stationary scroll frame does not duplicate pixels")
                let step1 = await stitcher.add(frame(42))
                try check(step1 == .appended(viewport + 42), "scroll joins the first overlap at an exact pixel")
                let back = await stitcher.add(frame(19))
                try check(back == .backward, "scroll up does not append to the result")
                let lost = await stitcher.add(frame(1040))
                try check(lost == .noOverlap, "a jump with no matching overlap is rejected")
                let step2 = await stitcher.add(frame(166))
                try check(step2 == .appended(viewport + 166), "capture resumes from the last successful frame after a gap")
                let step3 = await stitcher.add(frame(181))
                try check(step3 == .appended(viewport + 181), "a smaller subsequent movement is appended correctly")
                let wrongSize = await stitcher.add(page.cropping(to: CGRect(x: 0, y: 0, width: width - 10, height: viewport))!)
                try check(wrongSize == .noOverlap, "unexpected frame dimensions do not corrupt the result")
                guard let image = await stitcher.image() else { throw Failure(message: "scroll capture renders stitched strips") }
                let expected = page.cropping(to: CGRect(x: 0, y: 0, width: width, height: viewport + 181))!
                try check(image.width == expected.width && image.height == expected.height && png(image) == png(expected),
                          "stitched result matches original page exactly, with no missing or duplicate rows")
                for limited in [ScrollStitcher(pixelBudget: width * (viewport + 30)), ScrollStitcher(rowLimit: viewport + 30)] {
                    _ = await limited.add(frame(0))
                    let limit = await limited.add(frame(42))
                    guard let partial = await limited.image() else { throw Failure(message: "length limit preserves the result") }
                    let cropped = page.cropping(to: CGRect(x: 0, y: 0, width: width, height: viewport + 30))!
                    try check(limit == .limit && partial.height == cropped.height && png(partial) == png(cropped),
                              "each size limit clips the final strip at the exact row")
                }
                let fullAtStart = ScrollStitcher(rowLimit: viewport)
                let firstAtLimit = await fullAtStart.add(frame(0))
                let accepted = await fullAtStart.image()
                try check(firstAtLimit == .limit && accepted?.height == viewport, "a full first frame is saved without scrolling")
            } catch { failure = error }
            completed = true
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 12
        while !completed && ProcessInfo.processInfo.systemUptime < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        try check(completed, "scroll stitching does not stall the main actor")
        if let failure { throw failure }
    }

    func testRecognition() throws {
        let canvas = CGRect(x: 0, y: 0, width: 810, height: 180)
        let bg = bitmap(Int(canvas.width), Int(canvas.height))!
        bg.setFillColor(NSColor.white.cgColor); bg.fill(canvas)
        let fixture = Shot(image: bg.makeImage()!, size: canvas.size)
        let origin = CGPoint(x: 35, y: 38)
        let fixtureText = Mark(tool: .text, start: origin, end: origin, color: .black, width: 13, text: "APPLE VISION 4729")
        let image = fixture.rendered(canvas, marks: [fixtureText])!
        var recognition: Result<String, Error>?
        LanShotTextRecognition.recognizeInBackground(image) { recognition = $0 }
        let deadline = ProcessInfo.processInfo.systemUptime + 15
        while recognition == nil && ProcessInfo.processInfo.systemUptime < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        guard let recognition else { throw Failure(message: "background OCR returns to the main actor") }
        let recognized = try recognition.get()
        try check(recognized.contains("APPLE") && recognized.contains("4729"), "Apple Vision recognizes local fixture text")

        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        _ = clipboard.setString("保留原剪贴板", forType: .string)
        try check(LanShotTextRecognition.copyResult(.success(""), to: clipboard) == "没有识别到文字"
                  && clipboard.string(forType: .string) == "保留原剪贴板", "one-click OCR leaves clipboard untouched on empty result")
        try check(LanShotTextRecognition.copyResult(.failure(Failure(message: "test error")), to: clipboard) == "文字识别失败"
                  && clipboard.string(forType: .string) == "保留原剪贴板", "one-click OCR leaves clipboard untouched on failure")
        try check(LanShotTextRecognition.copyResult(recognition, to: clipboard) == "识别的文字已复制"
                  && clipboard.string(forType: .string) == recognized, "one-click OCR copies the full Vision result without a window")
        clipboard.clearContents()
        _ = clipboard.setString("保留原剪贴板", forType: .string)
        let window = LanShotRecognitionPanel(visibleFrame: CGRect(x: 0, y: 0, width: 900, height: 650), pasteboard: clipboard)
        defer { window.close() }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let views = descendants(window.contentView!)
        guard let textView = views.compactMap({ $0 as? NSTextView }).first else { throw Failure(message: "OCR panel has selectable text view") }
        let buttons = views.compactMap { $0 as? NSButton }
        guard let selectAll = buttons.first(where: { $0.title == "全选" }),
              let copySelected = buttons.first(where: { $0.title == "复制选中" }),
              let copyAll = buttons.first(where: { $0.title == "复制全部" }) else { throw Failure(message: "OCR panel actions") }
        try check(!copySelected.isEnabled && !copyAll.isEnabled, "OCR actions are disabled while reading")
        let translationButton = buttons.first(where: { $0.title == "翻译…" })
        var translationInput: String?
        window.onTranslate = { translationInput = $0 }
        if #available(macOS 15.0, *) {
            try check(translationButton?.isEnabled == false, "OCR translation waits for recognized text")
            try check(TranslationTarget.suggested(for: "请把这个页面的内容翻译成英文。") == .english,
                      "Chinese OCR defaults to English translation")
            try check(TranslationTarget.suggested(for: "This paragraph is written in English.") == .chinese,
                      "foreign OCR defaults to simplified Chinese translation")
            let autoRecognized = try LanShotTextRecognition.recognize(image, autoDetectLanguage: true)
            try check(autoRecognized.contains("APPLE") && autoRecognized.contains("4729"), "translation OCR reads text with automatic language detection")
        }
        let result = "识别结果 Apple Vision\n第二行"
        window.display(.success(result))
        window.contentView!.layoutSubtreeIfNeeded()
        try check(!textView.isEditable && textView.isSelectable && textView.string == result, "OCR result is read-only selectable text")
        try check(clipboard.string(forType: .string) == "保留原剪贴板" && !copySelected.isEnabled && copyAll.isEnabled, "recognition does not overwrite clipboard or preselect text")
        let offset = (result as NSString).range(of: "Apple").location + 1
        let word = textView.selectionRange(forProposedRange: NSRange(location: offset, length: 0), granularity: .selectByWord)
        try check((result as NSString).substring(with: word) == "Apple", "native word selection expands to word boundaries")
        textView.setSelectedRange(word)
        if #available(macOS 15.0, *) {
            try check(translationButton?.isEnabled == true, "recognized text enables translation")
            translationButton?.performClick(nil)
            try check(translationInput == "Apple", "OCR translation uses only the selected word")
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            translationButton?.performClick(nil)
            try check(translationInput == result, "OCR translation uses the full result if nothing is selected")
            textView.setSelectedRange(word)
        }
        try check(copySelected.isEnabled, "selecting a word enables partial copy")
        copySelected.performClick(nil)
        try check(clipboard.string(forType: .string) == "Apple", "copies only the selected word")
        let phrase = (result as NSString).range(of: "结果 Apple Vision")
        textView.setSelectedRange(phrase)
        textView.copy(nil)
        try check(clipboard.string(forType: .string) == "结果 Apple Vision", "native Copy handles mixed-language selections")
        selectAll.performClick(nil)
        try check(textView.selectedRange().length == (result as NSString).length, "select all chooses the entire result")
        textView.setSelectedRange(.init(location: 0, length: 0))
        copyAll.performClick(nil)
        try check(clipboard.string(forType: .string) == result, "copy all works with nothing selected")
        if let preview = ProcessInfo.processInfo.environment["LANSHOT_TEST_OCR_PREVIEW"], let content = window.contentView,
           let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
            textView.setSelectedRange(word)
            content.cacheDisplay(in: content.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: preview))
        }
        window.display(.success(""))
        try check(!copySelected.isEnabled && !copyAll.isEnabled && clipboard.string(forType: .string) == result, "empty recognition leaves clipboard untouched")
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
        let original = shot.rendered(crop, marks: [])!
        try check(original.width == 160 && original.height == 180, "Retina dimensions")
        try check(pixel(original, x: 5, y: 10) == [255, 0, 0, 255], "top-left crop orientation")
        try check(pixel(original, x: 5, y: 175) == [0, 0, 255, 255], "bottom crop orientation")
        let box = Mark(tool: .rectangle, start: .init(x: 20, y: 20), end: .init(x: 65, y: 75), color: green, width: 3)
        let text = Mark(tool: .text, start: .init(x: 24, y: 24), end: .init(x: 24, y: 24), color: green, width: 3, text: "文字 ABC")
        let painted = shot.rendered(crop, marks: [box, text])!
        try check(pixel(painted, x: 40, y: 20) == [0, 255, 0, 255], "annotation orientation and offset")
        try check(pixel(painted, x: 5, y: 10) == [255, 0, 0, 255], "painted background orientation")
        let boxed = shot.rendered(crop, marks: [box])!
        try check(png(boxed) != png(painted), "CoreText draws glyphs")
        let moz = Mark(tool: .mosaic, start: .init(x: 15, y: 35), end: .init(x: 60, y: 80), color: green, width: 3)
        let obscured = shot.rendered(crop, marks: [moz])!
        try check(pixel(obscured, x: 6, y: 100) == pixel(original, x: 6, y: 100), "mosaic does not affect outside selection")
        try check(pixel(obscured, x: 30, y: 78) != pixel(original, x: 30, y: 78), "mosaic smooths and then pixelates")
        let textures = MosaicTextures(shot: shot)
        let fine = textures.texture(.init(style: .pixelate, strength: .fine))!
        let coarse = textures.texture(.init(style: .pixelate, strength: .coarse))!
        try check(fine.width > coarse.width, "pixelate strength changes block size")
        let startBrush = CGPoint(x: 20, y: 47), endBrush = CGPoint(x: 75, y: 47)
        var blurBrush = Mark(tool: .mosaic, start: startBrush, end: endBrush, color: green, width: 3,
                             points: [startBrush, endBrush],
                             mosaicOptions: MosaicOptions(pattern: .init(style: .blur, strength: .coarse), area: .brush, brush: .small))
        let narrowBlur = shot.rendered(crop, marks: [blurBrush], textures: textures)!
        blurBrush.mosaicOptions.brush = .large
        let wideBlur = shot.rendered(crop, marks: [blurBrush], textures: textures)!
        try check(pixel(narrowBlur, x: 80, y: 98) == pixel(original, x: 80, y: 98), "small brush leaves nearby pixels intact")
        try check(pixel(wideBlur, x: 80, y: 98) != pixel(original, x: 80, y: 98), "large brush blurs a wider band along the path")
        try check(pixel(wideBlur, x: 140, y: 150) == pixel(original, x: 140, y: 150), "blur remains inside brush mask")
        blurBrush.start = CGPoint(x: 50, y: 60); blurBrush.end = blurBrush.start
        blurBrush.points = [blurBrush.start]
        let dot = shot.rendered(crop, marks: [blurBrush], textures: textures)!
        try check(pixel(dot, x: 80, y: 98) != pixel(original, x: 80, y: 98), "single click applies a round brush mask")
        try check(pixel(dot, x: 8, y: 98) == pixel(original, x: 8, y: 98), "brush click does not affect a distant pixel")
        let encoded = png(painted)!
        let source = CGImageSourceCreateWithData(encoded as CFData, nil)!
        let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil)!
        try check(decoded.width == painted.width && decoded.height == painted.height, "PNG round trip")
        let resize = ResizeEdges.hit(at: .init(x: 10, y: 10), in: crop)
        try check(resize == [.left, .top], "resize top-left corner")
        try check(resize.resized(crop, by: .init(x: -100, y: 200), within: shot.canvas) == CGRect(x: 0, y: 92, width: 90, height: 8), "resize minimum size/bounds")

        let full = CGRect(x: 0, y: 0, width: 900, height: 650)
        let win = CGRect(x: 90, y: 80, width: 500, height: 300)
        let background = bitmap(Int(full.width), Int(full.height))!
        background.setFillColor(NSColor.white.cgColor)
        background.fill(full)
        let start = CGPoint(x: 100, y: 100)
        let display = DisplayShot(target: CaptureDisplay(id: 1, frame: full),
                                  shot: Shot(image: background.makeImage()!, size: full.size), windows: [win])
        let session = CaptureSession(display: display, initialPointer: CGPoint(x: start.x, y: full.height - start.y))
        let view = session.canvas
        let window = session.window
        try check(window.frame == full && window.contentView === view, "session creates one overlay for its target display")
        func mouse(_ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: .init(x: p.x, y: full.height - p.y), modifierFlags: [], timestamp: 0,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        func key(_ character: String, _ code: UInt16, flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                             context: nil, characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code)!
        }
        func windowBrightness() -> CGFloat? {
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: full) else { return nil }
            view.cacheDisplay(in: full, to: bitmap)
            return bitmap.colorAt(x: bitmap.pixelsWide * 4 / 9, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB)?.redComponent
        }
        view.mouseEntered(with: mouse(.mouseMoved, start))
        view.mouseMoved(with: mouse(.mouseMoved, start))
        guard let dimmed = windowBrightness() else { throw Failure(message: "initial mask renders") }
        try check(dimmed < 0.90 && view.selection == nil && view.export() == nil,
                  "opening over a window dims it rather than preselecting it")
        view.mouseDown(with: mouse(.leftMouseDown, start)); view.mouseUp(with: mouse(.leftMouseUp, start))
        try check(view.selection == nil, "a stationary click does not snap to the startup window")
        let overWindow = CGPoint(x: 120, y: 110)
        view.mouseMoved(with: mouse(.mouseMoved, overWindow))
        guard let highlighted = windowBrightness() else { throw Failure(message: "window highlight renders") }
        try check(highlighted > dimmed + 0.15 && view.selection == nil,
                  "moving over a window highlights it without committing a selection")
        view.mouseDown(with: mouse(.leftMouseDown, overWindow)); view.mouseUp(with: mouse(.leftMouseUp, overWindow))
        try check(view.selection == win, "click commits the highlighted window bounds")
        let border = view.subviews.first!
        try check(!border.isHidden && border.frame.width > 400 && border.frame.width < full.width, "toolbar measured and visible")
        let center = CGPoint(x: win.midX, y: win.midY)
        let resizeCorner = CGPoint(x: win.minX, y: win.minY)
        try check(view.selectionCursor(at: center) === NSCursor.openHand, "move tool cursor")
        try check(view.selectionCursor(at: resizeCorner) === LanShotToolCursors.diagonalNWSE, "diagonal resize cursor")
        let tools = (border.subviews.first as? NSStackView)?.arrangedSubviews.compactMap { $0 as? ToolbarHintButton } ?? []
        try check(tools.count >= 7 && tools.allSatisfy { !$0.hint.isEmpty && $0.toolTip == nil },
                  "each icon has a custom hint with no native tooltip")
        guard let hint = view.subviews.compactMap({ $0 as? ToolbarHintView }).first else {
            throw Failure(message: "toolbar hover hint view exists")
        }
        try check(hint.isHidden, "hints appear only on hover")
        let hoverEvent = mouse(.mouseMoved, center)
        tools[0].mouseEntered(with: hoverEvent)
        try check(!hint.isHidden && hint.frame.minY > border.frame.maxY && view.bounds.contains(hint.frame),
                  "hover hint is below the toolbar and stays on-screen")
        try check(hint.hitTest(hint.frame.origin) == nil, "hover hints do not consume clicks")
        tools[0].mouseExited(with: hoverEvent)
        try check(hint.isHidden, "leaving the hovered button hides its hint")
        guard let quickOCRIndex = tools.firstIndex(where: { $0.hint == "提取文本并复制" }),
              let selectOCRIndex = tools.firstIndex(where: { $0.hint == "提取文本并选取" }) else {
            throw Failure(message: "both OCR toolbar buttons are present")
        }
        try check(selectOCRIndex == quickOCRIndex + 1, "selectable OCR is next to the one-click OCR button")
        var ocrActions = [OutputAction]()
        session.onFinish = { _, action in ocrActions.append(action) }
        tools[quickOCRIndex].performClick(nil)
        tools[selectOCRIndex].performClick(nil)
        try check(ocrActions == [.recognizeAndCopy, .recognizeAndSelect], "OCR buttons dispatch separate copy and selection actions")
        guard let scroll = tools.first(where: { $0.hint.hasPrefix("滚动截图") }) else {
            throw Failure(message: "scroll capture toolbar button is present")
        }
        var scrollStarted = false
        session.onFinish = { _, action in scrollStarted = action == .scroll }
        try check(scroll.isEnabled, "scroll capture is available when the selection is tall enough")
        scroll.performClick(nil)
        try check(scrollStarted, "scroll toolbar button dispatches scroll capture")
        view.select(CGRect(x: 90, y: 80, width: 280, height: 80))
        try check(!scroll.isEnabled, "scroll capture cannot start with a short selection")
        view.select(win)
        guard let translate = tools.first(where: { $0.hint.hasPrefix("翻译") }) else {
            throw Failure(message: "translation toolbar button is present")
        }
        if #available(macOS 15.0, *) {
            var translating = false
            session.onFinish = { _, action in translating = action == .translate }
            translate.performClick(nil)
            try check(translating, "translation toolbar button dispatches automatic translation")
        } else {
            try check(!translate.isEnabled, "system translation is not offered on macOS 14")
        }
        session.onFinish = nil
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
        try check(Tool.allCases[5] == .mosaic && Tool.allCases[6] == .text, "mosaic is immediately left of text")
        let textAt = CGPoint(x: 190, y: 225)
        tools[6].performClick(nil)
        view.mouseDown(with: mouse(.leftMouseDown, textAt)); view.mouseUp(with: mouse(.leftMouseUp, textAt))
        guard let entry = view.subviews.compactMap({ $0 as? NSTextField }).first else { throw Failure(message: "text field opens") }
        if let editor = entry.currentEditor() { editor.string = "拖动文字 ABC" }
        else { entry.stringValue = "拖动文字 ABC" }
        tools[0].performClick(nil)  // Switching tools commits the input even without Enter.
        try check(view.marks.count == 2 && view.marks.last?.text == "拖动文字 ABC", "move button commits text input")
        func dragMouse(from start: CGPoint, to end: CGPoint) {
            view.mouseDown(with: mouse(.leftMouseDown, start))
            view.mouseDragged(with: mouse(.leftMouseDragged, end))
            view.mouseUp(with: mouse(.leftMouseUp, end))
        }
        let clickedText = CGPoint(x: textAt.x + 4, y: textAt.y + 10)
        let movedText = CGPoint(x: 250, y: 250)
        dragMouse(from: clickedText, to: CGPoint(x: movedText.x + 4, y: movedText.y + 10))
        try check(view.selection == win && view.marks.last?.start == movedText && view.marks[0].start == start, "drag moves text without moving crop or other marks")
        try check(view.performKeyEquivalent(with: key("z", 6, flags: .command)) && view.marks.last?.start == textAt, "undo text move")
        try check(view.performKeyEquivalent(with: key("z", 6, flags: [.command, .shift])) && view.marks.last?.start == movedText, "redo text move")
        dragMouse(from: CGPoint(x: 430, y: 300), to: CGPoint(x: 450, y: 305))
        try check(view.selection == win.offsetBy(dx: 20, dy: 5) && view.marks.last?.start == CGPoint(x: 270, y: 255), "empty-space drag moves crop and annotations")
        _ = view.performKeyEquivalent(with: key("z", 6, flags: .command))
        try check(view.marks.last?.start == CGPoint(x: 210, y: 230), "undo move preserves crop translation")
        _ = view.performKeyEquivalent(with: key("z", 6, flags: .command))
        try check(view.marks.count == 1, "second undo removes text")
        _ = view.performKeyEquivalent(with: key("z", 6, flags: [.command, .shift]))
        _ = view.performKeyEquivalent(with: key("z", 6, flags: [.command, .shift]))
        try check(view.marks.last?.start == CGPoint(x: 270, y: 255), "redo restores text and text move at translated crop")
        dragMouse(from: CGPoint(x: 274, y: 265), to: CGPoint(x: 810, y: 580))
        try check(view.marks.last?.textBounds?.maxX == view.selection?.maxX && view.marks.last?.textBounds?.maxY == view.selection?.maxY, "text drag is clamped to crop")
        tools[5].performClick(nil)
        guard let optionsPanel = view.subviews.compactMap({ $0 as? MosaicOptionsView }).first else { throw Failure(message: "mosaic options installed") }
        try check(!optionsPanel.isHidden && !optionsPanel.frame.isEmpty && !optionsPanel.frame.intersects(border.frame), "mosaic button reveals non-overlapping options bar")
        func segments(in view: NSView) -> [NSSegmentedControl] {
            if let control = view as? NSSegmentedControl { return [control] }
            return view.subviews.flatMap { segments(in: $0) }
        }
        let controls = segments(in: optionsPanel)
        try check(controls.count == 4 && !controls[2].isEnabled, "mosaic range control is disabled in rectangle mode")
        func chooseSegment(_ control: NSSegmentedControl, _ index: Int) {
            control.selectedSegment = index
            _ = control.sendAction(control.action, to: control.target)
        }
        let countBeforeMosaic = view.marks.count
        dragMouse(from: CGPoint(x: 160, y: 155), to: CGPoint(x: 230, y: 190))
        try check(view.marks.count == countBeforeMosaic + 1 && view.marks.last?.mosaicOptions == MosaicOptions(), "default mosaic applies to dragged rectangle")
        chooseSegment(controls[1], 1)
        try check(controls[2].isEnabled, "brush width becomes editable in brush mode")
        chooseSegment(controls[0], 1); chooseSegment(controls[2], 2); chooseSegment(controls[3], 2)
        let brushPoint = CGPoint(x: 260, y: 185)
        dragMouse(from: brushPoint, to: CGPoint(x: 345, y: 205))
        let applied = view.marks.last!
        let chosenOptions = MosaicOptions(pattern: .init(style: .blur, strength: .coarse), area: .brush, brush: .large)
        try check(applied.mosaicOptions == chosenOptions && applied.points.count == 2, "brush stroke records its own style, strength, and footprint")
        try check(view.marks[countBeforeMosaic].mosaicOptions == MosaicOptions(), "later settings do not change earlier mosaic")
        let prior = view.marks.count
        view.mouseDown(with: mouse(.leftMouseDown, brushPoint)); view.mouseUp(with: mouse(.leftMouseUp, brushPoint))
        try check(view.marks.count == prior + 1 && view.marks.last?.points.count == 1, "click adds one mosaic brush dot")
        try check(view.performKeyEquivalent(with: key("z", 6, flags: .command)) && view.marks.count == prior, "undo removes only the most recent brush stroke")
        tools[0].performClick(nil)
        try check(optionsPanel.isHidden, "leaving mosaic hides options")
        tools[5].performClick(nil)
        try check(!optionsPanel.isHidden && controls[0].selectedSegment == 1 && controls[1].selectedSegment == 1 && controls[2].selectedSegment == 2, "returning to mosaic keeps current preferences")
        view.select(view.bounds)
        tools[0].mouseEntered(with: hoverEvent)
        try check(!hint.isHidden && view.bounds.contains(hint.frame) && !hint.frame.intersects(optionsPanel.frame)
                  && hint.frame.minY > border.frame.maxY, "full-screen hint clears the toolbar and mosaic options")
        tools[0].mouseExited(with: hoverEvent)
        view.select(win)
        var copied = false
        session.onFinish = { _, action in copied = action == .copy }
        view.keyDown(with: key("\r", 36))
        try check(copied && view.export() != nil, "Enter triggers export")
        view.rightMouseDown(with: mouse(.rightMouseDown, start))
        try check(view.selection == nil && view.marks.isEmpty, "right-click clears select and marks")
        view.mouseDown(with: mouse(.leftMouseDown, start)); view.mouseDragged(with: mouse(.leftMouseDragged, end)); view.mouseUp(with: mouse(.leftMouseUp, end))
        try check(view.selection == CGRect(corner: start, to: end), "drag overrides window snapping")
        view.rightMouseDown(with: mouse(.rightMouseDown, start))
        let outside = CGPoint(x: full.width + 180, y: 215)
        view.mouseDown(with: mouse(.leftMouseDown, start)); view.mouseDragged(with: mouse(.leftMouseDragged, outside)); view.mouseUp(with: mouse(.leftMouseUp, outside))
        try check(view.selection == CGRect(corner: start, to: CGPoint(x: full.width, y: outside.y)),
                  "a drag across the display edge stops at the selected screen boundary")
        view.keyDown(with: key("f", 3))
        try check(view.selection == full, "F selects whole display")
        if let url = ProcessInfo.processInfo.environment["LANSHOT_TEST_PREVIEW"] {
            view.select(CGRect(x: 196, y: 122, width: 572, height: 330))
            let showMosaic = ProcessInfo.processInfo.environment["LANSHOT_TEST_MOSAIC_PREVIEW"] != nil
            view.keyDown(with: showMosaic ? key("6", 22) : key("4", 21))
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
    do { try test(); try testRecognition(); try testCaptureDisplayTarget(); try testCaptureShortcuts(); try testPermissionPrompts(); try testScrollProgress(); try testScrollStitching(); print("PASS: Retina crop, bitmap orientation, annotation, text, mosaic styles/masks/ranges, PNG, single-display capture targeting, deferred window highlighting, selection, toolbar, tool cursors, text dragging, undo/redo, export dispatch, Vision OCR, one-click copy, selective copying, scrolling stitches, exact size limits, adaptive scroll recovery, Esc stop, permission prompts, shortcut recording and preferences, hover hints and translation dispatch"); return 0 }
    catch let failure as Failure { print("FAIL: \(failure.message)"); return 1 }
    catch { print("FAIL: \(error)"); return 1 }
}
