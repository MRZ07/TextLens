import SwiftUI
import TextLensCore

struct CapturePanelView: View {
    @ObservedObject var model: CaptureViewModel
    let openSettings: () -> Void
    @State private var selection: CapturedText.ID?
    @State private var confirmingClear = false
    @State private var copiedCapture: CapturedText.ID?
    @State private var copyReset: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searchFocused: Bool

    private var selectedCapture: CapturedText? {
        model.filteredHistory.first { $0.id == selection }
    }

    var body: some View {
        VStack(spacing: 0) {
            captureStatus
            historyHeader
            Divider()
            historyContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background { TextLensWindowBackground() }
        .onChange(of: model.filteredHistory.map(\.id), initial: true) { _, current in
            if selectedCapture == nil {
                selection = current.first
            }
        }
        .onChange(of: model.history.first?.id) { _, latest in
            if model.filteredHistory.first?.id == latest {
                selection = latest
            }
        }
        .onChange(of: selection) { _, _ in resetCopyFeedback() }
        .onDisappear { resetCopyFeedback() }
        .confirmationDialog(
            "Clear all captures?",
            isPresented: $confirmingClear,
            titleVisibility: .visible
        ) {
            Button("Clear History", role: .destructive) {
                model.clearHistory()
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("This permanently removes saved text from this Mac.")
        }
    }

    private var historyHeader: some View {
        HStack(spacing: 12) {
            Text("Capture History")
                .font(.system(.title3, weight: .semibold))
                .accessibilityAddTraits(.isHeader)

            Spacer()

            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Search captures", text: $model.searchText)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
            }
            .padding(.horizontal, 12)
            .frame(width: 210, height: 31)
            .textLensGlass(in: Capsule())
            .overlay {
                if searchFocused {
                    Capsule().strokeBorder(Color.accentColor, lineWidth: 2)
                }
            }
            .disabled(model.history.isEmpty)

            Button {
                confirmingClear = true
            } label: {
                Label("Clear History", systemImage: "trash")
                    .labelStyle(.iconOnly)
            }
            .textLensAction()
            .help("Clear History")
            .disabled(!model.canClearHistory)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var historyContent: some View {
        if let error = model.historyLoadError {
            ContentUnavailableView {
                Label("History unavailable", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("Reload History", action: model.reloadHistory)
            }
        } else if model.history.isEmpty {
            ContentUnavailableView {
                Label("No captures yet", systemImage: "text.viewfinder")
            } description: {
                Text("Recognized text will appear here.")
            }
        } else if model.filteredHistory.isEmpty {
            ContentUnavailableView.search(text: model.searchText)
        } else {
            HSplitView {
                List(model.filteredHistory, selection: $selection) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.text)
                            .lineLimit(2)
                        Text(item.capturedAt, format: .dateTime.month().day().hour().minute())
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 5)
                    .tag(item.id)
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
                .background(.thinMaterial)
                .frame(minWidth: 210, idealWidth: 245, maxWidth: 275)

                if let selectedCapture {
                    captureDetail(selectedCapture)
                } else {
                    ContentUnavailableView("Select a capture", systemImage: "text.alignleft")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private func captureDetail(_ item: CapturedText) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Captured text")
                        .font(.system(.title2, design: .rounded, weight: .semibold))
                    Text(item.capturedAt, format: .dateTime.year().month().day().hour().minute())
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    resetCopyFeedback()
                    if model.copyAgain(item) {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                            copiedCapture = item.id
                        }
                        copyReset = Task { @MainActor in
                            do { try await Task.sleep(for: .seconds(1.4)) }
                            catch { return }
                            resetCopyFeedback()
                        }
                    }
                } label: {
                    ZStack {
                        Label("Copy Text", systemImage: "doc.on.doc")
                            .opacity(copiedCapture == item.id ? 0 : 1)
                            .accessibilityHidden(copiedCapture == item.id)
                        Label("Copied", systemImage: "checkmark")
                            .opacity(copiedCapture == item.id ? 1 : 0)
                            .accessibilityHidden(copiedCapture != item.id)
                    }
                    .fixedSize()
                }
                .buttonStyle(.bordered)
                .disabled(model.isWorking)
            }
            .padding(20)

            Divider()
            ScrollView {
                Text(item.text)
                    .font(.body)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }
            .id(item.id)
        }
        .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
    }

    private func resetCopyFeedback() {
        copyReset?.cancel()
        copyReset = nil
        copiedCapture = nil
    }

    private var captureStatus: some View {
        HStack(spacing: 14) {
            Group {
                if model.phase.isWorking {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: model.feedback.symbol)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(feedbackColor)
                }
            }
            .frame(width: 50, height: 50)
            .background(feedbackColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 16))
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 5) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.feedback.title)
                        .font(.system(.title2, weight: .semibold))
                    Text(model.feedback.detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)

                if model.feedback.needsScreenRecordingAccess {
                    Button("Open Screen Recording Settings", action: CaptureViewModel.openScreenRecordingSettings)
                        .buttonStyle(.link)
                }
            }

            Spacer(minLength: 6)

            if #available(macOS 26, *) {
                GlassEffectContainer(spacing: 8) { captureActions }
            } else {
                captureActions
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 22)
        .padding(.bottom, 18)
    }

    private var captureActions: some View {
        HStack(spacing: 8) {
            if model.phase.isWorking {
                Button("Cancel Capture", action: model.cancelCapture)
                    .textLensAction()
                    .keyboardShortcut(.cancelAction)
            } else {
                Button("Capture Text", systemImage: "viewfinder", action: model.capture)
                    .textLensAction(prominent: true)
                    .disabled(model.isWorking)
            }

            Button("Open Image…", systemImage: "photo", action: model.chooseImage)
                .labelStyle(.iconOnly)
                .textLensAction()
                .help("Read Text from Image")
                .disabled(model.isWorking)

            Button("Settings…", systemImage: "gearshape", action: openSettings)
                .labelStyle(.iconOnly)
                .textLensAction()
                .help("Settings")
                .keyboardShortcut(",", modifiers: .command)
        }
        .controlSize(.large)
    }

    private var feedbackColor: Color {
        switch model.feedback.tone {
        case .neutral: .accentColor
        case .success: .green
        case .warning: .orange
        case .error: .red
        }
    }
}
