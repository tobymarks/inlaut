import AppKit
import Observation
import os

@MainActor @Observable
final class DictationController {
    private let recorder = Recorder()
    private(set) var isTrial = false
    var trialText = ""
    private var session: TranscriptionSession?
    private var transcription: Task<Void, Never>?
    private var dictationID: UUID?
    private var pasteTarget: TextInserter.Target?
    /// The app in front when the take started; its rules apply (#17).
    private var dictationApp: String?
    private let log = Logger(subsystem: "de.tobymarks.inlaut", category: "app")

    /// Shorter takes are treated as an accidental tap and dropped.
    private let minimumSeconds: TimeInterval = 0.3
    /// A dictation left running (hands-free, or a key that stuck) ends here
    /// by itself: the audio is held in memory, about 230 MB per hour.
    private let maximumTake: Duration = {
        #if DEBUG
        // End-to-end tests: `-takeLimitSeconds 4`.
        let seconds = UserDefaults.standard.double(forKey: "takeLimitSeconds")
        if seconds > 0 { return .seconds(seconds) }
        #endif
        return .seconds(30 * 60)
    }()
    private var takeLimit: Task<Void, Never>?

    func cancel(_ app: AppState) {
        guard app.isDictating else { return }
        takeLimit?.cancel()
        takeLimit = nil
        isTrial = false
        let cancelledSession = session
        dictationID = nil
        transcription?.cancel()
        transcription = nil
        self.session = nil
        pasteTarget = nil
        _ = recorder.stop()
        Task { await cancelledSession?.cancel() }
        app.indicator.hide()
        app.status = .ready
        app.updateStatus()
    }

    func start(_ app: AppState, trial: Bool = false) {
        guard !app.isDictating else { return }
        guard let engine = app.activeEngine else {
            log.notice("dictation not started: recognition still loading")
            app.fail(String(localized: "Speech recognition is still loading …"))
            return
        }
        isTrial = trial
        if trial { trialText = "" }
        do {
            pasteTarget = trial ? nil : TextInserter.captureTarget()
            dictationApp = trial ? nil : NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            let device = Microphones.resolve(app.settings.microphone)
            self.session = try ManagedSession.start(engine: engine) { try recorder.start(into: $0, device: device) }
            let id = UUID()
            dictationID = id
            app.status = .recording
            takeLimit?.cancel()
            takeLimit = Task {
                try? await Task.sleep(for: maximumTake)
                guard !Task.isCancelled, dictationID == id, app.status == .recording else { return }
                log.notice("take ended at the time limit")
                app.endHandsFree()
                stop(app)
            }
            // Both models get ready while the user is still speaking.
            app.models.warmUp(engine)
            if app.settings.tidyDictations, app.settings.resolveCorrections { CorrectionJudge.prewarm() }
            app.indicator.showRecording { [recorder] in recorder.level }
            // Not delayed until audio arrives: AirPods only start delivering once a
            // sound plays, so waiting for the first signal waited forever.
            if app.settings.playSounds { NSSound(named: "Tink")?.play() }
        } catch {
            let failedSession = session
            session = nil
            pasteTarget = nil
            _ = recorder.stop()
            Task { await failedSession?.cancel() }
            log.error("start failed: \(error.localizedDescription)")
            isTrial = false
            app.fail(error.localizedDescription)
        }
    }

    func stop(_ app: AppState) {
        guard let session, let id = dictationID, app.status == .recording else { return }
        takeLimit?.cancel()
        takeLimit = nil
        let trial = isTrial
        let target = pasteTarget
        var pipeline = app.textPipeline
        pipeline.appRule = app.settings.appRules.rule(for: dictationApp)
        app.status = .transcribing
        app.indicator.showTranscribing()

        transcription = Task {
            defer {
                if dictationID == id {
                    self.session = nil
                    transcription = nil
                    dictationID = nil
                    pasteTarget = nil
                    isTrial = false
                }
            }
            do {
                try await Task.sleep(for: recorder.trailingAudio)
                guard dictationID == id else { return }
                let take = recorder.stop()
                log.notice("mic start: engine \(take.startup.engineMs) ms, first buffer \(take.startup.firstBufferMs) ms, first signal \(take.startup.firstSignalMs) ms, bluetooth \(take.startup.bluetooth)")
                // Play after closing the microphone, not into the trailing audio.
                if app.settings.playSounds { NSSound(named: "Pop")?.play() }
                if take.seconds < minimumSeconds {
                    await session.cancel()
                    guard dictationID == id else { return }
                    app.status = .ready
                    app.updateStatus()
                    app.indicator.hide()
                    return
                }
                if take.peak == 0 { throw EngineError("Only silence – is microphone access missing?") }
                let started = Date()
                let raw = try await session.finish()
                try Task.checkCancellation()
                guard dictationID == id else { return }
                // Length and timing only — the dictated text is never logged.
                log.notice("\(take.seconds, format: .fixed(precision: 1))s audio → \(raw.count) chars in \(Date().timeIntervalSince(started), format: .fixed(precision: 2))s")
                let text = await pipeline.dictation(raw) { await CorrectionJudge.confirm($0) }
                guard dictationID == id else { return }
                guard !text.isEmpty else {
                    app.status = .ready
                    app.indicator.showMessage(String(localized: "Nothing recognized"))
                    return
                }
                // Hide before pasting so the panel never sits over the target.
                app.indicator.hide()
                if trial {
                    trialText = text
                    app.status = .ready
                    app.updateStatus()
                    return
                }
                app.lastText = text
                #if DEBUG
                // End-to-end tests: `-dictationOutput /out.txt` gets the text
                // instead of the frontmost app, so a test needs no focus.
                if let path = UserDefaults.standard.string(forKey: "dictationOutput") {
                    try text.write(toFile: path, atomically: true, encoding: .utf8)
                    app.status = .ready
                    app.updateStatus()
                    return
                }
                #endif
                let result = try await TextInserter.insert(text, target: target)
                guard dictationID == id else { return }
                app.permissions.refresh()
                switch result {
                case .inserted:
                    app.status = .ready
                    app.updateStatus()
                case .copied(let message):
                    app.fail(message)
                    if !app.accessibilityGranted { app.permissions.requestAccessibility() }
                }
            } catch {
                guard dictationID == id else { return }
                _ = recorder.stop()
                await session.cancel()
                guard dictationID == id else { return }
                log.error("transcribe failed: \(error.localizedDescription)")
                app.fail(error.localizedDescription)
            }
        }
    }
}
