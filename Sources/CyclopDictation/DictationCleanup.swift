import Foundation

/// What the prompt does for the cloud model, done by hand for the live one.
///
/// The live speech model takes no instructions, so two of the prompt's jobs
/// land here: dropping fillers and writing English terms in English. Both are
/// deliberately conservative. A hesitation sound is never a word and always
/// goes; «ну» in dictation is a filler so reliably that it goes too; «вот»,
/// «как бы», «типа» and the like carry meaning often enough that they only go
/// when set off by commas or standing alone as a sentence. Terms are fixed by
/// a list of the transliterations the live model was heard producing, not by
/// guessing — «облачного кода» for Claude Code cannot be told apart from the
/// ordinary phrase, and is left alone.
public enum DictationCleanup {
    public static func clean(_ text: String) -> String {
        var result = capitalizeAfterMarks(removeFillers(from: text))
        result = tidy(result)
        for (pattern, replacement) in vocabulary {
            result = replace(pattern, in: result, with: replacement)
        }
        return capitalizeFirstLetter(result)
    }

    // MARK: - Fillers

    private static let word = "(?<![\\p{L}\\p{N}-])"
    private static let end = "(?![\\p{L}\\p{N}-])"

    /// Sounds, not words — э, э-э, эм, м-м, ммм — and «ну», which in
    /// dictation is a filler so reliably that it goes wherever it stands.
    /// «мм» alone is millimetres, so a hum needs three letters or a hyphen.
    private static let strong = "(?:э+(?:-э+)*|эм+|м(?:-м)+|м{3,}|ну)\(end)"

    /// Words that are fillers only when set off: «вот, потому что» loses its
    /// «вот», «вот так» keeps it.
    private static let weak = "(?:вот|как бы|типа|короче|этот самый)\(end)"

    /// A run of fillers with the commas around it, so «он, ну вот, э-э, к
    /// тебе» is judged as one interruption rather than three.
    private static let run = regex(
        "(,\\s*)?\(word)((?:\(strong)|\(weak))(?:[\\s,]+(?:\(strong)|\(weak)))*)(\\s*,)?"
    )
    private static let strongToken = regex("\(word)\(strong)")
    private static let weakToken = regex("\(word)\(weak)")

    /// The comma before these belongs to the sentence, not to the filler:
    /// «думаю, э-э, что» keeps it as «думаю, что».
    private static let conjunction = regex(
        "^\\s*(?:что|чтобы|котор\\p{L}*|потому|если|когда|где|куда|откуда|но|а|хотя|пока|или|либо|чем|как|зато|однако)\(end)"
    )

    private enum Side { case boundary, comma, word }

    private static func removeFillers(from text: String) -> String {
        let source = text as NSString
        var output = ""
        var cursor = 0
        for match in run.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            output += source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            cursor = match.range.location + match.range.length

            let leadingComma = match.range(at: 1).location != NSNotFound
            let trailingComma = match.range(at: 3).location != NSNotFound
            let body = source.substring(with: match.range(at: 2))
            let before = source.substring(to: match.range.location)
            let after = source.substring(from: cursor)
            let left: Side = leadingComma ? .comma : side(ofLastCharacterIn: before)
            let right: Side = trailingComma ? .comma : side(ofFirstCharacterIn: after)

            let hasWeak = weakToken.firstMatch(in: body, range: NSRange(location: 0, length: (body as NSString).length)) != nil
            let setOff = left != .word && right != .word
            guard !hasWeak || setOff else {
                // Weak words in running text stay; only the sounds and «ну»
                // around them go, and the commas are left as they were.
                let kept = replace(strongToken, in: body, with: "")
                    .replacingOccurrences(of: "  ", with: " ")
                    .trimmingCharacters(in: .whitespaces)
                output += (leadingComma ? source.substring(with: match.range(at: 1)) : "")
                    + kept
                    + (trailingComma ? source.substring(with: match.range(at: 3)) : "")
                continue
            }

            // Whatever follows a filler that opened a sentence now opens it
            // itself, and needs the capital the filler had.
            if left == .boundary { output.append(sentenceStart) }

            switch (left, right) {
            case (.comma, .comma), (.comma, .word):
                let keepsComma = conjunction.firstMatch(
                    in: after, range: NSRange(location: 0, length: (after as NSString).length)) != nil
                output += keepsComma ? ", " : " "
            case (.word, .comma):
                output += ","
            case (.word, .word):
                output += " "
            case (.boundary, .boundary):
                // A filler that was a sentence of its own takes its full stop
                // with it — «Всё. Вот. Дальше» must not become «Всё.. Дальше».
                let terminators = after.prefix { $0.isWhitespace || ".!?…".contains($0) }
                if terminators.contains(where: { !$0.isWhitespace }) {
                    cursor += (String(terminators) as NSString).length
                }
            default:
                break
            }
        }
        output += source.substring(from: cursor)
        return output
    }

    private static func side(ofLastCharacterIn text: String) -> Side {
        guard let last = text.last(where: { !$0.isWhitespace }) else { return .boundary }
        if last == "," { return .comma }
        return last.isLetter || last.isNumber ? .word : .boundary
    }

    private static func side(ofFirstCharacterIn text: String) -> Side {
        guard let first = text.first(where: { !$0.isWhitespace }) else { return .boundary }
        if first == "," { return .comma }
        return first.isLetter || first.isNumber ? .word : .boundary
    }

    // MARK: - Vocabulary

    private static let singular = "(?:а|у|ом|е)?"

    /// Kept in step with the vocabulary in `CloudTranscription.prompt`: the
    /// same terms, as the live model mishears them. Order matters where one
    /// entry is the start of another — «Клод Код» before «Клод».
    private static let vocabulary: [(NSRegularExpression, String)] = [
        ("клод[ -]?ко[дт]\(singular)", "Claude Code"),
        ("клод\(singular)", "Claude"),
        ("ноутбук[ -]?(?:lm|эл[ -]?эм|элэм)", "NotebookLM"),
        ("антигравити", "Antigravity"),
        ("джемини|джеминай", "Gemini"),
        ("чат[ -]?(?:гпт|джипити|gpt)", "ChatGPT"),
        ("опен[ -]?эй[ -]?ай", "OpenAI"),
        ("антропик\(singular)", "Anthropic"),
        ("гугл\(singular)", "Google"),
        ("телеграмм?\(singular)", "Telegram"),
        ("гитхаб\(singular)", "GitHub"),
        ("гитлаб\(singular)", "GitLab"),
        ("пулл?[ -]?реквест(?:ы|ов|ами|ах)", "pull requests"),
        ("пулл?[ -]?реквест\(singular)", "pull request"),
        ("мейн", "main"),
        ("латенси", "latency"),
        ("кубернетес\(singular)", "Kubernetes"),
        ("докер\(singular)", "Docker"),
        ("постгрес\(singular)", "Postgres"),
        ("редис\(singular)", "Redis"),
        ("сентри", "Sentry"),
        ("графан(?:а|ы|у|ой|е)", "Grafana"),
        ("питон\(singular)", "Python"),
        ("джаваскрипт\(singular)", "JavaScript"),
        ("тайпскрипт\(singular)", "TypeScript"),
        ("реакт\(singular)", "React"),
        ("свифт[ -]?юай", "SwiftUI"),
        ("свифт\(singular)", "Swift"),
        ("икс[ -]?код\(singular)", "Xcode"),
        ("тестфлайт\(singular)", "TestFlight"),
        ("вишпер\(singular)", "Whisper"),
        ("циклоп\(singular)", "Cyclop"),
        ("апи", "API"),
        ("ллм|эл[ -]?эл[ -]?эм", "LLM"),
    ].map { (regex("\(word)(?:\($0.0))\(end)"), $0.1) }

    // MARK: - Punctuation

    /// Mends what a removal leaves behind: doubled commas, a comma against a
    /// full stop, a sentence that now starts with punctuation, a stray space.
    private static func tidy(_ text: String) -> String {
        var result = text
        for (pattern, replacement) in punctuation {
            result = replace(pattern, in: result, with: replacement)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let punctuation: [(NSRegularExpression, String)] = [
        ("[ \\t]+", " "),
        (" ([,.!?…;:])", "$1"),
        (",(?:\\s*,)+", ","),
        (",\\s*([.!?…])", "$1"),
        ("([.!?…])\\s*,", "$1"),
        ("([.!?…])(?:\\s+\\.)+", "$1"),
        ("^\\s*[,.;:!?…]+\\s*", ""),
        ("^[ \\t]+|[ \\t]+$", ""),
    ].map { (regex($0.0), $0.1) }

    /// A removal can leave a sentence starting in lower case: «Ну, давай»
    /// becomes «давай».
    /// Marks, in the middle of cleaning, the spot where a removed filler
    /// used to open a sentence. A private-use character: it cannot occur in
    /// a transcript, and it is gone before the text leaves this type.
    private static let sentenceStart: Character = "\u{E000}"

    /// Only where a filler was cut from the start of a sentence — never after
    /// every full stop, which would turn «т.е. около» into «т.е. Около».
    private static func capitalizeAfterMarks(_ text: String) -> String {
        var result = ""
        var pending = false
        for character in text {
            if character == sentenceStart {
                pending = true
                continue
            }
            if pending, character.isLetter {
                result.append(contentsOf: character.uppercased())
                pending = false
                continue
            }
            if pending, !character.isWhitespace, !",.;:!?…".contains(character) {
                pending = false
            }
            result.append(character)
        }
        return result
    }

    private static func capitalizeFirstLetter(_ text: String) -> String {
        guard let index = text.firstIndex(where: { $0.isLetter }) else { return text }
        return text.replacingCharacters(in: index...index, with: text[index].uppercased())
    }

    // MARK: - Regex

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // The patterns are literals in this file; one that does not compile is
        // a bug to see at once, not a runtime condition to handle.
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .anchorsMatchLines])
    }

    private static func replace(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        regex.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }
}
