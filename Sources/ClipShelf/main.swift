import AppKit

MainActor.assumeIsolated {
    if CommandLine.arguments.contains("--self-test") { exit(SelfTest.run()) }

    // Menu-bar-only agent app, like Paste (LSUIElement).
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
