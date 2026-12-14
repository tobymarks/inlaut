import AppKit
import SwiftUI

@main
struct InlautApp: App {
    @State private var state = AppState()

    var body: some Scene {
        MenuBarExtra {
            MenuContent(state: state)
        } label: {
            Image(state.status.menuBarImage)
                .renderingMode(.template)
                .accessibilityLabel(state.status.accessibilityLabel)
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView(state: state)
        }
    }
}

private struct MenuContent: View {
    @Bindable var state: AppState
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        status
        Divider()

        if state.isDictating {
            Button("Discard Dictation", systemImage: "xmark.circle") { state.cancelDictation() }
        }
        if !state.lastText.isEmpty {
            Button("Copy Last Dictation", systemImage: "doc.on.doc") { state.copyLastText() }
            Button("Forget Last Dictation", systemImage: "trash") { state.clearLastText() }
        }
        Button("Transcribe File …", systemImage: "waveform") { state.chooseFileToTranscribe() }

        Divider()
        Picker(selection: $state.language) {
            ForEach(DictationLanguage.allCases) { Text($0.label).tag($0) }
        } label: {
            Label("Language", systemImage: "globe")
        }
        .pickerStyle(.menu)
        if state.trigger == .shortcut {
            Picker(selection: $state.mode) {
                ForEach(Mode.allCases) { Text($0.label).tag($0) }
            } label: {
                Label("Mode", systemImage: "keyboard")
            }
            .pickerStyle(.menu)
        }
        Button("Settings …", systemImage: "gearshape") {
            NSApp.activate()
            openSettings()
        }
        .keyboardShortcut(",")
        CheckForUpdatesButton(updater: state.updater)

        Divider()
        Button("Quit", systemImage: "power") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
            .onAppear { state.permissions.refresh() }
    }

    @ViewBuilder private var status: some View {
        if let engine = state.activeEngine, state.status == .ready {
            Text(verbatim: "\(state.status.label) · \(engine.name)")
        } else {
            Text(state.status.label)
        }
        if state.trigger == .globe {
            Text("Hold 🌐 or double-tap")
        } else if state.mode == .hold {
            Text("Hold \(state.shortcut.display)")
        } else {
            Text("Press \(state.shortcut.display) to start or stop")
        }
        if !state.accessibilityGranted || !state.microphoneGranted {
            Button("Set Up Permissions …", systemImage: "lock.shield") { state.showSetup() }
        }
        switch state.models.modelState {
        case .downloading(let fraction):
            Text("Downloading \(state.models.model.name): \(Int(fraction * 100)) %")
        case .missing, .failed:
            if state.models.engineChoice == .parakeet {
                Button("Download Parakeet Model …", systemImage: "arrow.down.circle") { state.showSetup() }
            }
        default:
            EmptyView()
        }
        if let pending = state.models.modelSwitch, case .loading = pending.phase {
            Text("Loading \(pending.model.name) …")
        }
        if let pending = state.models.modelSwitch, case .downloading(let fraction) = pending.phase {
            Text("Switching to \(pending.model.name): \(Int(fraction * 100)) %")
        }
    }
}
