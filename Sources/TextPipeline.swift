import Foundation

/// Everything that happens to recognised text before it is pasted or shown,
/// in one place: the settings go in, the finished text comes out.
struct TextPipeline: Sendable {
    var languages: Set<SpokenLanguage>
    var voiceCommands = true
    /// Swiss spelling: every ß becomes ss.
    var swissSpelling = false
    /// Filler sounds and words said twice go.
    var tidy = false
    /// Self-corrections are offered to whoever confirms them; needs `tidy`.
    var corrections = false
    var replacements: [Replacement] = [] {
        didSet { compiled = CompiledReplacements(replacements) }
    }
    var compiled: CompiledReplacements? = nil
    var snippets: [Snippet] = []
    /// The rules of the app being dictated into (#17), applied last.
    var appRule: AppRule?

    /// A dictation. A snippet's phrase on its own inserts the snippet as it
    /// was written; anything else gets voice commands, tidying, Swiss spelling and replacements.
    func dictation(_ raw: String) -> String {
        if raw.allSatisfy(\.isWhitespace) { return "" }
        if let snippet = snippets.match(raw) { return snippet }
        return finished(corrected(tidied(raw)))
    }

    /// The same, and a slip the speaker took back goes too if `confirm` agrees.
    nonisolated(nonsending) func dictation(_ raw: String, confirm: (TextPolish.Correction) async -> Bool) async -> String {
        if raw.allSatisfy(\.isWhitespace) { return "" }
        if let snippet = snippets.match(raw) { return snippet }
        var text = tidied(raw)
        if tidy, corrections { text = await TextPolish.resolve(text, languages: languages, confirm: confirm) }
        return finished(corrected(text))
    }

    private func finished(_ text: String) -> String {
        let text = text.trimmingCharacters(in: VoiceCommands.edgeSpaces)
        return appRule?.apply(to: text, keeping: replacements.map(\.to)) ?? text
    }

    private func tidied(_ raw: String) -> String {
        let text = voiceCommands ? VoiceCommands.apply(to: raw, languages: languages) : raw
        return tidy ? TextPolish.tidy(text, languages: languages) : text
    }

    /// A piece of a transcribed recording, where "new line" is something
    /// that was said, not a command.
    func transcript(_ raw: String) -> String {
        corrected(raw)
    }

    /// Swiss spelling and the user's replacements, which come last so they
    /// can override it. The recognisers write ß themselves; a rule that put
    /// it back into words written with ss (#1) only hit English words and
    /// names any more: "gross margin", "Herr Weiss" (#45).
    private func corrected(_ text: String) -> String {
        var text = text
        if swissSpelling, languages.contains(.german) {
            text = text.replacingOccurrences(of: "ß", with: "ss").replacingOccurrences(of: "ẞ", with: "SS")
        }
        return (compiled ?? CompiledReplacements(replacements)).apply(to: text)
    }
}
