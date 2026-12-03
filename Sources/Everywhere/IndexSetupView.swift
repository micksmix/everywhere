import SwiftUI
import AppKit
import EverywhereCore

struct PrivacyHintView: View {
    @EnvironmentObject var indexService: IndexService

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.yellow)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Indexing skipped \(indexService.progressStats.skipped.formatted()) items that macOS kept unreadable.")
                Text("After granting Full Disk Access and reopening Everywhere, choose Reindex Accessible Files in Settings → File Access.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            FullDiskAccessHelpButton()
            Button {
                indexService.dismissPrivacyHint()
            } label: {
                Image(systemName: "xmark.circle")
            }
            .buttonStyle(.plain)
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
        }
        .font(.footnote)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.yellow.opacity(0.1))
    }
}

struct RebuildSuggestionView: View {
    @EnvironmentObject var indexService: IndexService

    private var recommendation: Text {
        if let date = indexService.settings.lastFullRebuildDate {
            let rebuildDate = Text(date, format: .dateTime.year().month(.abbreviated).day())
                .fontWeight(.medium)
            return Text("This index was last fully rebuilt on \(rebuildDate). Rebuilding it now is recommended.")
        }
        return Text("This index has never been fully rebuilt. Rebuilding it now is recommended.")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .foregroundStyle(.blue)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                recommendation
                Text("Live updates keep results current, but a periodic rebuild clears dead entries and silent drift. Rebuilding takes a few minutes; you can keep searching meanwhile.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Rebuild Index") {
                indexService.rebuild()
            }
            Button {
                indexService.dismissRebuildSuggestion()
            } label: {
                Image(systemName: "xmark.circle")
            }
            .buttonStyle(.plain)
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
        }
        .font(.footnote)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.blue.opacity(0.1))
    }
}

struct IndexSetupView: View {
    @EnvironmentObject var settings: IndexSettings
    @State private var scope = "home"
    @State private var folders: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Choose where to search")
                .font(.title2.bold())
            Text("Everywhere will start indexing after you choose a location.")
            Picker("Index location", selection: $scope) {
                Text("Home folder (recommended)").tag("home")
                Text("Entire Mac").tag("disk")
                Text("Choose folders").tag("custom")
            }
            .pickerStyle(.radioGroup)
            if scope == "home" {
                Text("Includes your Library folder. You can change locations later in Settings.")
                    .foregroundStyle(.secondary)
            } else if scope == "disk" {
                Text("Searches accessible files under /. A full scan takes longer and benefits from Full Disk Access.")
                    .foregroundStyle(.secondary)
            } else {
                Button("Choose Folders…") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.allowsMultipleSelection = true
                    panel.prompt = "Choose"
                    if panel.runModal() == .OK {
                        folders = Array(Set(panel.urls.map(\.path))).sorted()
                    }
                }
                if !folders.isEmpty {
                    ScrollView {
                        Text(folders.joined(separator: "\n"))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(height: 70)
                }
            }
            HStack {
                Spacer()
                Button("Start Indexing") {
                    switch scope {
                    case "disk": settings.roots = ["/"]
                    case "custom": settings.roots = folders
                    default: settings.roots = [FileManager.default.homeDirectoryForCurrentUser.path]
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(scope == "custom" && folders.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 520)
    }
}

struct LaunchAccessView: View {
    @EnvironmentObject var indexService: IndexService
    @State private var isReturningFromSettings = false
    @State private var showsCheckMessage = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            FullDiskAccessGuide {
                isReturningFromSettings = true
            }
            if showsCheckMessage, let message = indexService.accessCheckMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Continue with Limited Access") {
                    indexService.continueWithLimitedAccess()
                }
                Spacer()
                if indexService.launchAccessState == .checking {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Checking file access")
                }
                Button("Check Again") {
                    showsCheckMessage = true
                    indexService.checkLaunchAccess()
                }
            }
            .disabled(indexService.launchAccessState == .checking)
        }
        .padding(24)
        .frame(width: 540)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard isReturningFromSettings else { return }
            isReturningFromSettings = false
            indexService.checkLaunchAccess()
        }
    }
}
