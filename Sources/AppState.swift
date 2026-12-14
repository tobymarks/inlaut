import AppKit
import AVFoundation
import Observation
import os
import ServiceManagement

enum Mode: String, CaseIterable, Identifiable {
    case hold, toggle
    var id: String { rawValue }
    var label: String { self == .hold ? String(localized: "Hold to talk") : String(localized: "Press to start/stop") }
}

enum Trigger: String, CaseIterable, Identifiable {
    case globe, shortcut
    var id: String { rawValue }
    var label: String { self == .globe ? String(localized: "🌐 key (fn)") : String(localized: "Key combination") }
}

enum EngineChoice: String, CaseIterable, Identifiable {
    case parakeet, apple
    var id: String { rawValue }
    var label: String {
        switch self {
        case .parakeet: String(localized: "Parakeet – best quality")
        case .apple: String(localized: "Apple – low memory use")
        }
    }
}

/// What the user dictates in. Drives the Parakeet model, Apple's locale,
/// the voice commands and (with #3) the interface language.
enum DictationLanguage: String, CaseIterable, Identifiable {
    case german, english, bilingual
    var id: String { rawValue }

    var label: String {
        switch self {
        case .german: "Deutsch"
        case .english: "English"
        case .bilingual: "Deutsch + English"
        }
    }

    var spoken: Set<SpokenLanguage> {
        switch self {
        case .german: [.german]
        case .english: [.english]
        case .bilingual: [.german, .english]
        }
    }

    /// Parakeet Ultra was the most accurate on German, English and mixed
    /// takes alike (#5), so every language uses it and switching costs nothing.
    var model: SpeechModel { .ultra }

    /// Apple's recogniser takes one locale; mixed speech is mostly German.
    var appleLocale: Locale { Locale(identifier: self == .english ? "en-US" : "de-DE") }

    var commandHelp: String {
        switch self {
        case .german: String(localized: "“neue Zeile” and “neuer Absatz” become line breaks.")
        case .english: String(localized: "“new line” and “new paragraph” become line breaks.")
        case .bilingual: String(localized: "“neue Zeile”, “neuer Absatz”, “new line” and “new paragraph” become line breaks.")
        }
    }

    /// The interface follows German or English; bilingual keeps whatever the
    /// interface currently is.
    var interfaceLanguage: String? {
        switch self {
        case .german: "de"
        case .english: "en"
        case .bilingual: nil
        }
    }

    /// First launch follows the macOS language.
    static var system: DictationLanguage {
        Locale.preferredLanguages.first?.hasPrefix("de") == true ? .german : .english
    }
}

enum ModelState: Equatable {
    case missing
    case installed
    case downloading(Double)
    case loading
    case ready
    case failed(String)
}

/// A different model on its way in. The current one keeps dictating until
/// the new one is downloaded, verified and loaded.
struct ModelSwitch: Equatable {
    enum Phase: Equatable {
        case downloading(Double)
        case loading
        case failed(String)
    }

    let model: SpeechModel
    var phase: Phase
}

enum Status: Equatable {
    case preparing(String)
    case ready
    case recording
    case transcribing
    case failed(String)

    var label: String {
        switch self {
        case .preparing(let s): s
        case .ready: String(localized: "Ready")
        case .recording: String(localized: "Listening …")
        case .transcribing: String(localized: "Transcribing …")
        case .failed(let s): s
        }
    }

    /// Brand template with distinct, monochrome status badges (scripts/sync-brand.py).
    var menuBarImage: String {
        switch self {
        case .preparing: "menubar-preparing"
        case .ready: "menubar-ready"
        case .recording: "menubar-recording"
        case .transcribing: "menubar-transcribing"
        case .failed: "menubar-failed"
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .preparing: String(localized: "inlaut: preparing")
        case .ready: String(localized: "inlaut: ready")
        case .recording: String(localized: "inlaut: recording")
        case .transcribing: String(localized: "inlaut: transcribing")
        case .failed: String(localized: "inlaut: unavailable")
        }
    }
}

@MainActor
@Observable
final class AppState {
    var status: Status = .preparing(String(localized: "Starting …")) {
        didSet { updater.isBusy = isDictating || isTranscribingFile }
    }
    /// macOS only picks up a new interface language at launch.
    private(set) var interfaceRestartNeeded = false
    var lastText = ""
    /// A recording is being transcribed in the transcript window.
    var isTranscribingFile = false {
        didSet { updater.isBusy = isDictating || isTranscribingFile }
    }
    let permissions = PermissionController()
    var accessibilityGranted: Bool { permissions.accessibilityGranted }
    var microphoneGranted: Bool { permissions.microphoneGranted }

    var trigger: Trigger {
        didSet {
            UserDefaults.standard.set(trigger.rawValue, forKey: "trigger")
            applyTrigger()
        }
    }
    var shortcut: Shortcut {
        didSet { settings.save(shortcut, "shortcut"); applyTrigger() }
    }
    var mode: Mode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "mode") }
    }
    var language: DictationLanguage {
        didSet {
            guard language != oldValue else { return }
            UserDefaults.standard.set(language.rawValue, forKey: "language")
            applyLanguage(previous: oldValue)
        }
    }
    let models: ModelController
    var activeEngine: TranscriptionEngine? { models.activeEngine }
    var recordingEngine: TranscriptionEngine? { models.recordingEngine }
    let settings = SettingsStore()
    var indicatorPosition: IndicatorPosition {
        didSet {
            UserDefaults.standard.set(indicatorPosition.rawValue, forKey: "indicatorPosition")
            indicator.position = indicatorPosition
        }
    }
    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do { newValue ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() }
            catch { log.error("launch at login: \(error.localizedDescription)") }
        }
    }

    let updater = AppUpdater()
    private let hotKey = HotKey()
    private let globeKey = GlobeKeyTrigger()
    let indicator = RecordingIndicator()
    private let setupWindow = SetupWindow()
    private let transcriptWindow = TranscriptWindow()
    private let log = Logger(subsystem: "de.tobymarks.inlaut", category: "app")
    let dictation = DictationController()

    init() {
        let defaults = UserDefaults.standard
        trigger = Trigger(rawValue: defaults.string(forKey: "trigger") ?? "") ?? .shortcut
        shortcut = defaults.data(forKey: "shortcut").flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) } ?? .default
        mode = Mode(rawValue: defaults.string(forKey: "mode") ?? "") ?? .hold
        // Installs from before the language setting dictated German.
        let legacy = ModelStore.hasLegacy()
        let existing = defaults.object(forKey: "engine") != nil || legacy
        let language = DictationLanguage(rawValue: defaults.string(forKey: "language") ?? "")
            ?? (existing ? .german : .system)
        self.language = language
        models = ModelController(language: language, legacy: legacy)
        indicatorPosition = IndicatorPosition(rawValue: defaults.string(forKey: "indicatorPosition") ?? "") ?? .bottomCenter
        indicator.position = indicatorPosition

        hotKey.onPress = { [weak self] in self?.hotKeyPressed() }
        hotKey.onRelease = { [weak self] in self?.hotKeyReleased() }
        globeKey.onStart = { [weak self] in self?.globeStart() }
        globeKey.onStop = { [weak self] in self?.globeStop() }
        globeKey.onCancel = { [weak self] in self?.discardRecording() }
        applyTrigger()

        models.updateStatus = { [weak self] in self?.updateStatus() }
        models.showSetup = { [weak self] in self?.showSetup() }
        Task { start() }
        #if DEBUG
        SettingsSnapshot.renderIfRequested(state: self)
        TranscriptProbe.runIfRequested(state: self)
        #endif
    }

    private func start() {
        status = .preparing(String(localized: "Loading speech recognition …"))
        models.start(language: language)
    }

    private func applyLanguage(previous: DictationLanguage) {
        if let code = language.interfaceLanguage {
            // The per-app language, the same one System Settings sets.
            UserDefaults.standard.set([code], forKey: "AppleLanguages")
            interfaceRestartNeeded = Bundle.main.preferredLocalizations.first != code
        }
        models.changeLanguage(to: language, previous: previous)
        updateStatus()
    }

    /// Ready whenever some engine can take a dictation; only the menu shows
    /// that Parakeet is still on its way.
    func updateStatus() {
        switch status {
        case .recording, .transcribing: return
        default: break
        }
        if activeEngine != nil {
            status = .ready
        } else if models.engineChoice == .apple, let appleError = models.appleError {
            status = .failed(appleError)
        } else if models.engineChoice == .parakeet, case .failed(let message) = models.modelState {
            status = .failed(message)
        } else {
            status = .preparing(String(localized: "Loading speech recognition …"))
        }
    }

    func showSetup() {
        permissions.refresh()
        setupWindow.show(state: self)
    }

    /// Only the chosen trigger is active; the other one is fully switched off.
    private func applyTrigger() {
        switch trigger {
        case .shortcut:
            globeKey.stop()
            if !hotKey.register(shortcut) {
                log.error("shortcut not registered")
                fail(String(localized: "macOS did not accept this shortcut – choose another one in Settings."))
            }
        case .globe:
            hotKey.unregister()
            globeKey.start()
        }
    }

    /// While the settings field records a new shortcut, the old one must not fire.
    func suspendHotKey(_ suspended: Bool) {
        if suspended { hotKey.unregister() } else { applyTrigger() }
    }

    func relaunch() {
        guard !isDictating, !isTranscribingFile else { return }
        // A fresh instance once this one has quit; `open` would otherwise
        // just reactivate the running app.
        let script = "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.1; done; open \"$0\""
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, Bundle.main.bundlePath]
        do {
            try process.run()
            NSApp.terminate(nil)
        } catch {
            log.error("relaunch failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Recordings

    func showTranscriptWindow() {
        transcriptWindow.show(state: self)
    }

    func chooseFileToTranscribe() {
        showTranscriptWindow()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = TranscriptView.fileTypes
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        transcriptWindow.transcript.start(url, state: self)
    }

    /// The text settings as they are now.
    var textPipeline: TextPipeline {
        TextPipeline(languages: language.spoken, voiceCommands: settings.voiceCommands, swissSpelling: settings.swissSpelling,
                     tidy: settings.tidyDictations, corrections: settings.resolveCorrections,
                     replacements: settings.replacements, compiled: settings.compiled, snippets: settings.snippets)
    }

    func exportTextRules() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "inlaut-replacements-snippets.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try TextRulesFile(replacements: settings.replacements, snippets: settings.snippets).data.write(to: url, options: .atomic)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    func importTextRules() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(TextRulesFile.self, from: data) else {
            let alert = NSAlert()
            alert.messageText = String(localized: "This file contains no replacements or snippets.")
            alert.informativeText = String(localized: "Choose a file that inlaut exported.")
            alert.runModal()
            return
        }
        file.merge(into: &settings.replacements, &settings.snippets)
    }

    func copyLastText() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lastText, forType: .string)
    }

    // MARK: - Dictation flow

    var isDictating: Bool { status == .recording || status == .transcribing }

    private func hotKeyPressed() {
        switch (mode, status) {
        case (.toggle, .recording): dictation.stop(self)
        // While preparing, the indicator says that recognition is still
        // loading instead of the key press doing nothing at all.
        case (_, .ready), (_, .failed), (_, .preparing): dictation.start(self, trial: setupWindow.isKey)
        default: break
        }
    }

    private func hotKeyReleased() {
        if mode == .hold, status == .recording { dictation.stop(self) }
    }

    private func globeStart() {
        switch status {
        case .ready, .failed, .preparing: dictation.start(self, trial: setupWindow.isKey)
        default: break
        }
    }

    private func globeStop() {
        if status == .recording { dictation.stop(self) }
    }

    /// fn turned out to be part of fn+key: drop the take without a sound.
    private func discardRecording() {
        cancelDictation()
    }

    func cancelDictation() { dictation.cancel(self) }
    func endHandsFree() { globeKey.endHandsFree() }
    func clearLastText() { lastText = "" }

    func fail(_ message: String) {
        status = .failed(message)
        indicator.showMessage(message)
    }
}
