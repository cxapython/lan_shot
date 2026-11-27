import AppKit

@main
struct Entry {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        if CommandLine.arguments.contains("--self-test") {
            app.setActivationPolicy(.accessory)
            exit(runSelfTest())
        }
        if CommandLine.arguments.contains("--screen-probe") {
            app.setActivationPolicy(.accessory)
            if !ScreenGrabber.hasPermission { print("Screen Recording: not granted"); exit(2) }
            Task {
                do {
                    guard let target = ScreenGrabber.targetDisplay(at: NSEvent.mouseLocation) else {
                        print("Screen Recording: no display found"); exit(1)
                    }
                    let display = try await ScreenGrabber.grab(on: target)
                    print("Screen Recording: \(display.shot.image.width)×\(display.shot.image.height); \(display.windows.count) windows")
                    exit(0)
                } catch { print("ScreenCaptureKit: \(error)"); exit(1) }
            }
            app.run()
            exit(1)
        }
        app.setActivationPolicy(.regular)
        let delegate = ShotApp()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
