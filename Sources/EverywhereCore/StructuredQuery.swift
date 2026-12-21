import Foundation

struct StructuredQuery {
    struct Item {
        let id: Int64
        let name: String
        let isDirectory: Bool
        let size: Int64
        let modified: Double
        let metadata: IndexedMetadata
        let path: String
    }

    private typealias Test = (Item) -> Bool

    private enum Condition {
        case terms([ParsedTerm])
        case filter(FilterQuery.Filter)
        case test(Test)
    }

    let search: StructuredSearch
    let limit: Int?
    let maxDepth: Int?
    let required: FilterQuery.Group
    private let tests: [Test]
    private(set) var needsPath = false
    private(set) var needsTags = false

    var needsDirectories: Bool {
        maxDepth != nil || search.calculateFolderSizes || search.invisible != .include ||
            search.packageContents != .include || search.trashed != .include
    }

    var requiresScan: Bool { needsDirectories || !tests.isEmpty }

    init(_ search: StructuredSearch, now: Date, calendar: Calendar = .current) throws {
        self.search = search
        limit = try Self.integer(search.limit, minimum: 1, label: "Limit Amount")
        maxDepth = try Self.integer(search.maxDepth, minimum: 0, label: "Limit Folder Depth")
        var terms: [ParsedTerm] = []
        var filters: [FilterQuery.Filter] = []
        var tests: [Test] = []
        let groups = search.groups.filter { !$0.rules.allSatisfy(\.isEmpty) }
        for group in groups {
            var groupTests: [Test] = []
            let rules = group.rules.filter { !$0.isEmpty }
            let required = (groups.count == 1 || search.match == .all) && (rules.count == 1 || group.match == .all)
            for rule in rules {
                guard rule.attribute.operators.contains(rule.operation) else {
                    throw DatabaseError.invalidQuery("Choose an operator for \(rule.attribute.rawValue).")
                }
                if rule.attribute == .path || rule.attribute == .folderNames { needsPath = true }
                if rule.attribute == .tag { needsTags = true }
                switch try Self.compile(rule, search: search, now: now, calendar: calendar, required: required) {
                case .terms(let values): terms += values
                case .filter(let filter) where required: filters.append(filter)
                case .filter(let filter):
                    groupTests.append { filter.matches(name: $0.name, isDirectory: $0.isDirectory, size: $0.size, modified: $0.modified) }
                case .test(let predicate): groupTests.append(predicate)
                }
            }
            if !groupTests.isEmpty {
                let match = group.match
                tests.append { item in match.accepts(groupTests) { $0(item) } }
            }
        }
        self.tests = tests
        self.required = FilterQuery.Group(terms: terms, filters: filters)
    }

    func matchesRootName(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        let subject = search.caseSensitive ? name : name.lowercased()
        return required.terms.allSatisfy { subject.contains(search.caseSensitive ? $0.text : $0.text.lowercased()) }
    }

    func matches(_ item: Item, parent: Int64, directories: StructuredDirectories) -> Bool {
        if let maxDepth {
            let depth = parent == 0 ? directories.depth(ofParent: item.id) - 1 : directories.depth(ofParent: parent)
            if depth < 0 || depth > maxDepth { return false }
        }
        let ancestors = directories.ancestors(of: item.id, parent: parent)
        if search.invisible != .include {
            let hidden = item.name.hasPrefix(".") || item.metadata.isHidden || ancestors.hidden
            if !search.invisible.allows(hidden) { return false }
        }
        if !search.packageContents.allows(ancestors.package) || !search.trashed.allows(ancestors.trash) { return false }
        return tests.isEmpty || search.match.accepts(tests) { $0(item) }
    }

    private static func integer(_ text: String, minimum: Int, label: String) throws -> Int? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return nil }
        guard let number = Int(value), number >= minimum else {
            throw DatabaseError.invalidQuery("\(label) needs a whole number of at least \(minimum).")
        }
        return number
    }

    private static func compile(_ rule: StructuredRule, search: StructuredSearch, now: Date,
                                calendar: Calendar, required: Bool) throws -> Condition {
        let operation = rule.operation
        let value = rule.value.trimmingCharacters(in: .whitespacesAndNewlines)
        switch rule.attribute {
        case .name, .tag, .path, .folderNames:
            if required, rule.attribute == .name, search.diacriticsSensitive,
               [.contains, .containsPhrase].contains(operation),
               !rule.value.contains(where: { "*?/".contains($0) }) {
                let parts = operation == .containsPhrase ? [rule.value] : value.split(whereSeparator: \.isWhitespace).map(String.init)
                guard !parts.isEmpty else { throw DatabaseError.invalidQuery("Enter a name to match.") }
                return .terms(parts.map { ParsedTerm(text: $0, isNegated: false, isQuoted: true) })
            }
            let matcher = try StructuredTextMatcher(operation, value: rule.value, caseSensitive: search.caseSensitive,
                                                    diacriticsSensitive: search.diacriticsSensitive)
            switch rule.attribute {
            case .name: return .test { matcher.matches($0.name) }
            case .tag: return .test { $0.metadata.tags.map(matcher.matches) ?? false }
            case .path: return .test { matcher.matches($0.path) }
            default: return .test { matcher.matches($0.path.split(separator: "/").dropLast().map(String.init)) }
            }
        case .fileExtension:
            let empty = operation == .isMissing || operation == .isPresent
            let negative = operation == .isNot || operation == .isNone || operation == .isPresent
            let list = operation == .isAny || operation == .isNone
            let parts = list ? value.split { $0 == "," || $0 == ";" }.map(String.init) : [value]
            let extensions = parts.map { part -> String in
                let ext = part.trimmingCharacters(in: .whitespacesAndNewlines)
                return ext.hasPrefix(".") ? String(ext.dropFirst()) : ext
            }
            guard empty || (!extensions.isEmpty && extensions.allSatisfy({ !$0.isEmpty && !$0.contains(where: { "./,;".contains($0) }) })) else {
                throw DatabaseError.invalidQuery("Enter a file extension such as pdf. Choose a list operator for multiple extensions.")
            }
            if !negative && (empty || (!search.caseSensitive && search.diacriticsSensitive)) {
                return .filter(.init(predicate: .extensions(empty ? [""] : Set(extensions.map { $0.lowercased() })), negated: false))
            }
            func fold(_ text: String) -> String {
                let normalized = search.diacriticsSensitive ? text : text.folding(options: .diacriticInsensitive, locale: nil)
                return search.caseSensitive ? normalized : normalized.lowercased()
            }
            let values = empty ? [""] : Set(extensions.map(fold))
            return .test { !$0.isDirectory && (values.contains(fold(($0.name as NSString).pathExtension)) != negative) }
        case .kind:
            let negative = operation == .isNot
            let kind = rule.kind
            if let extensions = kind.extensions {
                if !extensions.isDisjoint(with: StructuredKind.packages) {
                    return .test { item in
                        let ext = (item.name as NSString).pathExtension.lowercased()
                        return (extensions.contains(ext) && (!item.isDirectory || StructuredKind.packages.contains(ext))) != negative
                    }
                }
                return .filter(.init(predicate: .extensions(extensions), negated: negative))
            }
            if kind == .file || kind == .directory {
                return .filter(.init(predicate: .directory(kind == .directory), negated: negative))
            }
            return .test { kind.matches($0) != negative }
        case .size:
            let number: Double
            do {
                let suffix = value.last.map { "mMgGtT".contains($0) } == true ? "B" : ""
                number = try FilterQuery.sizeValue(value + suffix)
            } catch {
                throw DatabaseError.invalidQuery("Enter a size in bytes or use a unit, such as 5M or 10MiB.")
            }
            let range: FilterQuery.NumericRange
            switch operation {
            case .lessThan: range = .init(maximum: number, includesMaximum: false)
            case .greaterThan: range = .init(minimum: number, includesMinimum: false)
            default: range = .init(minimum: number, maximum: number)
            }
            if search.calculateFolderSizes { return .test { range.contains(Double($0.size)) } }
            return .filter(.init(predicate: .size(range), negated: false))
        case .modified, .created, .lastOpened:
            let range = try dateRange(rule, now: now, calendar: calendar)
            switch rule.attribute {
            case .created: return .test { $0.metadata.created.map { range.contains(Double($0)) } ?? false }
            case .lastOpened: return .test { $0.metadata.lastOpened.map { range.contains(Double($0)) } ?? false }
            default: return .filter(.init(predicate: .modified(range), negated: false))
            }
        }
    }

    private static func dateRange(_ rule: StructuredRule, now: Date, calendar: Calendar) throws -> FilterQuery.NumericRange {
        switch rule.operation {
        case .today, .yesterday:
            return try FilterQuery.dateRange(rule.operation == .today ? "today" : "yesterday", now: now, calendar: calendar)
        case .withinLast:
            guard let count = try integer(rule.value, minimum: 1, label: "Is Within the Last"), count <= Int(Int32.max),
                  let start = calendar.date(byAdding: rule.unit.component, value: -count, to: now), start < now else {
                throw DatabaseError.invalidQuery("Enter a valid number of \(rule.unit.rawValue).")
            }
            return .init(minimum: start.timeIntervalSince1970, maximum: now.timeIntervalSince1970)
        default:
            guard let day = calendar.dateInterval(of: .day, for: rule.date) else {
                throw DatabaseError.invalidQuery("Choose a valid day.")
            }
            let minimum = rule.operation == .onOrBefore ? -Double.infinity : day.start.timeIntervalSince1970
            let maximum = rule.operation == .onOrAfter ? Double.infinity : day.end.timeIntervalSince1970
            return .init(minimum: minimum, maximum: maximum, includesMaximum: false)
        }
    }
}

private extension StructuredMatch {
    func accepts<T>(_ items: [T], where matches: (T) -> Bool) -> Bool {
        self == .all ? items.allSatisfy(matches) : items.contains(where: matches)
    }
}

extension StructuredKind {
    fileprivate static let packages: Set<String> = [
        "app", "appex", "bundle", "framework", "plugin", "pkg", "kext", "xpc", "prefpane", "component",
        "rtfd", "pages", "numbers", "key", "photoslibrary", "playground", "xcodeproj", "xcworkspace", "scptd", "sparsebundle"
    ]

    static func isPackage(_ name: String, metadata: IndexedMetadata) -> Bool {
        metadata.isPackage || packages.contains((name as NSString).pathExtension.lowercased())
    }

    fileprivate var extensions: Set<String>? {
        let list: String
        switch self {
        case .plainText: list = "txt;text;log;md;markdown"
        case .text: list = "txt;text;log;md;markdown;rtf;csv;tsv;" + (FilterQuery.types["code"] ?? "")
        case .word: list = "doc;docx;docm;dot;dotx;pages;odt"
        case .ebook: list = "epub;mobi;azw;azw3;ibooks;fb2"
        case .font: list = "otf;ttf;ttc;woff;woff2;dfont;pfa;pfb"
        case .appleScript: list = "applescript;scpt;scptd"
        case .diskImage: list = "dmg;iso;img;sparseimage;sparsebundle;cdr"
        default:
            guard let types = FilterQuery.types[rawValue.lowercased()] else { return nil }
            list = types
        }
        return Set(list.split(separator: ";").map(String.init))
    }

    fileprivate func matches(_ item: StructuredQuery.Item) -> Bool {
        switch self {
        case .any: return true
        case .application: return item.isDirectory && (item.name as NSString).pathExtension.lowercased() == "app"
        case .folder: return item.isDirectory && !Self.isPackage(item.name, metadata: item.metadata)
        case .package: return item.isDirectory && Self.isPackage(item.name, metadata: item.metadata)
        case .finderAlias: return item.metadata.isAlias
        case .symlink: return item.metadata.isSymlink
        case .aliasOrSymlink: return item.metadata.isAlias || item.metadata.isSymlink
        case .executable: return item.metadata.isExecutable
        default: return false
        }
    }
}
