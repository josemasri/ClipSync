import AppKit
import SwiftUI
import os

@main
struct ClipSyncApp {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let log = Logger(subsystem: "com.clipsync", category: "app")
    private var state: AppState!
    private var menuBar: MenuBarController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        log.info("ClipSync starting")
        let state = AppState()
        self.state = state
        self.menuBar = MenuBarController(state: state)
        state.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        state?.stop()
    }
}
