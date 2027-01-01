import AppKit
import Combine
import Foundation
import KeyboardShortcuts
import TextLensCore
import UniformTypeIdentifiers

enum CapturePhase: Equatable {
    case idle
    case capturing
    case recognizing
    case recognized
    case copied
    case failed

    var isWorking: Bool {
        self == .capturing || self == .recognizing
    }
}

private enum CaptureTextMode: Equatable {
    case preserveLineBreaks
    case singleLine
}

private enum CaptureSource {
    case screen
    case image(URL)
}

enum FeedbackTone: Equatable {
    case neutral
    case success
    case warning
    case error
}

struct CaptureFeedback {
    let title: String
    let detail: String
    let tone: FeedbackTone
    var needsScreenRecordingAccess = false

    var symbol: String {
        switch tone {
        case .neutral: "text.viewfinder"
        case .success: "checkmark.circle"
        case .warning: "exclamationmark.triangle"
        case .error: "exclamationmark.circle"
        }
    }
}

@MainActor
final class CaptureViewModel: ObservableObject {
    @Published private(set) var phase: CapturePhase = .idle
    @Published private(set) var feedback = CaptureFeedback(
        title: "Ready to capture",
        detail: "Select an area of your screen or open an image to read its text.",
        tone: .neutral
    )
    @Published private(set) var history: [CapturedText] = []
    @Published private(set) var historyLoadError: String?
    @Published var searchText = ""
    @Published private var isChoosingImage = false

    private let screenCapture: any ScreenCapturing
    private let recognizer: (any TextRecognizing)?
    private let clipboard: any ClipboardWriting
    private let historyStore: CaptureHistoryStore
    let preferences: CapturePreferences
    private let notificationService: any CaptureNotificationSending
    private let selectionTimeout: Duration
    private let recognitionTimeout: Duration
    private var recognitionWarmUp: Task<Void, Never>?
    private var captureShortcutTasks: [Task<Void, Never>] = []
    private var captureTask: Task<Void, Never>?
    private var captureTimeoutTask: Task<Void, Never>?

    var isWorking: Bool { phase.isWorking || isChoosingImage }
    var canClearHistory: Bool { !isWorking && (!history.isEmpty || historyLoadError != nil) }

    var filteredHistory: [CapturedText] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return history }
        return history.filter { $0.text.localizedCaseInsensitiveContains(query) }
    }

    init(
        screenCapture: any ScreenCapturing = MacOSScreenCapture(),
        recognizer: (any TextRecognizing)? = nil,
        recognitionWarmUp: Task<Void, Never>? = nil,
        clipboard: any ClipboardWriting = SystemClipboard(),
        historyStore: CaptureHistoryStore = CaptureHistoryStore(),
        preferences: CapturePreferences? = nil,
        notificationService: (any CaptureNotificationSending)? = nil,
        listensForCaptureShortcuts: Bool = true,
        selectionTimeout: Duration = .seconds(90),
        recognitionTimeout: Duration = .seconds(20)
    ) {
        self.screenCapture = screenCapture
        self.recognizer = recognizer
        self.clipboard = clipboard
        self.historyStore = historyStore
        self.preferences = preferences ?? CapturePreferences()
        self.notificationService = notificationService ?? CaptureNotificationService()
        self.selectionTimeout = selectionTimeout
        self.recognitionTimeout = recognitionTimeout
        self.recognitionWarmUp = recognitionWarmUp
        if let recognitionWarmUp {
            Task { [weak self] in
                await recognitionWarmUp.value
                self?.recognitionWarmUp = nil
            }
        }
        reloadHistory()
        if listensForCaptureShortcuts {
            let preserveLineBreaksTask = Task { [weak self] in
                for await _ in KeyboardShortcuts.events(.keyUp, for: .captureText) {
                    guard let self else { return }
                    self.capture()
                }
            }
            let singleLineTask = Task { [weak self] in
                for await _ in KeyboardShortcuts.events(.keyUp, for: .captureTextWithoutLineBreaks) {
                    guard let self else { return }
                    self.captureWithoutLineBreaks()
                }
            }
            captureShortcutTasks = [preserveLineBreaksTask, singleLineTask]
        }
    }

    deinit {
        captureShortcutTasks.forEach { $0.cancel() }
        captureTask?.cancel()
        captureTimeoutTask?.cancel()
    }

    func capture() {
        startCapture(from: .screen, mode: .preserveLineBreaks)
    }

    func captureWithoutLineBreaks() {
        startCapture(from: .screen, mode: .singleLine)
    }

    func chooseImage() {
        guard !isWorking else { return }
        isChoosingImage = true

        let panel = NSOpenPanel()
        panel.title = "Read text from an image"
        panel.prompt = "Read Text"
        panel.allowedContentTypes = [.image]
        let parentWindow = NSApplication.shared.keyWindow
        NSApplication.shared.activate(ignoringOtherApps: true)
        let handleSelection: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self else { return }
            self.isChoosingImage = false
            if response == .OK, let url = panel.url {
                self.importImage(at: url)
            }
        }
        if let parentWindow, parentWindow.isVisible, parentWindow.attachedSheet == nil {
            panel.beginSheetModal(for: parentWindow, completionHandler: handleSelection)
        } else {
            panel.begin(completionHandler: handleSelection)
        }
    }

    func importImage(at url: URL) {
        startCapture(from: .image(url), mode: .preserveLineBreaks)
    }

    static func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    private func startCapture(from source: CaptureSource, mode: CaptureTextMode) {
        guard !isWorking else { return }
        let recognizer = recognizer ?? VisionTextRecognizer(
            mode: preferences.recognitionMode,
            language: preferences.preferredRecognitionLanguage,
            correctsLanguage: preferences.correctsLanguage
        )
        let autoCopy = preferences.autoCopy
        let notifyOnSuccess = preferences.notifyOnSuccess
        let playNotificationSound = preferences.playNotificationSound
        switch source {
        case .screen:
            phase = .capturing
            feedback = CaptureFeedback(
                title: "Choose a region…",
                detail: "Drag around the text. Press Escape to cancel.",
                tone: .neutral
            )
            scheduleCaptureTimeout(after: selectionTimeout, title: "Screen capture timed out")
        case .image:
            phase = .recognizing
            feedback = CaptureFeedback(
                title: "Opening image…",
                detail: "TextLens is loading the selected image.",
                tone: .neutral
            )
            scheduleCaptureTimeout(after: recognitionTimeout, title: "Opening image timed out")
        }

        captureTask = Task { [weak self] in
            await self?.performCapture(
                from: source,
                recognizer: recognizer,
                autoCopy: autoCopy,
                notifyOnSuccess: notifyOnSuccess,
                playNotificationSound: playNotificationSound,
                mode: mode
            )
        }
    }

    func cancelCapture() {
        guard captureTask != nil else { return }
        captureTask?.cancel()
        finishCapture()
        showCaptureCancelled()
    }

    private func scheduleCaptureTimeout(after duration: Duration, title: String) {
        captureTimeoutTask?.cancel()
        captureTimeoutTask = Task { [weak self] in
            do {
                try await Task.sleep(for: duration)
                try Task.checkCancellation()
            } catch {
                return
            }
            guard let self else { return }
            self.cancelCapture()
            self.presentError(title: title, detail: "Start another capture to try again.")
        }
    }

    private func finishCapture() {
        captureTimeoutTask?.cancel()
        captureTimeoutTask = nil
        captureTask = nil
    }

    private func showCaptureCancelled() {
        phase = .idle
        feedback = CaptureFeedback(
            title: "Capture cancelled",
            detail: "You can start another capture whenever you're ready.",
            tone: .neutral
        )
    }

    @discardableResult
    func copyAgain(_ capture: CapturedText) -> Bool {
        guard !isWorking else { return false }
        do {
            try clipboard.copy(capture.text)
            phase = .copied
            feedback = CaptureFeedback(
                title: "Copied again",
                detail: "This text is ready to paste.",
                tone: .success
            )
            return true
        } catch {
            presentError(
                title: "Couldn't copy that capture",
                detail: error.localizedDescription
            )
            return false
        }
    }

    func clearHistory() {
        guard canClearHistory else { return }
        do {
            try historyStore.clear()
            history.removeAll()
            historyLoadError = nil
            phase = .idle
            feedback = CaptureFeedback(
                title: "History cleared",
                detail: "Saved captures have been removed from this Mac.",
                tone: .success
            )
        } catch {
            presentError(
                title: "Couldn't clear local history",
                detail: error.localizedDescription
            )
        }
    }

    func reloadHistory() {
        do {
            history = try historyStore.load().sorted { $0.capturedAt > $1.capturedAt }
            historyLoadError = nil
        } catch {
            history = []
            historyLoadError = error.localizedDescription
            feedback = CaptureFeedback(
                title: "History couldn't be loaded",
                detail: "Your captures stay on this Mac. Try loading history again.",
                tone: .warning
            )
        }
    }

    private func performCapture(
        from source: CaptureSource,
        recognizer: any TextRecognizing,
        autoCopy: Bool,
        notifyOnSuccess: Bool,
        playNotificationSound: Bool,
        mode: CaptureTextMode
    ) async {
        defer {
            // A cancelled operation may return after its replacement has started.
            if !Task.isCancelled { finishCapture() }
        }
        guard !Task.isCancelled else { return }
        let imageData: Data
        switch source {
        case .screen:
            do {
                let capturedImage = try await screenCapture.captureRegion()
                guard !Task.isCancelled else { return }
                guard let capturedImage else {
                    showCaptureCancelled()
                    return
                }
                imageData = capturedImage
            } catch let error as ScreenRecordingAccessRequired {
                guard !Task.isCancelled else { return }
                phase = .failed
                feedback = CaptureFeedback(
                    title: "Screen recording access required",
                    detail: error.localizedDescription,
                    tone: .error,
                    needsScreenRecordingAccess: true
                )
                return
            } catch {
                guard !Task.isCancelled else { return }
                presentError(
                    title: "Couldn't capture the screen",
                    detail: "\(error.localizedDescription) Try another region or open a saved image."
                )
                return
            }
        case .image(let url):
            do {
                imageData = try await Task.detached(priority: .userInitiated) {
                    try Data(contentsOf: url)
                }.value
            } catch {
                guard !Task.isCancelled else { return }
                presentError(
                    title: "Couldn't open the image",
                    detail: error.localizedDescription
                )
                return
            }
        }

        guard !Task.isCancelled else { return }
        phase = .recognizing
        // Accurate Vision requests may take tens of seconds to compile on first launch.
        // Let a supported Fast request run immediately while the accurate model loads.
        let startupTimeout = Duration.seconds(120)
        if let recognitionWarmUp, (recognizer as? VisionTextRecognizer)?.usesFastPass != true {
            feedback = CaptureFeedback(
                title: "Preparing text recognition…",
                detail: "macOS is loading the text recognition model. Your selection is ready.",
                tone: .neutral
            )
            scheduleCaptureTimeout(after: startupTimeout, title: "Text recognition setup timed out")
            await recognitionWarmUp.value
            guard !Task.isCancelled else { return }
            self.recognitionWarmUp = nil
        }
        feedback = CaptureFeedback(
            title: "Reading text…",
            detail: "TextLens is recognizing text on this Mac.",
            tone: .neutral
        )
        let timeout = recognitionWarmUp == nil ? recognitionTimeout : startupTimeout
        scheduleCaptureTimeout(after: timeout, title: "Text recognition timed out")

        let recognizedText: String
        do {
            let rawText = try await recognizer
                .recognize(imageData: imageData)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            recognizedText = mode == .singleLine ? Self.joinLines(rawText) : rawText
        } catch {
            guard !Task.isCancelled else { return }
            presentError(
                title: "Couldn't read text from that area",
                detail: error.localizedDescription
            )
            return
        }

        guard !Task.isCancelled else { return }
        guard !recognizedText.isEmpty else {
            presentError(
                title: "No text found",
                detail: "Try a tighter crop around the text or choose its language in Settings."
            )
            return
        }

        let item = CapturedText(id: UUID(), text: recognizedText, capturedAt: Date())
        var copyFailure: Error?
        if autoCopy {
            do {
                try clipboard.copy(recognizedText)
            } catch {
                copyFailure = error
            }
        }

        let copied = autoCopy && copyFailure == nil
        do {
            history = try historyStore.append(item).sorted { $0.capturedAt > $1.capturedAt }
            historyLoadError = nil
        } catch {
            phase = copied ? .copied : .failed
            feedback = CaptureFeedback(
                title: copied ? "Copied, but not saved to history" : "Text recognized, but not saved",
                detail: copied
                    ? "The text is on your clipboard. History couldn't be updated: \(error.localizedDescription)"
                    : "History couldn't be updated: \(error.localizedDescription)",
                tone: .warning
            )
            if copied && notifyOnSuccess {
                sendSuccessNotification(for: recognizedText, copied: true, playSound: playNotificationSound)
            }
            return
        }

        phase = copied ? .copied : .recognized
        if let copyFailure {
            feedback = CaptureFeedback(
                title: "Saved to History",
                detail: "Automatic copying failed. Use Copy Text to try again. \(copyFailure.localizedDescription)",
                tone: .warning
            )
            return
        }

        feedback = CaptureFeedback(
            title: copied ? "Text copied" : "Text recognized",
            detail: copied
                ? "It's ready to paste and has been saved in local history."
                : "The text is ready to review and copy in Capture History.",
            tone: .success
        )
        if notifyOnSuccess {
            sendSuccessNotification(for: recognizedText, copied: copied, playSound: playNotificationSound)
        }
    }

    private func sendSuccessNotification(for text: String, copied: Bool, playSound: Bool) {
        Task { [notificationService] in
            await notificationService.notifySuccess(
                recognizedText: text,
                copiedToClipboard: copied,
                playSound: playSound
            )
        }
    }

    private static func joinLines(_ text: String) -> String {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private func presentError(title: String, detail: String) {
        phase = .failed
        feedback = CaptureFeedback(title: title, detail: detail, tone: .error)
    }
}
