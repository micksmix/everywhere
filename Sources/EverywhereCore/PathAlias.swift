import Foundation
import Combine

private let pathSeparator = UInt8(ascii: "/")

public struct PathAlias: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var directory: String
    public var alias: String

    public init(id: UUID = UUID(), directory: String, alias: String) {
        self.id = id
        self.directory = directory
        self.alias = alias
    }

    fileprivate func validated() throws -> PathAlias {
        let components = directory.utf8.split(separator: pathSeparator).map { String(decoding: $0, as: UTF8.self) }
        guard directory.utf8.first == pathSeparator, !directory.utf8.contains(0),
              !components.contains("."), !components.contains("..") else {
            throw PathAliasError.invalidDirectory
        }
        let label = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, !label.utf8.contains(0), label.rangeOfCharacter(from: .newlines) == nil else {
            throw PathAliasError.invalidAlias
        }
        return PathAlias(id: id, directory: "/" + components.joined(separator: "/"), alias: label)
    }
}

private enum PathAliasError: LocalizedError {
    case invalidDirectory
    case invalidAlias
    case duplicateDirectory

    var errorDescription: String? {
        switch self {
        case .invalidDirectory: return "Enter an absolute folder path without . or .. components."
        case .invalidAlias: return "Enter a path alias on a single line."
        case .duplicateDirectory: return "This folder already has a path alias."
        }
    }
}

public final class PathAliasSettings: ObservableObject {
    private static let defaultsKey = "PathAliases"

    @Published public private(set) var aliases: [PathAlias]
    private let defaults: UserDefaults
    private var orderedAliases: [PathAlias]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var aliases: [PathAlias] = []
        for record in defaults.array(forKey: Self.defaultsKey) ?? [] {
            guard let values = record as? [String: String], let id = values["id"].flatMap(UUID.init(uuidString:)),
                  let directory = values["directory"], let label = values["alias"],
                  let alias = try? PathAlias(id: id, directory: directory, alias: label).validated(),
                  !aliases.contains(where: { $0.id == alias.id || $0.directory == alias.directory }) else { continue }
            aliases.append(alias)
        }
        self.aliases = aliases
        orderedAliases = Self.longestFirst(aliases)
    }

    public func save(_ draft: PathAlias) throws {
        let alias = try draft.validated()
        guard !aliases.contains(where: { $0.id != alias.id && $0.directory == alias.directory }) else {
            throw PathAliasError.duplicateDirectory
        }
        var updated = aliases
        if let index = updated.firstIndex(where: { $0.id == alias.id }) {
            updated[index] = alias
        } else {
            updated.append(alias)
        }
        persist(updated)
    }

    public func delete(id: UUID) {
        persist(aliases.filter { $0.id != id })
    }

    public func displayPath(_ path: String) -> String {
        presentation(for: path).text
    }

    public func presentation(for path: String) -> (text: String, sourcePrefixLength: Int, displayPrefixLength: Int) {
        guard !orderedAliases.isEmpty, path.utf8.first == pathSeparator else { return (path, 0, 0) }
        let source = path as NSString
        for alias in orderedAliases {
            if path == alias.directory {
                return (alias.alias, source.length, alias.alias.utf16.count)
            }
            let suffixStart: Int
            if alias.directory == "/" {
                suffixStart = 1
            } else {
                let match = source.range(of: alias.directory, options: .anchored)
                guard match.location != NSNotFound, match.length < source.length,
                      source.character(at: match.length) == UInt16(pathSeparator) else { continue }
                suffixStart = match.length + 1
            }
            let displayPrefix = alias.alias.utf8.last == pathSeparator ? alias.alias : alias.alias + "/"
            return (displayPrefix + source.substring(from: suffixStart), suffixStart, displayPrefix.utf16.count)
        }
        return (path, 0, 0)
    }

    private func persist(_ updated: [PathAlias]) {
        guard updated != aliases else { return }
        defaults.set(updated.map { ["id": $0.id.uuidString, "directory": $0.directory, "alias": $0.alias] }, forKey: Self.defaultsKey)
        orderedAliases = Self.longestFirst(updated)
        aliases = updated
    }

    private static func longestFirst(_ aliases: [PathAlias]) -> [PathAlias] {
        aliases.sorted { first, second in
            first.directory.utf8.split(separator: pathSeparator).count > second.directory.utf8.split(separator: pathSeparator).count
        }
    }
}
