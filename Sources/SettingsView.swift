import AppKit
import SwiftUI

struct SettingsView: View {
    @Bindable var state: AppState

    private static let allModelsSize = ByteCountFormatter.string(
        fromByteCount: SpeechModel.catalogue.reduce(0) { $0 + $1.totalBytes }, countStyle: .file)

    private enum Page { case general, language, dictionary, about }
    @State private var page = Page.general

    var body: some View {
        VStack(spacing: 0) {
            Picker("Settings", selection: $page) {
                Text("General").tag(Page.general)
                Text("Language").tag(Page.language)
                Text("Dictionary").tag(Page.dictionary)
                Text("About inlaut").tag(Page.about)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .padding(20)
            Form {
                switch page {
                case .general: general
                case .language: language
                case .dictionary: dictionary
                case .about: about
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
        .background(Color.inlautPaper)
        .tint(.inlautAccent)
        .frame(width: 560, height: 640)
        .onAppear { state.permissions.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            state.permissions.refresh()
        }
    }

    @ViewBuilder private var general: some View {
        @Bindable var settings = state.settings
        Section("Trigger") {
            Picker("Dictate with", selection: $state.trigger) {
                ForEach(Trigger.allCases) { Text($0.label).tag($0) }
            }
            switch state.trigger {
            case .globe:
                GlobeKeyHelp()
            case .shortcut:
                ShortcutRecorder(state: state)
                Picker("Mode", selection: $state.mode) {
                    ForEach(Mode.allCases) { Text($0.label).tag($0) }
                }
            }
        }

        Section("Behavior") {
            Picker("Indicator while dictating", selection: $state.indicatorPosition) {
                ForEach(IndicatorPosition.allCases) { Text($0.label).tag($0) }
            }
            let devices = Microphones.all()
            Picker(selection: $settings.microphone) {
                Text("Automatic").tag(MicrophoneChoice.automatic)
                Text("As set in macOS").tag(MicrophoneChoice.systemDefault)
                Divider()
                ForEach(devices) { Text($0.name).tag(MicrophoneChoice.device(uid: $0.uid)) }
                if case .device(let uid) = state.settings.microphone, !devices.contains(where: { $0.uid == uid }) {
                    Text("Not connected").tag(state.settings.microphone)
                }
            } label: {
                Text("Record with")
                Text("Automatic uses the Mac’s own microphone while a Bluetooth headset is connected. Headsets take over a second to start recording.")
            }
            Toggle("Sounds at start and end", isOn: $settings.playSounds)
            Toggle("Launch at login", isOn: $state.launchAtLogin)
        }
    }

    @ViewBuilder private var language: some View {
        @Bindable var settings = state.settings
        @Bindable var models = state.models
        Section("Speech Recognition") {
            Picker("Language", selection: $state.language) {
                ForEach(DictationLanguage.allCases) { Text($0.label).tag($0) }
            }
            if state.interfaceRestartNeeded {
                HStack {
                    Text("The interface switches language after a restart.")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Restart Now") { state.relaunch() }
                        .disabled(state.isDictating)
                }
            }
            DisclosureGroup("Advanced") {
                Picker("Engine", selection: $models.engineChoice) {
                    ForEach(EngineChoice.allCases) { Text($0.label).tag($0) }
                }
                if state.models.engineChoice == .parakeet {
                    LabeledContent("Model") { ModelStatusView(state: state) }
                    // Only matters once the catalogue offers a second model again.
                    if SpeechModel.catalogue.count > 1 {
                        Toggle(isOn: $models.keepModels) {
                            Text("Keep both models")
                            Text("For anyone who often switches between Deutsch and English: switching from the menu then takes a few seconds instead of a new download. If you mix languages, “Deutsch + English” suits you better. Needs up to \(Self.allModelsSize) on this Mac in total.")
                        }
                    }
                }
            }
        }
        Section {
            Toggle(isOn: $settings.voiceCommands) {
                Text("Lines and paragraphs by voice")
                Text(state.language.commandHelp)
            }
            if state.language.spoken.contains(.german) {
                Toggle(isOn: $settings.swissSpelling) {
                    Text("ss instead of ß")
                    Text("Swiss spelling: Strasse, gross and Grüsse.")
                }
            }
            Toggle(isOn: $settings.tidyDictations) {
                Text("Tidy up dictations")
                Text("Leaves out filler sounds such as “ähm” or “uh” and words you said twice by accident.")
            }
            if state.settings.tidyDictations {
                Toggle(isOn: $settings.resolveCorrections) {
                    Text("Resolve self-corrections (beta)")
                    Text("“On Monday, no, on Tuesday” becomes “on Tuesday”. Apple Intelligence checks each case on this Mac, nothing is sent. Takes about a second when you correct yourself.")
                    if let reason = CorrectionJudge.unavailableReason {
                        Text(reason).foregroundStyle(.orange)
                    }
                }
                .disabled(!CorrectionJudge.isAvailable)
            }
        }
    }

    @ViewBuilder private var dictionary: some View {
        @Bindable var settings = state.settings
        Section {
            ReplacementsField(rules: $settings.replacements)
        } header: {
            Text("Replacements")
        } footer: {
            Text("Fixes what recognition regularly gets wrong – whole words, case-insensitive. A rule can include the word before it: “das Damm → das DAM” leaves a real “Damm” alone.")
                .foregroundStyle(.secondary)
        }

        Section {
            SnippetsField(snippets: $settings.snippets)
            LabeledContent("Replacements and snippets") {
                Button("Import …") { state.importTextRules() }
                Button("Export …") { state.exportTextRules() }
                    .disabled(state.settings.replacements.isEmpty && state.settings.snippets.isEmpty)
            }
        } header: {
            Text("Snippets")
        } footer: {
            Text("Longer texts you need again and again, such as a signature or bank details. Say the phrase on its own and inlaut writes the text.")
                .foregroundStyle(.secondary)
        }

        Section {
            AppRulesField(rules: $settings.appRules)
        } header: {
            Text("Per-App Rules")
        } footer: {
            Text("For apps where a finished sentence is wrong, such as Terminal, a code editor or a chat. Applies to the app in front when you start dictating; snippets stay as written.")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var about: some View {
        LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
        UpdateSettingsView(updater: state.updater)

        Section {
            LabeledContent("Microphone") {
                if state.microphoneGranted {
                    Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(Color.inlautAccent)
                } else {
                    Button("Allow …") { state.permissions.requestMicrophone() }
                }
            }
            LabeledContent("Pasting into other apps") {
                if state.accessibilityGranted {
                    Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(Color.inlautAccent)
                } else {
                    Button("Allow Accessibility …") { state.permissions.requestAccessibility() }
                }
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("Recognition stays on this Mac. The last dictation stays in memory until you replace it, forget it or quit.")
                Text(Self.markdown(String(localized: "Speech recognition: \(state.models.model.credit) · [FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache 2.0)")))
                    .font(.caption)
            }
            .foregroundStyle(.secondary)
        }
    }

    /// Links inside an interpolated credit line are not parsed by Text.
    private static func markdown(_ string: String) -> AttributedString {
        (try? AttributedString(markdown: string)) ?? AttributedString(string)
    }
}

/// How the 🌐 key works, and a warning while macOS still uses it itself.
private struct GlobeKeyHelp: View {
    @State private var conflicts = GlobeKeySetting.conflicts

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("**Hold** to talk, release to paste. **Double-tap** for hands-free dictation, a single tap ends it. 🌐 together with another key keeps working as fn.")
                .font(.callout)
                .foregroundStyle(.secondary)
            if conflicts {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("macOS currently uses the 🌐 key to \(GlobeKeySetting.actionName). Under Keyboard, set “Press 🌐 key to” to **Do Nothing**.")
                            .font(.callout)
                        Button("Open Keyboard Settings …") { GlobeKeySetting.openKeyboardSettings() }
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            conflicts = GlobeKeySetting.conflicts
        }

    }
}

/// Click, then press the new key combination. Esc cancels. A combination
/// macOS itself uses is refused; a commonly taken one gets a hint.
private struct ShortcutRecorder: View {
    let state: AppState
    @State private var recording = false
    @State private var monitor: Any?
    @State private var message: (text: String, refused: Bool)?

    var body: some View {
        LabeledContent("Shortcut") {
            Button(recording ? String(localized: "Press a key combination …") : state.shortcut.display) {
                recording ? stop() : start()
            }
            .monospaced(!recording)
        }
        .onAppear { describe(ShortcutConflicts.check(state.shortcut), refused: false) }
        .onDisappear { stop() }
        if let message {
            Label(message.text, systemImage: message.refused ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(message.refused ? .red : .orange)
        }
    }

    private func start() {
        recording = true
        message = nil
        state.suspendHotKey(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {  // Esc
                stop()
            } else if let shortcut = Shortcut(event: event) {
                let finding = ShortcutConflicts.check(shortcut)
                if case .system = finding {
                    describe(finding, for: shortcut, refused: true)
                } else {
                    state.shortcut = shortcut
                    describe(finding, refused: false)
                }
                stop()
            }
            return nil
        }
    }

    private func describe(_ finding: ShortcutConflicts.Finding?, for shortcut: Shortcut? = nil, refused: Bool) {
        let keys = (shortcut ?? state.shortcut).display
        switch finding {
        case .system(let name):
            message = (refused
                ? String(localized: "macOS already uses \(keys) for \(name). Please choose another combination – or turn off the system shortcut under Keyboard → Keyboard Shortcuts.")
                : String(localized: "macOS also uses \(keys) for \(name) – they may get in each other's way."), refused)
        case .commonApp(let hint):
            message = (hint, false)
        case nil:
            message = nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording { state.suspendHotKey(false) }
        recording = false
    }
}
