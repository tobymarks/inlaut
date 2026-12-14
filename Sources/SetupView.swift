import AppKit
import SwiftUI

/// First-run window: downloads the speech model and walks through the two
/// permissions. Opened by AppState, which is why it is not a SwiftUI scene.
@MainActor
final class SetupWindow: NSObject, NSWindowDelegate {
    private weak var app: AppState?
    var isKey: Bool { window?.isKeyWindow == true }

    func windowWillClose(_ notification: Notification) {
        guard let app else { return }
        if app.dictation.isTrial { app.cancelDictation() }
        app.dictation.trialText = ""
    }

    private var window: NSWindow?

    func show(state: AppState) {
        app = state
        if window == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SetupView(state: state) { [weak self] in
                self?.window?.close()
            }))
            window.delegate = self
            window.title = String(localized: "Set Up inlaut")
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SetupView: View {
    let state: AppState
    let done: () -> Void
    @State private var conflicts = GlobeKeySetting.conflicts
    private var ready: Bool {
        state.activeEngine != nil && state.microphoneGranted && state.accessibilityGranted &&
            (state.trigger != .globe || !conflicts)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            InlautBrandHeader(title: "Your voice. Straight to text.",
                              subtitle: "Set it up once. Then dictate straight into any text field. Your voice stays on this Mac.")

            VStack(alignment: .leading, spacing: 14) {
                Step(number: 1, done: state.activeEngine != nil, title: "Speech Recognition") {
                    Picker("Language", selection: Bindable(state).language) {
                        ForEach(DictationLanguage.allCases) { Text($0.label).tag($0) }
                    }
                    .disabled(state.isDictating)
                    if state.models.engineChoice == .parakeet {
                        ModelStatusView(state: state)
                    } else {
                        Text(state.status.label)
                    }
                }
                Step(number: 2, done: state.microphoneGranted, title: "Allow microphone") {
                    if !state.microphoneGranted {
                        Button("Allow Microphone …") { state.permissions.requestMicrophone() }
                    }
                }
                if state.trigger == .globe {
                    Step(number: 3, done: !conflicts, title: "Free up the 🌐 key for inlaut") {
                        if conflicts {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Under Keyboard, set “Press 🌐 key to” to “Do Nothing”.")
                                    .font(.callout).foregroundStyle(.secondary)
                                Button("Open Keyboard Settings …") { GlobeKeySetting.openKeyboardSettings() }
                            }
                        }
                    }
                }
                Step(number: state.trigger == .globe ? 4 : 3, done: state.accessibilityGranted, title: "Allow pasting into other apps") {
                    if !state.accessibilityGranted {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Turn on “inlaut” under Accessibility.")
                                .font(.callout).foregroundStyle(.secondary)
                            Button("Open Accessibility Settings …") { state.permissions.requestAccessibility() }
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.inlautSurface, in: .rect(cornerRadius: 18))

            if (state.activeEngine != nil && state.microphoneGranted) || state.dictation.isTrial {
                HStack {
                    if state.dictation.isTrial && state.status == .recording {
                        Button("Stop Test") { state.dictation.stop(state) }
                    } else {
                        Button("Try Dictation") { state.dictation.start(state, trial: true) }
                            .disabled(state.isDictating)
                    }
                    Text(state.dictation.trialText.isEmpty ? String(localized: "Your test appears here only.") : state.dictation.trialText)
                        .lineLimit(3).textSelection(.enabled)
                }
            }
            HStack {
                Group {
                    if state.trigger == .globe {
                        Text("Dictate: **hold 🌐** · double-tap for hands-free")
                    } else if state.mode == .hold {
                        Text("Dictate: hold **\(state.shortcut.display)**")
                    } else {
                        Text("Dictate: press **\(state.shortcut.display)**")
                    }
                }
                    .font(.callout)
                    .foregroundStyle(Color.inlautMuted)
                Spacer()
                Button("Done", action: done)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!ready || state.isDictating)
            }
        }
        .padding(28)
        .frame(width: 560)
        .background(Color.inlautPaper)
        .tint(.inlautAccent)
        // Permissions are granted in System Settings; pick that up on return.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
        .onAppear { refresh() }
    }

    private func refresh() {
        state.permissions.refresh()
        conflicts = GlobeKeySetting.conflicts
    }
}

private struct Step<Content: View>: View {
    let number: Int
    let done: Bool
    let title: LocalizedStringKey
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(done ? Color.inlautAccent : Color.inlautPaper)
                if done {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color.inlautOnAccent)
                } else {
                    Text("\(number)").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.inlautMuted)
                }
            }
            .frame(width: 26, height: 26)
            .accessibilityLabel(done ? Text("Completed") : Text("Step \(number)"))
            VStack(alignment: .leading, spacing: 6) {
                Text(title).fontWeight(.semibold).foregroundStyle(Color.inlautInk)
                content
            }
            .padding(.top, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Download progress, retry and size, shared by setup and settings.
struct ModelStatusView: View {
    let state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            current
            ForEach(state.models.otherInstalledModels) { model in
                Text("Also stored: \(model.name), \(Self.size(of: model))")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let pending = state.models.modelSwitch {
                ModelSwitchView(state: state, pending: pending)
            }
        }
    }

    @ViewBuilder private var current: some View {
        let name = state.models.model.name
        let size = Self.size(of: state.models.model)
        switch state.models.modelState {
        case .missing:
            HStack {
                Text("\(name), \(size) one-time download").font(.callout).foregroundStyle(.secondary)
                Button("Download") { state.models.startDownload() }
            }
        case .downloading(let fraction):
            VStack(alignment: .leading, spacing: 8) {
                ProgressView(value: fraction).frame(maxWidth: 240)
                    .accessibilityLabel("Downloading speech model")
                HStack(spacing: 12) {
                    Text("\(Int(fraction * 100)) % of \(size)").font(.callout).monospacedDigit()
                        .foregroundStyle(.secondary)
                    Button("Cancel") { state.models.cancelDownload() }.controlSize(.small)
                }
            }
        case .loading:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Loading \(name) …").font(.callout).foregroundStyle(.secondary)
            }
        case .installed:
            HStack {
                Text("\(name), \(size) on this Mac.").font(.callout).foregroundStyle(.secondary)
                if state.models.engineChoice == .parakeet {
                    Button("Activate") { state.models.startDownload() }
                }
            }
        case .ready:
            Text("\(name) is ready, \(size) on this Mac.").font(.callout).foregroundStyle(.secondary)
        case .failed(let message):
            VStack(alignment: .leading, spacing: 4) {
                Text(message).font(.callout).foregroundStyle(.red)
                Button("Try Again") { state.models.startDownload() }
            }
        }
    }

    static func size(of model: SpeechModel) -> String {
        ByteCountFormatter.string(fromByteCount: model.totalBytes, countStyle: .file)
    }
}

/// The model on its way in; the current one keeps working meanwhile.
private struct ModelSwitchView: View {
    let state: AppState
    let pending: ModelSwitch

    var body: some View {
        let name = pending.model.name
        let size = ModelStatusView.size(of: pending.model)
        switch pending.phase {
        case .downloading(let fraction):
            VStack(alignment: .leading, spacing: 8) {
                Text("Switching to \(name). Until then you keep dictating with \(state.models.model.name).")
                    .font(.callout).foregroundStyle(.secondary)
                ProgressView(value: fraction).frame(maxWidth: 240)
                    .accessibilityLabel("Downloading \(name)")
                HStack(spacing: 12) {
                    Text("\(Int(fraction * 100)) % of \(size)").font(.callout).monospacedDigit()
                        .foregroundStyle(.secondary)
                    Button("Cancel") { state.models.cancelModelSwitch() }.controlSize(.small)
                }
            }
        case .loading:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Loading \(name) …").font(.callout).foregroundStyle(.secondary)
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 4) {
                Text("Switching to \(name) failed: \(message)").font(.callout).foregroundStyle(.red)
                HStack {
                    Button("Try Again") { state.models.retryModelSwitch() }
                    Button("Cancel") { state.models.cancelModelSwitch() }
                }
            }
        }
    }
}
