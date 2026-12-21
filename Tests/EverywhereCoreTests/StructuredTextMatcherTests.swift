import XCTest
@testable import EverywhereCore

final class StructuredTextMatcherTests: XCTestCase {
    private func matcher(_ operation: StructuredOperator, _ value: String, caseSensitive: Bool = false,
                         diacriticsSensitive: Bool = true) throws -> StructuredTextMatcher {
        try StructuredTextMatcher(operation, value: value, caseSensitive: caseSensitive, diacriticsSensitive: diacriticsSensitive)
    }

    func testContainsRequiresAllFragmentsAndKeepsQuerySyntaxLiteral() throws {
        let fragments = try matcher(.contains, "  report\tAnnual  ")
        XCTAssertTrue(fragments.matches("ANNUAL financial Report.txt"))
        XCTAssertFalse(fragments.matches("Report.pdf"))
        let phrase = try matcher(.containsPhrase, "annual report")
        XCTAssertTrue(phrase.matches("2025 Annual Report Final.pdf"))
        XCTAssertFalse(phrase.matches("annual financial report.pdf"))
        for value in ["ext:pdf", "!draft", "|", "\"quoted\"", "*.txt", "a?b"] {
            let literal = try matcher(.contains, value)
            XCTAssertTrue(literal.matches("prefix\(value)suffix"))
            XCTAssertFalse(literal.matches("axb-quoted-report.txt"))
        }
    }

    func testLiteralAndListOperatorsRespectBoundariesAndInternalSpaces() throws {
        let examples: [(StructuredOperator, String, String, String)] = [
            (.beginsWith, "/users/me/", "/Users/Me/Docs/a.pdf", "/Other/Users/Me/"),
            (.endsWith, ".pdf", "report.PDF", "report.PDF.bak"),
            (.isEqual, "annual report", "Annual Report", "Annual Report.pdf"),
            (.containsAny, "invoice,  annual report ; file", "Q4 Annual Report.pdf", "annual sales report.pdf"),
            (.beginsWithAny, "invoice; annual report", "Annual Report.pdf", "Q4 Invoice"),
            (.endsWithAny, ".jpg, .pdf", "photo.JPG", "photo.jpg.bak"),
            (.isAny, "red ; dark blue, yellow", "Dark Blue", "Blue")
        ]
        for (operation, value, included, excluded) in examples {
            let query = try matcher(operation, value)
            XCTAssertTrue(query.matches(included), "\(operation)")
            XCTAssertFalse(query.matches(excluded), "\(operation)")
        }
    }

    func testContainsWordsRequiresEachLiteralWord() throws {
        let words = try matcher(.containsWords, "cat a?b")
        XCTAssertTrue(words.matches("a?b - Cat.txt"))
        for text in ["bobcat a?b", "cat aXb", "cat_data a?b", "猫cat a?b", "cat"] {
            XCTAssertFalse(words.matches(text), text)
        }
    }

    func testPatternMatchesEntireValueAndOnlyExpandsWildcards() throws {
        let pattern = try matcher(.matchesPattern, "a[bc]?*.txt")
        XCTAssertTrue(pattern.matches("A[bc]1.txt"))
        XCTAssertTrue(pattern.matches("a[bc]ℹ\nfile.txt"))
        for text in ["a[bc].txt", "ab1.txt", "a[bc]1Xtxt", "xa[bc]1.txt", "a[bc]1.txt\n"] {
            XCTAssertFalse(pattern.matches(text), text)
        }
    }

    func testNegatedRulesRejectAnyMatchingComponent() throws {
        let exclude = try matcher(.doesNotContain, "draft temp")
        XCTAssertFalse(exclude.matches("report Draft.pdf"))
        XCTAssertFalse(exclude.matches(["Docs", "Temporary", "Q1"]))
        XCTAssertTrue(exclude.matches(["Docs", "Q1"]))
        let regex = try matcher(.doesNotMatchRegex, #"^q\d$"#)
        XCTAssertFalse(regex.matches(["Q1", "Other"]))
        XCTAssertTrue(regex.matches(["Q10", "Other"]))
        XCTAssertTrue(regex.matches([]))
        let positive = try matcher(.isEqual, "Annual")
        XCTAssertTrue(positive.matches(["Docs", "Annual"]))
        XCTAssertFalse(positive.matches([]))
    }

    func testCaseAndDiacriticsAreIndependentAndNormalizeCanonicalEquivalents() throws {
        for op: StructuredOperator in [.contains, .containsWords, .beginsWith, .isEqual, .matchesPattern, .matchesRegex] {
            let strict = try matcher(op, "Niño", caseSensitive: true)
            XCTAssertTrue(strict.matches("Nin\u{303}o"), "\(op)")
            XCTAssertFalse(strict.matches("NIÑO"), "\(op)")
            XCTAssertFalse(strict.matches("Nino"), "\(op)")
            let folded = try matcher(op, "Niño", diacriticsSensitive: false)
            XCTAssertTrue(folded.matches("NINO"), "\(op)")
            let exactCase = try matcher(op, "Nino", caseSensitive: true, diacriticsSensitive: false)
            XCTAssertTrue(exactCase.matches("Niño"), "\(op)")
            XCTAssertFalse(exactCase.matches("niño"), "\(op)")
        }
    }

    func testInvalidExpressionsEmptyListsAndIncompatibleOperatorsThrowQueryErrors() {
        for (operation, value) in [(StructuredOperator.matchesRegex, "["), (.doesNotMatchRegex, "("),
                                   (.isAny, " , ; "), (.containsAny, ",,"), (.lessThan, "1")] {
            XCTAssertThrowsError(try matcher(operation, value)) { error in
                guard case .invalidQuery = error as? DatabaseError else { return XCTFail("Unexpected error \(error)") }
            }
        }
    }
}
