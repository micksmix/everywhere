import SwiftUI
import EverywhereCore

struct ContentView: View {
    @EnvironmentObject var viewModel: ContentViewModel
    @EnvironmentObject var indexService: IndexService
    @EnvironmentObject var settings: IndexSettings

    private var needsLaunchModal: Bool {
        indexService.showsLaunchAccessPrompt ||
        (indexService.launchAccessState == .ready && settings.needsLocationSetup)
    }

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            if viewModel.isStructuredSearch {
                StructuredSearchView(search: $viewModel.structuredSearch, focusToken: viewModel.focusToken) {
                    viewModel.focusResults?()
                }
            }
            Divider()
            ResultsTableView(pathAliasSettings: viewModel.pathAliasSettings)
                .overlay {
                    if let error = viewModel.searchError {
                        searchFailure(error)
                    } else if viewModel.showsNoMatches {
                        noMatches
                    }
                }
            if indexService.showsPrivacyHint {
                Divider()
                PrivacyHintView()
            }
            if indexService.showsRebuildSuggestion {
                Divider()
                RebuildSuggestionView()
            }
            statusBar
        }
        .sheet(isPresented: Binding(get: { needsLaunchModal }, set: { _ in })) {
            Group {
                if indexService.showsLaunchAccessPrompt {
                    LaunchAccessView()
                } else {
                    IndexSetupView()
                }
            }
            .interactiveDismissDisabled()
        }
        .onAppear {
            indexService.startIfNeeded()
        }
        .onChange(of: settings.needsLocationSetup) { needsSetup in
            if !needsSetup { indexService.startIfNeeded() }
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                Picker("Search mode", selection: $viewModel.isStructuredSearch) {
                    Text("Search").tag(false)
                    Text("Structured Search").tag(true)
                }
                .fixedSize()
                Picker("Search mode", selection: $viewModel.isStructuredSearch) {
                    Image(systemName: "magnifyingglass").accessibilityLabel("Search").tag(false)
                    Image(systemName: "list.bullet.rectangle").accessibilityLabel("Structured Search").tag(true)
                }
                .fixedSize()
            }
            .pickerStyle(.segmented)
            .controlSize(.small)
            .labelsHidden()
            .help("Switch between Search and Structured Search")

            if viewModel.isStructuredSearch {
                scopePicker
                Spacer(minLength: 0)
                if viewModel.structuredSearch.groups.count > 1 {
                    Picker("Match groups", selection: $viewModel.structuredSearch.match) {
                        Text("All groups").tag(StructuredMatch.all)
                        Text("Any group").tag(StructuredMatch.any)
                    }
                    .labelsHidden()
                    .frame(width: 110)
                    .help("Match all groups (AND) or any group (OR).")
                }
                Button("Add Group") { viewModel.structuredSearch.groups.append(StructuredGroup()) }
                StructuredSearchOptionsButton(search: $viewModel.structuredSearch)
                Button("Clear") { viewModel.clearSearch() }
                    .help("Clear criteria and reset options (⌘K)")
            } else {
                SearchField(text: $viewModel.searchText, focusToken: viewModel.focusToken,
                            onHistory: { viewModel.navigateHistory(backward: $0) },
                            onEndEditing: { viewModel.rememberSearch() }) {
                    viewModel.rememberSearch()
                    viewModel.focusResults?()
                }
                .frame(minWidth: 104, idealWidth: 260, maxWidth: .infinity)
                scopePicker
                searchModifiers
                Picker("Filter", selection: $viewModel.kindFilter) {
                    Text("All").tag(KindFilter.all)
                    Text("Folders").tag(KindFilter.folders)
                    Text("Files").tag(KindFilter.files)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 170)
                .accessibilityLabel("Filter results")
            }
            SearchHelpButton(structured: viewModel.isStructuredSearch)
                .frame(width: 24, height: 24)
                .padding(.leading, 4)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var scopePicker: some View {
        Picker("Search scope", selection: $viewModel.selectedScopeID) {
            Text("All").tag(nil as UUID?)
            ForEach(viewModel.scopes) { scope in
                Text((scope.isPinned ? "★ " : "") + scope.name).tag(Optional(scope.id))
            }
        }
        .labelsHidden()
        .frame(minWidth: 86, idealWidth: 135, maxWidth: 135)
        .help("Restrict results using a scope. Manage scopes in Settings → Search Scopes.")
        .accessibilityLabel("Search scope")
    }

    private var noMatches: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 42, weight: .light))
                .foregroundStyle(.tertiary)
            Text("No Matches")
                .font(.title3)
            Text("Try another search or adjust your filters.")
                .foregroundStyle(.secondary)
            if viewModel.selectedScopeID != nil {
                Button("Search All Locations") {
                    viewModel.selectedScopeID = nil
                    viewModel.focusSearch()
                }
            }
        }
    }

    private func searchFailure(_ error: Error) -> some View {
        VStack(spacing: 10) {
            if case .invalidRegex = error as? DatabaseError {
                Text("Invalid Regular Expression")
                    .font(.title3)
                Text("Edit the expression or turn off regex to use filename patterns such as *.pdf.")
                    .foregroundStyle(.secondary)
                Button("Turn Off Regex") {
                    viewModel.useRegex = false
                    viewModel.focusSearch()
                }
            } else {
                Text("Search Failed")
                    .font(.title3)
                Text(error.localizedDescription)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .multilineTextAlignment(.center)
        .padding()
        .frame(maxWidth: 460)
    }

    private var resultSummary: String {
        if viewModel.showsSearchIndicator { return "Searching…" }
        if viewModel.searchError != nil { return "Search failed" }
        if viewModel.isBrowsingEntireIndex {
            if let error = indexService.indexCountError { return error }
            if !indexService.hasLoadedIndexCount { return "Loading saved index…" }
            let count = viewModel.resultsAreCurrent ? viewModel.totalMatches : indexService.indexedRows
            if count > 0 {
                return "\(count.formatted()) items indexed"
            }
            return indexService.isBusy ? "Index not ready yet" : "No items indexed"
        }
        let shown = viewModel.results.count.formatted()
        let total = viewModel.totalMatches.formatted()
        return "\(shown) of \(total) matches · \(String(format: "%.1f", viewModel.elapsedMS)) ms"
    }

    private var indexState: some View {
        HStack(spacing: 6) {
            switch indexService.phase {
            case .waiting:
                Text("Waiting to index")
            case .indexing:
                Text(indexService.isPaused ? "Paused" : "Indexing")
            case .reconciling:
                Text(indexService.isPaused ? "Paused" : "Updating index")
            case .finalizing:
                Text("Preparing search index")
            case .idle:
                if indexService.isCompacting {
                    Text("Compacting index…")
                } else if !settings.indexingEnabled {
                    Text("Indexing disabled")
                } else if indexService.live {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 6, height: 6)
                    Text("Live")
                } else {
                    Text(settings.liveUpdates ? "Live updates inactive" : "Live updates off")
                }
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }

    private var statusBar: some View {
        VStack(spacing: 0) {
            Divider()
            if settings.indexingEnabled, let error = indexService.lastError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .help(error)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.top, 5)
            }
            HStack(spacing: 10) {
                Text(resultSummary)
                    .foregroundStyle(viewModel.searchError == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.red))
                Spacer()
                if indexService.isBusy {
                    IndexingProgressView()
                } else {
                    indexState
                }
                Toggle("Live Updates", isOn: Binding(
                    get: { settings.liveUpdates },
                    set: { indexService.setLive($0) }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .fixedSize()
                .disabled(!settings.indexingEnabled)
                .help(settings.indexingEnabled
                      ? "Toggle live filesystem updates. Changes take effect after any current scan finishes."
                      : "Enable indexing in Settings to control live updates.")
                .accessibilityLabel("Live filesystem updates")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
        }
        .background(.bar)
    }

    private var searchModifiers: some View {
        HStack(spacing: 3) {
            searchModifier("Aa", title: "Match Case", isOn: $viewModel.matchCase)
            searchModifier("Word", title: "Match Whole Words", isOn: $viewModel.wholeWord)
            searchModifier("Path", title: "Match Path", isOn: $viewModel.matchPath)
            searchModifier(".*", title: "Use Regular Expressions", isOn: $viewModel.useRegex)
            searchModifier("Hidden", title: "Show Hidden Files", isOn: $viewModel.showHidden)
        }
        .fixedSize()
    }

    private func searchModifier(_ label: String, title: String, isOn: Binding<Bool>) -> some View {
        Toggle(label, isOn: isOn)
            .toggleStyle(SearchModifierToggleStyle())
            .controlSize(.small)
            .fixedSize()
            .help(title)
            .accessibilityLabel(title)
    }
}

private struct SearchModifierToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            configuration.label
                .font(.system(size: 11))
                .foregroundStyle(configuration.isOn ? Color.white : Color.primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(configuration.isOn ? Color.blue : Color.primary.opacity(0.06),
                            in: RoundedRectangle(cornerRadius: 5))
                .overlay {
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(configuration.isOn ? Color.blue : Color.primary.opacity(0.18))
                }
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}
