import Foundation

struct StructuredTextMatcher {
    private let matchesValue: (String) -> Bool
    private let negated: Bool

    init(_ operation: StructuredOperator, value: String, caseSensitive: Bool, diacriticsSensitive: Bool) throws {
        func normalize(_ text: String) -> String {
            if text.utf8.allSatisfy({ $0 < 128 }) { return text }
            return diacriticsSensitive ? text.precomposedStringWithCanonicalMapping
                : text.folding(options: .diacriticInsensitive, locale: nil)
        }

        let value = normalize(value)
        let parts: [String]
        switch operation {
        case .contains, .doesNotContain, .containsWords:
            parts = value.split(whereSeparator: \.isWhitespace).map(String.init)
        case .containsAny, .beginsWithAny, .endsWithAny, .isAny:
            parts = value.split { $0 == "," || $0 == ";" }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        default:
            parts = [value]
        }
        guard !parts.isEmpty, !value.isEmpty else { throw DatabaseError.invalidQuery("Enter at least one text value.") }

        let predicate: (String) -> Bool
        switch operation {
        case .contains, .containsPhrase, .containsAny, .doesNotContain:
            let queries = parts.map { NameQuery(literal: $0, matchCase: caseSensitive) }
            if operation == .contains {
                predicate = { text in queries.allSatisfy { $0.matches(text) } }
            } else {
                predicate = { text in queries.contains { $0.matches(text) } }
            }
        case .beginsWith, .beginsWithAny, .endsWith, .endsWithAny, .isEqual, .isAny:
            let candidates = caseSensitive ? parts : parts.map { $0.lowercased() }
            predicate = { text in
                let subject = caseSensitive ? text : text.lowercased()
                switch operation {
                case .beginsWith, .beginsWithAny: return candidates.contains(where: subject.hasPrefix)
                case .endsWith, .endsWithAny: return candidates.contains(where: subject.hasSuffix)
                default: return candidates.contains(subject)
                }
            }
        case .containsWords:
            let words = try parts.map { part in
                let term = ParsedTerm(text: part, isNegated: false)
                guard let regex = NameQuery.Term(term, matchCase: caseSensitive, wholeWord: true, literal: true).regex else {
                    throw DatabaseError.invalidQuery("Invalid word search.")
                }
                return regex
            }
            predicate = { text in
                let range = NSRange(text.startIndex..., in: text)
                return words.allSatisfy { $0.firstMatch(in: text, range: range) != nil }
            }
        case .matchesPattern, .matchesRegex, .doesNotMatchRegex:
            var options: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
            var pattern = value
            if operation == .matchesPattern {
                options.insert(.dotMatchesLineSeparators)
                let body = NSRegularExpression.escapedPattern(for: value)
                    .replacingOccurrences(of: "\\*", with: ".*")
                    .replacingOccurrences(of: "\\?", with: ".")
                pattern = "\\A" + body + "\\z"
            }
            guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
                throw DatabaseError.invalidQuery("“\(value)” is not a valid regular expression.")
            }
            predicate = { text in regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
        default:
            throw DatabaseError.invalidQuery("Choose an operator for text.")
        }

        matchesValue = { predicate(normalize($0)) }
        negated = operation == .doesNotContain || operation == .doesNotMatchRegex
    }

    func matches(_ text: String) -> Bool {
        matchesValue(text) != negated
    }

    func matches(_ values: [String]) -> Bool {
        values.contains(where: matchesValue) != negated
    }
}
