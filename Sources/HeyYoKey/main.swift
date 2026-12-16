import AppKit

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let controller = AppController()
    app.setActivationPolicy(.accessory)
    controller.start()
    // keep a strong reference for the app's lifetime
    AppController.shared = controller
}
NSApplication.shared.run()
