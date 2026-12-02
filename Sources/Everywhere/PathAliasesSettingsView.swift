import SwiftUI
import AppKit
import EverywhereCore

struct PathAliasesSettingsView: View {
    @ObservedObject var store: PathAliasSettings
    @State private var editingAlias: PathAlias?

    var body: some View {
        Section {
            ForEach(store.aliases) { alias in
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(alias.alias)
                        Text(alias.directory)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(alias.directory)
                    }
                    Spacer()
                    Button("Edit…") { editingAlias = alias }
                        .accessibilityLabel("Edit alias for \(alias.directory)")
                    Button {
                        store.delete(id: alias.id)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Remove Alias")
                    .accessibilityLabel("Remove alias for \(alias.directory)")
                }
            }
            Button("Add Alias…") { editingAlias = PathAlias(directory: "", alias: "") }
        } header: {
            Text("Saved Aliases")
        } footer: {
            Text("Aliases shorten folder paths in the Path column. File actions and Copy Path use the original full path.")
                .frame(maxWidth: .infinity, alignment: .leading)
                .multilineTextAlignment(.leading)
        }
        .sheet(item: $editingAlias) { alias in
            PathAliasEditor(alias: alias, store: store)
        }
    }
}

private struct PathAliasEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var alias: PathAlias
    let store: PathAliasSettings
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(store.aliases.contains { $0.id == alias.id } ? "Edit Path Alias" : "Add Path Alias")
                .font(.title2.bold())
            Form {
                LabeledContent("Folder Path") {
                    HStack {
                        TextField("Folder Path", text: $alias.directory, prompt: Text("/Volumes/Share/Projects"))
                            .labelsHidden()
                        Button("Choose Folder…", action: chooseFolder)
                    }
                }
                TextField("Alias", text: $alias.alias, prompt: Text("Share:Projects"))
            }
            .formStyle(.columns)
            if let error {
                Text(error).foregroundStyle(.red).font(.callout)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 560)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose a folder to display with an alias."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        alias.directory = url.path
    }

    private func save() {
        do {
            try store.save(alias)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
