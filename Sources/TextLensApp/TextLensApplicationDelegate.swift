import AppKit

@MainActor
final class TextLensApplicationDelegate: NSObject, NSApplicationDelegate {
    let loginItemController = LoginItemController()
    private var capturePanelContent: (() -> NSViewController)?
    private var capturePanel: NSWindow?
    private var needsCapturePanelPresentation = false
    private var settingsContent: (() -> NSViewController)?
    private var settingsWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let launchEvent = NSAppleEventManager.shared().currentAppleEvent
        let launchReason = launchEvent?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
        if launchReason != keyAELaunchedAsLogInItem {
            showCapturePanel()
        }

        loginItemController.refresh()
        guard loginItemController.shouldAskOnFirstRun else { return }

        NSApplication.shared.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Open TextLens when you sign in?"
        alert.informativeText = "TextLens will be ready in the menu bar when you sign in. You can change this later in Settings → General."
        alert.addButton(withTitle: "Enable")
        alert.addButton(withTitle: "Not now")

        let enable = alert.runModal() == .alertFirstButtonReturn
        loginItemController.respondToFirstRunPrompt(enable: enable)

        guard enable else { return }
        presentEnableResult()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showCapturePanel()
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        loginItemController.refresh()
    }

    func configureWindows(
        capturePanel: @escaping () -> NSViewController,
        settings: @escaping () -> NSViewController
    ) {
        capturePanelContent = capturePanel
        settingsContent = settings
        if needsCapturePanelPresentation {
            needsCapturePanelPresentation = false
            Task { showCapturePanel() }
        }
    }

    func showCapturePanel() {
        if capturePanel == nil {
            guard let capturePanelContent else {
                needsCapturePanelPresentation = true
                return
            }
            capturePanel = makeWindow(
                title: "TextLens",
                content: capturePanelContent(),
                size: NSSize(width: 780, height: 525),
                minimumSize: NSSize(width: 660, height: 400),
                autosaveName: "TextLensCapturePanel"
            )
        }
        present(capturePanel)
    }

    func showSettings() {
        if settingsWindow == nil, let settingsContent {
            settingsWindow = makeWindow(
                title: "TextLens Settings",
                content: settingsContent(),
                size: NSSize(width: 730, height: 560),
                minimumSize: NSSize(width: 660, height: 490),
                autosaveName: "TextLensSettingsWindow"
            )
        }
        present(settingsWindow)
    }

    private func makeWindow(
        title: String, content: NSViewController, size: NSSize, minimumSize: NSSize, autosaveName: String
    ) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.tabbingMode = .disallowed
        window.contentViewController = content
        window.contentMinSize = minimumSize
        window.setContentSize(size)
        window.isReleasedWhenClosed = false
        window.center()
        window.setFrameAutosaveName(autosaveName)
        return window
    }

    private func present(_ window: NSWindow?) {
        guard let window else { return }
        NSApplication.shared.activate(ignoringOtherApps: true)
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
    }

    private func presentEnableResult() {
        switch loginItemController.state {
        case .enabled:
            return
        case .requiresApproval:
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = "Approve TextLens in Login Items"
            alert.informativeText = loginItemController.errorMessage
                ?? "TextLens is waiting for approval in System Settings. It won't start at login until you allow it."
            alert.addButton(withTitle: "Open Login Items Settings…")
            alert.addButton(withTitle: "Not now")
            if alert.runModal() == .alertFirstButtonReturn {
                loginItemController.openSystemSettings()
            }
        case .notRegistered, .unavailable:
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Couldn't enable launch at login"
            alert.informativeText = loginItemController.errorMessage
                ?? "TextLens wasn't added to Login Items. You can try again in Settings → General."
            alert.addButton(withTitle: "OK")
            alert.runModal()
        }
    }
}
