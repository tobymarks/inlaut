import Foundation
import Observation
import Speech
import os

@MainActor @Observable
final class ModelController {
    private let log = Logger(subsystem: "de.tobymarks.inlaut", category: "models")
    var updateStatus: () -> Void = {}
    var showSetup: () -> Void = {}
    /// The Parakeet model in use (or being set up for first use).
    private(set) var model: SpeechModel
    private(set) var modelState: ModelState
    private(set) var modelSwitch: ModelSwitch?
    var engineChoice: EngineChoice {
        didSet {
            UserDefaults.standard.set(engineChoice.rawValue, forKey: "engine")
            configureEngine()
        }
    }
    /// Keeps every downloaded model on disk, so switching back only loads
    /// (~2 s) instead of downloading again. Only the active one is in memory.
    var keepModels: Bool {
        didSet {
            UserDefaults.standard.set(keepModels, forKey: "keepModels")
            if !keepModels, modelSwitch == nil { ModelStore.removeAll(except: model) }
        }
    }
    /// The engine dictation actually uses: Parakeet once it is loaded, or
    /// while it reloads after a switch (~0.2 s, a take waits for it); Apple while
    /// the model still downloads or is compiled for the Neural Engine the
    /// first time (or when chosen), so dictating works from the first minute.
    var activeEngine: TranscriptionEngine? {
        if engineChoice == .parakeet, parakeet.isLoaded || (parakeet.isLoading && parakeetWasLoaded) {
            return parakeet
        }
        return appleReady ? apple : nil
    }
    /// A recording can wait for a loading Parakeet; it never starts with
    /// Apple the way a dictation does in the first minute.
    var recordingEngine: TranscriptionEngine? {
        engineChoice == .parakeet && (parakeet.isLoaded || parakeet.isLoading) ? parakeet : activeEngine
    }
    /// Set after the first load in this run; later loads are quick.
    private var parakeetWasLoaded = false
    /// Updating from the ONNX models: fetch Ultra without the setup window.
    private var quietSetup = false

    private var apple: AppleSpeechEngine
    private var parakeet: ParakeetEngine
    private var appleReady = false
    private(set) var appleError: String?
    private var applePreparation: Task<Void, Never>?
    private var parakeetPreparation: Task<Void, Never>?
    private var download: Task<Void, Never>?
    private var switchTask: Task<Void, Never>?

    init(language: DictationLanguage, legacy: Bool) {
        let defaults = UserDefaults.standard
        engineChoice = EngineChoice(rawValue: defaults.string(forKey: "engine") ?? "") ?? .parakeet
        apple = AppleSpeechEngine(locale: language.appleLocale)
        let model = SpeechModel.with(id: defaults.string(forKey: "model") ?? "") ?? language.model
        self.model = model
        parakeet = ParakeetEngine(model: model)
        // Also clears what an interrupted switch left behind.
        let keepModels = defaults.bool(forKey: "keepModels")
        self.keepModels = keepModels
        if !keepModels { ModelStore.removeAll(except: model) }
        // The ONNX models of 0.1–0.2 cannot run any more; Ultra replaces them.
        ModelStore.removeLegacy()
        quietSetup = legacy
        modelState = model.isInstalled ? .installed : .missing
    }

    func warmUp(_ engine: TranscriptionEngine) {
        if engine === parakeet { parakeet.warmUp() }
    }

    func start(language: DictationLanguage) {
        configureEngine()
        if language.model != model { selectModel(language.model) }
    }

    func changeLanguage(to language: DictationLanguage, previous: DictationLanguage) {
        selectModel(language.model)
        if language.appleLocale != previous.appleLocale {
            let released = previous.appleLocale
            applePreparation?.cancel()
            applePreparation = nil
            apple = AppleSpeechEngine(locale: language.appleLocale)
            appleReady = false
            appleError = nil
            // Our reservation only; the system keeps assets other apps use.
            Task { _ = await AssetInventory.release(reservedLocale: released) }
            if engineChoice == .apple || download != nil { prepareApple() }
            else if case .failed = modelState { prepareApple() }
        }
    }

    private func configureEngine() {
        if engineChoice == .apple {
            download?.cancel()
            parakeet.unload()
            if download == nil, parakeetPreparation == nil {
                modelState = model.isInstalled ? .installed : .missing
            }
            prepareApple()
        } else if parakeet.isLoaded {
            modelState = .ready
        } else if model.isInstalled {
            loadParakeet()
        } else if download == nil {
            if !quietSetup { showSetup() }
            startDownload()
        }
        updateStatus()
    }

    func prepareApple() {
        guard !appleReady, applePreparation == nil else { return }
        let engine = apple
        appleError = nil
        applePreparation = Task {
            var failure: Error?
            do { try await engine.prepare() } catch { failure = error }
            // A language change replaced the engine meanwhile.
            guard engine === apple else { return }
            applePreparation = nil
            if let failure {
                appleError = failure.localizedDescription
                log.error("apple prepare failed: \(failure.localizedDescription)")
            } else {
                appleReady = true
            }
            updateStatus()
        }
    }

    private func loadParakeet() {
        guard engineChoice == .parakeet, parakeetPreparation == nil, !parakeet.isLoaded else { return }
        let engine = parakeet
        // Synchronously, so a take started right after this records against the load.
        try? engine.startLoading()
        modelState = .loading
        updateStatus()
        parakeetPreparation = Task {
            let started = Date()
            var failure: Error?
            do { try await engine.prepare() } catch { failure = error }
            parakeetPreparation = nil
            // A model switch replaced the engine meanwhile: start over with the new one.
            guard engine === parakeet else {
                engine.unload()
                configureEngine()
                return
            }
            if let failure {
                log.error("parakeet load failed: \(failure.localizedDescription)")
                modelState = .failed(failure.localizedDescription)
                prepareApple()
            } else if engineChoice == .parakeet {
                modelState = .ready
                parakeetWasLoaded = true
                log.notice("parakeet loaded in \(Date().timeIntervalSince(started), format: .fixed(precision: 1))s")
            } else {
                parakeet.unload()
                modelState = .installed
            }
            updateStatus()
        }
    }

    func startDownload() {
        guard download == nil, parakeetPreparation == nil, !parakeet.isLoaded else { return }
        prepareApple()
        modelState = .downloading(0)
        updateStatus()
        download = Task {
            defer { download = nil }
            do {
                try await model.install { fraction in
                    guard self.download != nil else { return }
                    if case .downloading = self.modelState { self.modelState = .downloading(fraction) }
                }
                try Task.checkCancellation()
                modelState = .installed
                loadParakeet()
            } catch is CancellationError {
                modelState = model.isInstalled ? .installed : .missing
            } catch {
                log.error("model download failed: \(error.localizedDescription)")
                modelState = Task.isCancelled
                    ? (model.isInstalled ? .installed : .missing) : .failed(error.localizedDescription)
            }
            updateStatus()
        }
    }

    func cancelDownload() {
        download?.cancel()
    }

    // MARK: - Switching models

    private func selectModel(_ new: SpeechModel) {
        if new == model {
            cancelModelSwitch()
            return
        }
        if modelSwitch?.model == new, switchTask != nil { return }
        cancelModelSwitch()
        if parakeet.isLoaded || model.isInstalled {
            startModelSwitch(to: new)
        } else {
            replaceModel(with: new)
        }
    }

    /// Other models kept on disk next to the active one.
    var otherInstalledModels: [SpeechModel] {
        SpeechModel.catalogue.filter { $0 != model && $0.isInstalled }
    }

    func retryModelSwitch() {
        guard let pending = modelSwitch, switchTask == nil else { return }
        startModelSwitch(to: pending.model)
    }

    /// Stops the switch and removes what it downloaded; the current model stays.
    func cancelModelSwitch() {
        guard let pending = modelSwitch else { return }
        let task = switchTask
        task?.cancel()
        switchTask = nil
        modelSwitch = nil
        Task {
            await task?.value
            if !keepModels, pending.model != model, modelSwitch?.model != pending.model { pending.model.delete() }
        }
    }

    /// Downloads and loads the new model next to the current one, which keeps
    /// dictating. Only when the new one works is the old one deleted, so a
    /// failed or cancelled switch changes nothing.
    private func startModelSwitch(to new: SpeechModel) {
        modelSwitch = ModelSwitch(model: new, phase: .downloading(0))
        switchTask = Task {
            do {
                try await new.install { fraction in
                    guard self.modelSwitch?.model == new, case .downloading = self.modelSwitch?.phase else { return }
                    self.modelSwitch?.phase = .downloading(fraction)
                }
                try Task.checkCancellation()
                var engine: ParakeetEngine?
                if engineChoice == .parakeet {
                    modelSwitch?.phase = .loading
                    let loading = ParakeetEngine(model: new)
                    try await loading.prepare()
                    try Task.checkCancellation()
                    engine = loading
                }
                commitModel(new, engine: engine)
            } catch {
                // A cancelled switch was already cleared by cancelModelSwitch.
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                log.error("model switch failed: \(error.localizedDescription)")
                switchTask = nil
                modelSwitch?.phase = .failed(error.localizedDescription)
            }
        }
    }

    private func commitModel(_ new: SpeechModel, engine: ParakeetEngine?) {
        // An active take keeps its own recognizer until it finishes.
        parakeet.unload()
        parakeet = engine ?? ParakeetEngine(model: new)
        model = new
        UserDefaults.standard.set(new.id, forKey: "model")
        switchTask = nil
        modelSwitch = nil
        if !keepModels { ModelStore.removeAll(except: new) }
        log.notice("switched model")
        modelState = parakeet.isLoaded ? .ready : .installed
        if parakeet.isLoaded { parakeetWasLoaded = true }
        // A load still running for the old engine restarts with the new one.
        if parakeetPreparation == nil { configureEngine() }
        updateStatus()
    }

    /// Nothing usable to keep (first download not finished): swap right away.
    private func replaceModel(with new: SpeechModel) {
        let old = model
        let previous = download
        previous?.cancel()
        parakeet = ParakeetEngine(model: new)
        model = new
        UserDefaults.standard.set(new.id, forKey: "model")
        modelState = new.isInstalled ? .installed : .missing
        Task {
            await previous?.value
            if !keepModels, model != old { old.delete() }
            modelState = model.isInstalled ? .installed : .missing
            // Straight on with the download, without reopening the setup window.
            if engineChoice == .parakeet, !model.isInstalled { startDownload() } else { configureEngine() }
        }
    }

}
