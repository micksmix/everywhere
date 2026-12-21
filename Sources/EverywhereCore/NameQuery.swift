import Foundation

struct NameQuery {
    struct Term {
        let text: String
        let bytes: [UInt8]
        let negated: Bool
        let ascii: Bool
        let wildcard: Bool
        let regex: NSRegularExpression?
        let skipTable: [UInt8]

        init(_ term: ParsedTerm, matchCase: Bool, wholeWord: Bool, literal: Bool = false) {
            text = matchCase ? term.text : term.text.lowercased()
            bytes = Array(text.utf8)
            negated = term.isNegated
            ascii = bytes.allSatisfy { $0 < 128 }
            wildcard = !literal && term.hasWildcards
            var pattern: String?
            if wildcard {
                pattern = "^" + term.text.map { character in
                    switch character {
                    case "*": return ".*"
                    case "?": return "."
                    default: return NSRegularExpression.escapedPattern(for: String(character))
                    }
                }.joined() + "$"
            } else if wholeWord {
                pattern = "(?<![\\p{L}\\p{N}_])" + NSRegularExpression.escapedPattern(for: term.text) + "(?![\\p{L}\\p{N}_])"
            }
            regex = pattern.flatMap { try? NSRegularExpression(pattern: $0, options: matchCase ? [] : [.caseInsensitive]) }
            if ascii && pattern == nil && bytes.count >= 4 {
                var skips = [UInt8](repeating: UInt8(min(bytes.count, 255)), count: 128)
                for index in 0..<(bytes.count - 1) {
                    skips[Int(bytes[index])] = UInt8(min(bytes.count - index - 1, 255))
                }
                skipTable = skips
            } else {
                skipTable = []
            }
        }
    }

    let groups: [[Term]]
    let matchCase: Bool
    let requiredMasks: [UInt64]
    let literalTerms: [String]?

    struct Literal {
        let term: Term
        let matchCase: Bool
        let mask: UInt64
        let exactMask: Bool
        let requiresUnicode: Bool

        func matchesASCII(mask available: UInt64) -> Bool? {
            guard !requiresUnicode, available & mask == mask else { return false }
            return exactMask ? true : nil
        }

        func matches(_ bytes: UnsafeBufferPointer<UInt8>, isASCII: Bool) -> Bool {
            if isASCII && term.ascii {
                return NameQuery.contains(bytes, needle: term.bytes, skips: term.skipTable, matchCase: matchCase)
            }
            let name = String(decoding: bytes, as: UTF8.self)
            return (matchCase ? name : name.lowercased()).contains(term.text)
        }
    }

    var singleLiteral: Literal? {
        guard literalTerms?.count == 1 else { return nil }
        let term = groups[0][0]
        let mask = requiredMasks[0]
        let exact = !matchCase && term.bytes.count == 1 && mask != 0 && mask != Self.sharedCharacterBit
        let requiresUnicode = !term.ascii && !term.text.decomposedStringWithCanonicalMapping.utf8.allSatisfy { $0 < 128 }
        return Literal(term: term, matchCase: matchCase, mask: mask, exactMask: exact, requiresUnicode: requiresUnicode)
    }

    init(_ request: SearchRequest, parsed: ParsedQuery? = nil) {
        matchCase = request.matchCase
        let parsed = parsed ?? SearchQueryParser.parse(request.text)
        groups = parsed.groups.map { group in
            group.terms.map { Term($0, matchCase: request.matchCase, wholeWord: request.wholeWord) }
                .sorted { left, right in
                    if (left.regex == nil) != (right.regex == nil) { return left.regex == nil }
                    return left.bytes.count > right.bytes.count
                }
        }
        requiredMasks = parsed.groups.map { group in
            group.terms.reduce(UInt64(0)) { mask, term in
                guard !term.isNegated, term.text.utf8.allSatisfy({ $0 < 128 }) else { return mask }
                return mask | Self.characterMask(term.text.utf8.filter { !term.hasWildcards || ($0 != 42 && $0 != 63) })
            }
        }
        literalTerms = parsed.groups.count == 1 && !request.wholeWord &&
            parsed.groups[0].terms.allSatisfy { !$0.isNegated && !$0.hasWildcards }
            ? groups[0].map(\.text) : nil
    }

    init(literal: String, matchCase: Bool) {
        self.matchCase = matchCase
        let term = Term(ParsedTerm(text: literal, isNegated: false), matchCase: matchCase, wholeWord: false, literal: true)
        groups = [[term]]
        requiredMasks = [Self.characterMask(term.bytes)]
        literalTerms = [term.text]
    }

    private static let sharedCharacterBit: UInt64 = 1
    private static let characterBits: [UInt64] = (0...255).map { byte in
        let upper = (97...122).contains(byte) ? byte - 32 : byte
        return (33...95).contains(upper) ? UInt64(1) << (upper - 32) : sharedCharacterBit
    }

    static func characterMask<S: Sequence>(_ bytes: S) -> UInt64 where S.Element == UInt8 {
        bytes.reduce(UInt64(0)) { $0 | characterBits[Int($1)] }
    }

    func mayMatch(mask: UInt64) -> Bool {
        requiredMasks.contains { mask & $0 == $0 }
    }

    func matches(bytes: UnsafeBufferPointer<UInt8>, isASCII: Bool) -> Bool {
        var decoded: String?
        var folded: String?
        return groups.contains { group in
            group.allSatisfy { term in
                let matched: Bool
                if term.wildcard && term.ascii && isASCII && !bytes.contains(where: { $0 >= 10 && $0 <= 13 }) {
                    matched = Self.glob(bytes, pattern: term.bytes, matchCase: matchCase)
                } else if term.regex == nil && isASCII && term.ascii {
                    matched = Self.contains(bytes, needle: term.bytes, skips: term.skipTable, matchCase: matchCase)
                } else {
                    if decoded == nil { decoded = String(decoding: bytes, as: UTF8.self) }
                    let name = decoded!
                    if let regex = term.regex {
                        matched = regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
                    } else {
                        if folded == nil { folded = matchCase ? name : name.lowercased() }
                        matched = folded!.contains(term.text)
                    }
                }
                return term.negated ? !matched : matched
            }
        }
    }

    func matches(_ name: String) -> Bool {
        var name = name
        return name.withUTF8 { bytes in
            matches(bytes: bytes, isASCII: bytes.allSatisfy { $0 < 128 })
        }
    }

    private static func glob(_ bytes: UnsafeBufferPointer<UInt8>, pattern: [UInt8], matchCase: Bool) -> Bool {
        var source = 0
        var token = 0
        var star: Int?
        var retry = 0
        while source < bytes.count {
            let byte = bytes[source]
            let folded = !matchCase && byte >= 65 && byte <= 90 ? byte + 32 : byte
            if token < pattern.count && pattern[token] == 42 {
                star = token
                token += 1
                retry = source
            } else if token < pattern.count && (pattern[token] == 63 || pattern[token] == folded) {
                source += 1
                token += 1
            } else if let star {
                retry += 1
                source = retry
                token = star + 1
            } else {
                return false
            }
        }
        while token < pattern.count && pattern[token] == 42 { token += 1 }
        return token == pattern.count
    }

    private static func contains(_ bytes: UnsafeBufferPointer<UInt8>, needle: [UInt8], skips: [UInt8], matchCase: Bool) -> Bool {
        guard !needle.isEmpty else { return true }
        guard needle.count <= bytes.count else { return false }
        if !skips.isEmpty {
            var end = needle.count - 1
            while end < bytes.count {
                let last = bytes[end]
                let foldedLast = !matchCase && last >= 65 && last <= 90 ? last + 32 : last
                var index = needle.count - 1
                while index >= 0 {
                    let byte = bytes[end - needle.count + 1 + index]
                    let folded = !matchCase && byte >= 65 && byte <= 90 ? byte + 32 : byte
                    if folded != needle[index] { break }
                    index -= 1
                }
                if index < 0 { return true }
                end += Int(skips[Int(foldedLast)])
            }
            return false
        }
        for offset in 0...(bytes.count - needle.count) {
            var index = 0
            while index < needle.count {
                let byte = bytes[offset + index]
                let folded = !matchCase && byte >= 65 && byte <= 90 ? byte + 32 : byte
                if folded != needle[index] { break }
                index += 1
            }
            if index == needle.count { return true }
        }
        return false
    }
}
