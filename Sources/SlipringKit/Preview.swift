/// A window that shows exactly what the call sees.
import AppKit

final class Preview {
    private let lock = NSLock()
    private var open = false, busy = false  // behind `lock`

    // Main thread only
    private var window: NSWindow?
    private let screen = CALayer()
    private var shown: Picture?  // kept, or its memory would be used for the next picture while it is still on the screen

    /// Main thread only.
    func show() {
        let window = window ?? make()
        self.window = window
        lock.withLock { open = true }
        NSApplication.shared.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func make() -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 450),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        window.title = "What the call sees"
        window.contentAspectRatio = CGSize(width: Full.width, height: Full.height)
        window.contentMinSize = CGSize(width: 320, height: 180)
        window.isReleasedWhenClosed = false
        screen.backgroundColor = .black
        screen.contentsGravity = .resizeAspect
        let view = NSView()
        view.layer = screen
        view.wantsLayer = true
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.image)
        view.setAccessibilityLabel(window.title)
        window.contentView = view
        window.center()
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window,
                                               queue: nil) { [weak self] _ in self?.close() }
        return window
    }

    private func close() {
        lock.withLock { open = false }
        screen.contents = nil
        shown = nil
    }

    /// Shows a picture if the window is open. Safe from any thread, and never waits: pictures that come while the main
    /// thread is behind are left out.
    func offer(_ picture: Picture) {
        let wanted = lock.withLock {
            guard open && !busy else { return false }
            busy = true
            return true
        }
        guard wanted else { return }
        DispatchQueue.main.async { [self] in
            if lock.withLock({ busy = false; return open }) {
                CATransaction.begin()
                CATransaction.setDisableActions(true)  // no cross-fade from picture to picture
                screen.contents = CVPixelBufferGetIOSurface(picture)?.takeUnretainedValue()
                CATransaction.commit()
                shown = picture
            }
        }
    }
}

/// Sends every picture to the call, and to the preview.
final class Output: PictureSink {
    private let camera: PictureSink, preview: Preview

    init(camera: PictureSink, preview: Preview) {
        (self.camera, self.preview) = (camera, preview)
    }

    var problem: String { camera.problem }

    func send(_ picture: Picture) {
        camera.send(picture)
        preview.offer(picture)
    }
}
