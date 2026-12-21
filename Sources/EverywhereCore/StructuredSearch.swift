import Foundation

public enum StructuredMatch: String, CaseIterable, Sendable {
    case all = "All"
    case any = "Any"
}

public enum StructuredInclusion: String, CaseIterable, Sendable {
    case include = "Include"
    case exclude = "Exclude"
    case only = "Only"

    func allows(_ value: Bool) -> Bool {
        self == .include || (self == .only) == value
    }
}

public enum StructuredAttribute: String, CaseIterable, Sendable {
    case name = "Name"
    case fileExtension = "Extension"
    case kind = "Kind"
    case size = "File Size"
    case modified = "Last Modified Date"
    case created = "Created Date"
    case lastOpened = "Last Opened Date"
    case path = "Path"
    case folderNames = "Folder Names"
    case tag = "Tag"

    public var operators: [StructuredOperator] {
        switch self {
        case .name, .path, .folderNames, .tag:
            return [.contains, .containsPhrase, .beginsWith, .endsWith, .isEqual, .doesNotContain,
                    .containsWords, .matchesPattern, .containsAny, .beginsWithAny, .endsWithAny, .isAny,
                    .matchesRegex, .doesNotMatchRegex]
        case .fileExtension: return [.isEqual, .isNot, .isAny, .isNone, .isPresent, .isMissing]
        case .kind: return [.isEqual, .isNot]
        case .size: return [.lessThan, .greaterThan, .equals]
        case .modified, .created, .lastOpened: return [.onOrAfter, .onOrBefore, .exactly, .withinLast, .today, .yesterday]
        }
    }
}

public enum StructuredOperator: String, CaseIterable, Sendable {
    case contains = "Contains"
    case containsPhrase = "Contains Phrase"
    case beginsWith = "Begins With"
    case endsWith = "Ends With"
    case isEqual = "Is"
    case doesNotContain = "Doesn’t Contain"
    case containsWords = "Contains Words"
    case matchesPattern = "Matches Pattern"
    case containsAny = "Contains Any Of"
    case beginsWithAny = "Begins With Any Of"
    case endsWithAny = "Ends With Any Of"
    case isAny = "Is Any Of"
    case matchesRegex = "Matches RegEx"
    case doesNotMatchRegex = "Doesn’t Match RegEx"
    case isNot = "Is Not"
    case isNone = "Is None Of"
    case isPresent = "Is Present"
    case isMissing = "Is Missing"
    case onOrAfter = "Is On or After"
    case onOrBefore = "Is On or Before"
    case exactly = "Is Exactly"
    case withinLast = "Is Within the Last"
    case today = "Is Today"
    case yesterday = "Is Yesterday"
    case lessThan = "Is Less Than"
    case greaterThan = "Is Greater Than"
    case equals = "Equals"
}

public enum StructuredTimeUnit: String, CaseIterable, Sendable {
    case minutes, hours, days, weeks, months, years

    var component: Calendar.Component {
        switch self {
        case .minutes: return .minute
        case .hours: return .hour
        case .days: return .day
        case .weeks: return .weekOfYear
        case .months: return .month
        case .years: return .year
        }
    }
}

public enum StructuredKind: String, CaseIterable, Sendable {
    case any = "Any"
    case image = "Image"
    case video = "Video"
    case audio = "Audio"
    case text = "Text"
    case plainText = "Plain Text"
    case word = "Word & Pages"
    case spreadsheet = "Spreadsheet"
    case presentation = "Presentation"
    case pdf = "PDF"
    case ebook = "eBook"
    case application = "Application"
    case font = "Font"
    case appleScript = "AppleScript"
    case archive = "Archive"
    case diskImage = "Disk Image"
    case file = "File"
    case folder = "Folder"
    case package = "Package (Bundle)"
    case directory = "Directory"
    case finderAlias = "Finder Alias"
    case symlink = "Symlink"
    case aliasOrSymlink = "Alias or Symlink"
    case executable = "UNIX executable"
}

public struct StructuredRule: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public var attribute: StructuredAttribute {
        didSet {
            guard attribute != oldValue else { return }
            operation = attribute.operators[0]
            value = ""
            date = Date()
            unit = .days
            kind = .any
        }
    }
    public var operation: StructuredOperator
    public var value: String
    public var date = Date()
    public var unit: StructuredTimeUnit = .days
    public var kind: StructuredKind = .any

    public init(attribute: StructuredAttribute = .name, operation: StructuredOperator? = nil, value: String = "") {
        self.attribute = attribute
        self.operation = operation ?? attribute.operators[0]
        self.value = value
    }

    var isEmpty: Bool {
        switch attribute {
        case .kind: return kind == .any && operation == .isEqual
        case .fileExtension where operation == .isPresent || operation == .isMissing: return false
        case .created, .modified, .lastOpened: return operation == .withinLast && value.isEmpty
        default: return value.isEmpty
        }
    }
}

public struct StructuredGroup: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public var match: StructuredMatch
    public var rules: [StructuredRule]

    public init(match: StructuredMatch = .all, rules: [StructuredRule] = [StructuredRule()]) {
        self.match = match
        self.rules = rules
    }
}

public struct StructuredSearch: Equatable, Sendable {
    public var match: StructuredMatch = .all
    public var groups: [StructuredGroup]
    public var caseSensitive = false
    public var diacriticsSensitive = true
    public var invisible: StructuredInclusion = .include
    public var packageContents: StructuredInclusion = .include
    public var trashed: StructuredInclusion = .include
    public var maxDepth = ""
    public var limit = ""
    public var calculateFolderSizes = false

    public init(groups: [StructuredGroup] = [StructuredGroup()]) {
        self.groups = groups
    }

    public var isEmpty: Bool {
        groups.allSatisfy { $0.rules.allSatisfy(\.isEmpty) } && invisible == .include &&
            packageContents == .include && trashed == .include && maxDepth.isEmpty && limit.isEmpty && !calculateFolderSizes
    }

    public var needsFinderMetadata: Bool {
        groups.contains { $0.rules.contains { !$0.isEmpty && ($0.attribute == .tag || $0.attribute == .lastOpened) } }
    }
}
