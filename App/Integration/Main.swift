import AppKit

@main
@MainActor
enum Main {
    static func main() {
        let application = NSApplication.shared
        let delegate = ApplicationDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { application.run() }
    }
}

@MainActor
final class ApplicationDelegate: NSObject, NSApplicationDelegate {
    private var session: Session?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Hosted unit tests must never inspect the user's clipboard or register global shortcuts.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              NSClassFromString("XCTestCase") == nil else { return }
        let demo = ProcessInfo.processInfo.arguments.contains("--demo")
        if !demo, let id = Bundle.main.bundleIdentifier,
           let live = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .first(where: { $0.processIdentifier != getpid() && !$0.isTerminated }) {
            live.activate()
            NSApp.terminate(nil)
            return
        }
        do {
            let instance = try Session(demo: demo)
            session = instance
            if !demo { AppUpdates.shared.start() }
            instance.start()
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = tr("Не удалось открыть историю", "Couldn’t open history")
            alert.informativeText = error.localizedDescription
            NSApp.activate()
            alert.runModal()
            NSApp.terminate(nil)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        session?.reopen()
        return true
    }

    func applicationDidResignActive(_ notification: Notification) {
        session?.resigned()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        session?.syncOptions()
    }

    func applicationWillTerminate(_ notification: Notification) {
        session?.stop()
        AppUpdates.shared.finish()
    }
}
