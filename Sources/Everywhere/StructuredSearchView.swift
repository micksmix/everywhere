import SwiftUI
import EverywhereCore

struct StructuredSearchView: View {
    @Binding var search: StructuredSearch
    let focusToken: Int
    let onSubmit: () -> Void
    @FocusState private var focusedRule: StructuredRule.ID?

    private let rowHeight: CGFloat = 34
    private let dividerHeight: CGFloat = 20

    private var height: CGFloat {
        let rows = search.groups.reduce(0) { $0 + $1.rules.count }
        let dividers = max(0, search.groups.count - 1)
        return 8 + min(5 * rowHeight, rowHeight * CGFloat(rows) + dividerHeight * CGFloat(dividers))
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach($search.groups) { $group in
                        if group.id != search.groups.first?.id {
                            HStack {
                                VStack { Divider() }
                                Text(search.match == .all ? "AND" : "OR").font(.caption.bold())
                                VStack { Divider() }
                            }
                            .foregroundStyle(.secondary)
                            .frame(height: dividerHeight)
                        }
                        ForEach($group.rules) { $rule in
                            CriterionRow(group: $group, rule: $rule, focusedRule: $focusedRule) {
                                if search.groups.count > 1 {
                                    let id = group.id
                                    search.groups.removeAll { $0.id == id }
                                    focusFirstField()
                                } else {
                                    group = StructuredGroup()
                                }
                            }
                            .id(rule.id)
                            .frame(height: rowHeight)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .labelsHidden()
                .onSubmit(onSubmit)
            }
            .frame(height: height)
            .onAppear(perform: focusFirstField)
            .onChange(of: focusToken) { _ in focusFirstField() }
            .onChange(of: search.groups.last?.id) { _ in focusedRule = search.groups.last?.rules.first?.id }
            .onChange(of: focusedRule) { id in
                if let id { proxy.scrollTo(id) }
            }
        }
    }

    private func focusFirstField() {
        focusedRule = search.groups.lazy.flatMap(\.rules).first(where: \.hasTextField)?.id
    }
}

private struct CriterionRow: View {
    @Binding var group: StructuredGroup
    @Binding var rule: StructuredRule
    @FocusState.Binding var focusedRule: StructuredRule.ID?
    let removeGroup: () -> Void
    @State private var showsHint = false

    var body: some View {
        HStack(spacing: 8) {
            matchControl.frame(width: 104, alignment: .trailing)
            Picker("Attribute", selection: $rule.attribute) {
                ForEach(StructuredAttribute.allCases, id: \.self) { Text($0.rawValue) }
            }
            .frame(width: 154)
            Picker("Operator for \(rule.attribute.rawValue)", selection: $rule.operation) {
                ForEach(rule.attribute.operators, id: \.self) { Text($0.rawValue) }
            }
            .frame(width: 178, alignment: .leading)
            value.frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 5) {
                hintButton
                Button(action: remove) { Image(systemName: "minus.circle").frame(width: 20, height: 22) }
                    .accessibilityLabel("Remove \(rule.attribute.rawValue) criterion")
                    .help("Remove this criterion")
                Button(action: add) { Image(systemName: "plus.circle").frame(width: 20, height: 22) }
                    .accessibilityLabel("Add criterion")
                    .help("Add a criterion below this one")
            }
            .font(.title3)
            .buttonStyle(.borderless)
        }
    }

    private func add() {
        guard let index = group.rules.firstIndex(where: { $0.id == rule.id }) else { return }
        let next = StructuredRule()
        group.rules.insert(next, at: index + 1)
        focusedRule = next.id
    }

    private func remove() {
        guard group.rules.count > 1 else { return removeGroup() }
        let id = rule.id
        group.rules.removeAll { $0.id == id }
        if focusedRule == id { focusedRule = group.rules.first(where: \.hasTextField)?.id }
    }

    @ViewBuilder private var matchControl: some View {
        if rule.id == group.rules.first?.id {
            Picker("Match criteria in this group", selection: $group.match) {
                Text("Match all").tag(StructuredMatch.all)
                Text("Match any").tag(StructuredMatch.any)
            }
            .help("Require all criteria in this group (AND) or any one of them (OR).")
        } else {
            Text(group.match == .all ? "and" : "or")
                .foregroundStyle(.secondary)
                .padding(.trailing, 8)
        }
    }

    private var hintButton: some View {
        Button {
            showsHint.toggle()
        } label: { Image(systemName: "questionmark.circle").frame(width: 20, height: 22) }
        .accessibilityLabel("Help with \(rule.attribute.rawValue)")
        .help(rule.hint)
        .popover(isPresented: $showsHint) {
            VStack(alignment: .leading, spacing: 6) {
                Text(rule.attribute.rawValue).font(.headline)
                Text(rule.hint).fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 270, alignment: .leading)
            .padding()
        }
    }

    @ViewBuilder private var value: some View {
        if rule.attribute == .kind {
            Picker("Kind", selection: $rule.kind) {
                ForEach(StructuredKind.allCases, id: \.self) { Text($0.rawValue) }
            }
            .frame(maxWidth: 220, alignment: .leading)
        } else if rule.hasTextField {
            HStack {
                TextField(rule.prompt, text: $rule.value)
                    .accessibilityLabel("\(rule.attribute.rawValue) \(rule.operation.rawValue)")
                    .focused($focusedRule, equals: rule.id)
                if rule.operation == .withinLast {
                    Picker("Time unit", selection: $rule.unit) {
                        ForEach(StructuredTimeUnit.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .frame(width: 100)
                }
            }
            .frame(maxWidth: rule.operation == .withinLast ? 210 : .infinity, alignment: .leading)
        } else if [.onOrAfter, .onOrBefore, .exactly].contains(rule.operation) {
            DatePicker(rule.attribute.rawValue, selection: $rule.date, displayedComponents: .date)
                .datePickerStyle(.stepperField)
        } else {
            Spacer(minLength: 0)
        }
    }
}

private extension StructuredRule {
    var hasTextField: Bool {
        attribute != .kind && ![.onOrAfter, .onOrBefore, .exactly, .today, .yesterday, .isPresent, .isMissing].contains(operation)
    }

    var prompt: String {
        if attribute == .size { return "10MB" }
        if attribute == .fileExtension { return operation == .isAny || operation == .isNone ? "pdf, txt" : "pdf" }
        switch operation {
        case .withinLast: return "5"
        case .matchesPattern: return "Pattern with * or ?"
        case .matchesRegex, .doesNotMatchRegex: return "Regular expression"
        case .containsAny, .beginsWithAny, .endsWithAny, .isAny: return "Comma-separated values"
        case .contains, .doesNotContain: return "Space-separated fragments"
        case .containsWords: return "Space-separated words"
        default: return "Enter text"
        }
    }

    var hint: String {
        let subject: String
        let metadata = "Requires “Index Finder tags and last opened dates” in Settings → Indexing."
        switch attribute {
        case .name: subject = "Match a file or folder name, including its extension."
        case .path: subject = "Match the full path, including the item name, such as /Users/Lee/Documents/report.pdf."
        case .folderNames: subject = "Match an enclosing folder’s name at any level in the path."
        case .tag: subject = "Match a Finder tag. " + metadata
        case .fileExtension: return "Enter a file extension such as pdf. For a list, separate extensions with commas or semicolons."
        case .kind: return "Categories use indexed attributes and extensions. Directory includes folders and packages. Folder excludes packages."
        case .size: return "Enter bytes or use K, M, G or T for decimal units, such as 5M for 5,000,000 bytes. Binary units such as MiB also work. To include folders, turn on Calculate Folder Sizes in Options."
        case .modified, .created, .lastOpened:
            let date = "Match a calendar day or choose Is Within the Last and enter a positive whole number and a time unit."
            return attribute == .lastOpened ? date + " " + metadata : date
        }
        switch operation {
        case .contains: return subject + " Separate fragments with spaces. All fragments must appear, in any order."
        case .containsPhrase: return subject + " Enter an uninterrupted phrase, including any spaces."
        case .doesNotContain: return subject + " Exclude items containing any of the space-separated fragments."
        case .containsWords: return subject + " Enter whole words separated by spaces. All must appear."
        case .matchesPattern: return subject + " Match the entire value. Use * for any number of characters and ? for one."
        case .containsAny, .beginsWithAny, .endsWithAny, .isAny: return subject + " Separate alternatives with commas or semicolons."
        case .matchesRegex, .doesNotMatchRegex: return subject + " Enter a regular expression without surrounding slashes."
        default: return subject
        }
    }
}

struct StructuredSearchOptionsButton: View {
    @Binding var search: StructuredSearch
    @State private var showsOptions = false

    private var reset: StructuredSearch {
        var reset = StructuredSearch(groups: search.groups)
        reset.match = search.match
        return reset
    }

    var body: some View {
        Button {
            showsOptions.toggle()
        } label: {
            Label("Options", systemImage: search == reset ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }
        .help("Set matching options, visibility and limits for all groups")
        .popover(isPresented: $showsOptions) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Options for All Groups").font(.headline)
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    yesNo("Case Sensitive", $search.caseSensitive)
                    yesNo("Diacritics Sensitive", $search.diacriticsSensitive)
                    Text("Case distinguishes “a” from “A”. Diacritics distinguish “n” from “ñ”.")
                        .font(.caption).foregroundStyle(.secondary)
                        .gridCellColumns(2)
                    Divider()
                    inclusion("Invisible Items", $search.invisible)
                        .help("Includes hidden items and the contents of hidden folders.")
                    inclusion("Package Contents", $search.packageContents)
                        .help("Control items inside packages such as apps and bundles.")
                    inclusion("Trashed Contents", $search.trashed)
                        .help("Control items in indexed Trash folders.")
                    Divider()
                    GridRow {
                        Text("Limit Folder Depth")
                        TextField("Unlimited", text: $search.maxDepth).accessibilityLabel("Limit folder depth")
                    }
                    GridRow {
                        Text("Limit Amount")
                        TextField("Unlimited", text: $search.limit)
                            .accessibilityLabel("Maximum results")
                            .help("Enter a positive whole number to cap results after sorting.")
                    }
                    yesNo("Calculate Folder Sizes", $search.calculateFolderSizes)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                Text("Depth 0 includes direct children of the scope’s folders or indexed roots. Checking depth and totaling indexed folder contents may take longer.")
                    .fixedSize(horizontal: false, vertical: true)
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Reset Options") { search = reset }.disabled(search == reset)
                    Spacer()
                    Button("Done") { showsOptions = false }
                }
            }
            .frame(width: 384)
            .padding()
        }
    }

    private func yesNo(_ title: String, _ selection: Binding<Bool>) -> some View {
        GridRow {
            Text(title)
            Picker(title, selection: selection) {
                Text("Yes").tag(true)
                Text("No").tag(false)
            }
        }
    }

    private func inclusion(_ title: String, _ selection: Binding<StructuredInclusion>) -> some View {
        GridRow {
            Text(title)
            Picker(title, selection: selection) {
                ForEach(StructuredInclusion.allCases, id: \.self) { Text($0.rawValue) }
            }
        }
    }
}
