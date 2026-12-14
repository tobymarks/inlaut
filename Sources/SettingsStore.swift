import Foundation
import Observation

@MainActor @Observable
final class SettingsStore {
    private(set) var compiled = CompiledReplacements([])
    var playSounds: Bool {
        didSet { UserDefaults.standard.set(playSounds, forKey: "playSounds") }
    }
    var microphone: MicrophoneChoice {
        didSet { UserDefaults.standard.set(microphone.stored, forKey: "microphone") }
    }
    /// "neue Zeile" / "neuer Absatz" become line breaks.
    var voiceCommands: Bool {
        didSet { UserDefaults.standard.set(voiceCommands, forKey: "voiceCommands") }
    }
    /// "Straße" → "Strasse"; on by default where ss is the norm.
    var swissSpelling: Bool {
        didSet { UserDefaults.standard.set(swissSpelling, forKey: "swissSpelling") }
    }
    /// Filler sounds and words said twice are left out.
    var tidyDictations: Bool {
        didSet { UserDefaults.standard.set(tidyDictations, forKey: "tidyDictations") }
    }
    /// "Montag, nein, Dienstag" → "Dienstag", if the Mac's own language model agrees.
    var resolveCorrections: Bool {
        didSet { UserDefaults.standard.set(resolveCorrections, forKey: "resolveCorrections") }
    }
    var replacements: [Replacement] {
        didSet {
            compiled = CompiledReplacements(replacements)
            save(replacements, "replacements")
        }
    }
    var snippets: [Snippet] {
        didSet { save(snippets, "snippets") }
    }
    var appRules: [AppRule] {
        didSet { save(appRules, "appRules") }
    }

    init() {
        let defaults = UserDefaults.standard
        playSounds = defaults.object(forKey: "playSounds") as? Bool ?? true
        microphone = MicrophoneChoice(stored: defaults.string(forKey: "microphone"))
        voiceCommands = defaults.object(forKey: "voiceCommands") as? Bool ?? true
        swissSpelling = defaults.object(forKey: "swissSpelling") as? Bool
            ?? ["CH", "LI"].contains(Locale.current.region?.identifier)
        tidyDictations = defaults.bool(forKey: "tidyDictations")
        resolveCorrections = defaults.bool(forKey: "resolveCorrections")
        replacements = defaults.data(forKey: "replacements")
            .flatMap { try? JSONDecoder().decode([Replacement].self, from: $0) } ?? []
        snippets = defaults.data(forKey: "snippets")
            .flatMap { try? JSONDecoder().decode([Snippet].self, from: $0) } ?? []
        appRules = defaults.data(forKey: "appRules")
            .flatMap { try? JSONDecoder().decode([AppRule].self, from: $0) } ?? []
        compiled = CompiledReplacements(replacements)
    }

    func save(_ value: some Encodable, _ key: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key)
    }
}
