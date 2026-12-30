import CoreServices
import Foundation

struct SpotlightSearch: Equatable, Sendable {
    static let limit = 64
    let terms: [String]
    let matchCase: Bool
    let includeHidden: Bool

    init?(_ request: SearchRequest) {
        guard request.structured == nil, !request.matchPath, !request.useRegex, !request.wholeWord,
              request.kind != .folders, request.scope?.isUnrestricted != false,
              request.text.utf8.count <= 255, !FilterQuery.containsFilters(request.text) else { return nil }
        let parsed = SearchQueryParser.parse(request.text)
        let unsupported = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "\\\"/*?"))
        guard parsed.groups.count == 1, let group = parsed.groups.first,
              group.terms.contains(where: { $0.text.count >= 3 }),
              group.terms.allSatisfy({ !$0.isNegated && $0.text.rangeOfCharacter(from: unsupported) == nil }) else { return nil }
        terms = group.terms.map(\.text)
        matchCase = request.matchCase
        includeHidden = request.includeHidden
    }

    var expression: String {
        terms.map { "kMDItemFSName == \"*\($0)*\"" + (matchCase ? "" : "c") }.joined(separator: " && ")
    }

    func verifiedPaths(_ paths: [String], config: IndexConfig, cancellation: SearchCancellation) -> [String] {
        let mappings = zip(config.roots.map(Walk.normalizePath), config.canonicalRootPaths)
            .sorted { $0.1.count > $1.1.count }
        var accepted = Set<String>()
        for path in paths.prefix(Self.limit) {
            if cancellation.isCancelled { break }
            guard path.hasPrefix("/"), !path.utf8.contains(0), !path.contains("//"),
                  !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
                  !config.ignores(path: path) else { continue }
            let name = (path as NSString).lastPathComponent
            let subject = matchCase ? name : name.lowercased()
            guard includeHidden || !name.hasPrefix("."),
                  terms.allSatisfy({ subject.contains(matchCase ? $0 : $0.lowercased()) }) else { continue }
            for (root, canonical) in mappings {
                let prefix = IndexedVolume.contains(canonical, path) ? canonical : root
                guard path != prefix, IndexedVolume.contains(prefix, path) else { continue }
                let suffix = String(path.dropFirst(prefix == "/" ? 1 : prefix.count + 1))
                let indexed = Walk.joinPath(root, suffix)
                let expected = Walk.joinPath(canonical, suffix)
                guard !config.ignores(path: indexed), !config.ignores(path: expected),
                      !config.knownUnavailableLocation(containing: indexed),
                      let resolved = realpath(indexed, nil) else { break }
                defer { free(resolved) }
                let actual = String(cString: resolved)
                guard actual == expected else { break }
                accepted.insert(Walk.joinPath(root, String(actual.dropFirst(canonical == "/" ? 1 : canonical.count + 1))))
                break
            }
        }
        return Array(accepted)
    }
}

protocol SpotlightSearching {
    func start(_ search: SpotlightSearch, roots: [String], completion: @escaping @Sendable ([String]) -> Void)
    func cancel()
}

final class SpotlightQuery: SpotlightSearching, @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.everywhere.spotlight", qos: .utility)
    private var query: MDQuery?
    private var observer: NSObjectProtocol?

    func start(_ search: SpotlightSearch, roots: [String], completion: @escaping @Sendable ([String]) -> Void) {
        queue.async { [self] in
            stop()
            guard !roots.isEmpty, let query = MDQueryCreate(nil, search.expression as CFString, nil, nil) else { return }
            self.query = query
            MDQuerySetMaxCount(query, SpotlightSearch.limit)
            MDQuerySetSearchScope(query, roots as CFArray, 0)
            MDQuerySetDispatchQueue(query, queue)
            let name = Notification.Name(kMDQueryDidFinishNotification as String)
            observer = NotificationCenter.default.addObserver(forName: name, object: query, queue: nil) { [weak self] _ in
                self?.queue.async { [weak self] in
                    guard let self, self.query === query else { return }
                    let paths = (0..<min(MDQueryGetResultCount(query), SpotlightSearch.limit)).compactMap { index -> String? in
                        guard let pointer = MDQueryGetResultAtIndex(query, index) else { return nil }
                        let item = Unmanaged<MDItem>.fromOpaque(pointer).takeUnretainedValue()
                        return MDItemCopyAttribute(item, kMDItemPath) as? String
                    }
                    self.stop()
                    completion(paths)
                }
            }
            guard MDQueryExecute(query, 0) else { return stop() }
            queue.asyncAfter(deadline: .now() + 2) { [self] in
                if self.query === query { stop() }
            }
        }
    }

    func cancel() {
        queue.async { [self] in stop() }
    }

    private func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        if let query { MDQueryStop(query) }
        query = nil
    }
}
