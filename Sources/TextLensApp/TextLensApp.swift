import SwiftUI
import AppKit
import KeyboardShortcuts
import TextLensCore

@main
struct TextLensApp: App {
    @NSApplicationDelegateAdaptor(TextLensApplicationDelegate.self) private var applicationDelegate
    @StateObject private var model = CaptureViewModel(
        recognitionWarmUp: Task.detached(priority: .utility) { await VisionTextRecognizer.warmUp() }
    )

    var body: some Scene {
        let model = model
        let applicationDelegate = applicationDelegate
        let loginItemController = applicationDelegate.loginItemController
        let _ = applicationDelegate.configureWindows(
            capturePanel: { [weak applicationDelegate] in
                let controller = NSHostingController(rootView: CapturePanelView(
                    model: model,
                    openSettings: { applicationDelegate?.showSettings() }
                ))
                controller.sizingOptions = []
                return controller
            },
            settings: { [weak applicationDelegate] in
                let controller = NSHostingController(rootView: SettingsView(
                    model: model,
                    preferences: model.preferences,
                    loginItemController: loginItemController,
                    openHistory: { applicationDelegate?.showCapturePanel() }
                ))
                controller.sizingOptions = []
                return controller
            }
        )

        MenuBarExtra {
            Button(action: model.capture) {
                Label("Capture Text", systemImage: "viewfinder")
            }
            .globalKeyboardShortcut(.captureText)
            .disabled(model.isWorking)

            Button(action: model.captureWithoutLineBreaks) {
                Label("Capture as One Line", systemImage: "text.alignleft")
            }
            .globalKeyboardShortcut(.captureTextWithoutLineBreaks)
            .disabled(model.isWorking)

            Button("Read Text from Image…", systemImage: "photo", action: model.chooseImage)
                .disabled(model.isWorking)

            if model.phase.isWorking {
                Button("Cancel Capture", systemImage: "xmark.circle", action: model.cancelCapture)
            }

            Section {
                Button("Open TextLens", systemImage: "macwindow", action: applicationDelegate.showCapturePanel)

                Button("Settings…", systemImage: "gearshape", action: applicationDelegate.showSettings)
                    .keyboardShortcut(",", modifiers: .command)
            }

            if model.phase != .idle || model.feedback.tone != .neutral {
                Section("Last activity") {
                    Button(model.feedback.title, systemImage: model.feedback.symbol, action: applicationDelegate.showCapturePanel)
                    if model.feedback.needsScreenRecordingAccess {
                        Button("Open Screen Recording Settings…", systemImage: "arrow.up.forward.app") {
                            CaptureViewModel.openScreenRecordingSettings()
                        }
                    }
                }
            }

            Divider()

            Button("About TextLens") {
                NSApplication.shared.orderFrontStandardAboutPanel(options: [:])
            }

            Button("Quit TextLens") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q", modifiers: .command)
        } label: {
            Label("TextLens", systemImage: menuBarSymbol)
        }
        .menuBarExtraStyle(.menu)

    }

    private var menuBarSymbol: String {
        if model.isWorking { return "ellipsis.circle" }
        if model.feedback.tone == .error { return "exclamationmark.circle" }
        return "text.viewfinder"
    }
}
