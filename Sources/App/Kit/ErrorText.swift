import Foundation
import GTCore

/// The core and the tools report errors and warnings in English, with names already filled in.
/// "The file of Brick is missing." is found again as "The file of %@ is missing." in Errors.xcstrings.
/// `python3 script/error_texts.py` finds the forms in the source, and a test fails when one has no Japanese text.
enum ErrorText {
    struct Table: Sendable {
        /// Only what is translated.
        let texts: [String: String]
        /// The ones with names in them, and the text between the names. The narrow ones first.
        let forms: [(form: String, pieces: [String])]

        init(_ texts: [String: String]) {
            self.texts = texts.filter { $0.key != $0.value && !$0.value.isEmpty }
            forms = self.texts.keys.filter { $0.contains("%@") }.map { ($0, $0.components(separatedBy: "%@")) }.sorted { a, b in
                let first = a.1.joined().count, second = b.1.joined().count
                return first == second ? a.0 < b.0 : first > second
            }
        }

        /// In the language that `bundle` runs in.
        init(_ bundle: Bundle) {
            let file = bundle.url(forResource: "Errors", withExtension: "strings").flatMap { try? Data(contentsOf: $0) }
            self.init(file.flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: String] } ?? [:])
        }
        static let app = Table(.main)
    }

    /// In the person's language. nil when it has none of the forms.
    static func translated(_ text: String, _ table: Table = .app) -> String? {
        // A single word is only there to fill a place in a sentence. "open" on its own could mean something else.
        guard text.contains(" ") else { return nil }
        if let words = table.texts[text] { return words }
        for (form, pieces) in table.forms {
            guard let parts = parts(of: text, between: pieces), let words = table.texts[form] else { continue }
            var next = 0
            // %1$@ or %@: a name, as it is. {1}: a part that is translated too.
            return words.replacing(/%(?:([1-9])\$)?@|\{([1-9])\}/) { match in
                if let place = match.2.flatMap({ Int($0) }) {
                    return parts.indices.contains(place - 1) ? inner(parts[place - 1], table) : ""
                }
                let place = match.1.flatMap { Int($0) }.map { $0 - 1 } ?? next
                next += 1
                return parts.indices.contains(place) ? parts[place] : ""
            }
        }
        // "Brick: …" in a list of warnings about several assets.
        guard let colon = text.range(of: ": "), let rest = translated(String(text[colon.upperBound...]), table) else { return nil }
        return text[..<colon.upperBound] + rest
    }

    private static func inner(_ part: String, _ table: Table) -> String { table.texts[part] ?? translated(part, table) ?? look(part) }

    static func look(_ key: String) -> String { Bundle.main.localizedString(forKey: key, value: key, table: nil) }

    /// What stands in the places of %@.
    private static func parts(of text: String, between fixed: [String]) -> [String]? {
        guard fixed.count > 1, let first = fixed.first, let last = fixed.last, text.hasPrefix(first), text.hasSuffix(last) else { return nil }
        var rest = text.dropFirst(first.count), found: [String] = []
        for piece in fixed.dropFirst().dropLast() {
            guard let range = rest.range(of: piece) else { return nil }
            found.append(String(rest[..<range.lowerBound]))
            rest = rest[range.upperBound...]
        }
        guard rest.hasSuffix(last) else { return nil }
        found.append(String(rest.dropLast(last.count)))
        return found.contains("") ? nil : found
    }
}

extension CommandError {
    /// The same error in the person's language.
    var inWords: CommandError { CommandError(code, tr(message), next: next.map(tr), log: log) }
}

extension CommandAnswer {
    var inWords: CommandAnswer {
        var answer = self
        answer.error = error?.inWords
        answer.warnings = warnings.map(tr)
        return answer
    }
}
