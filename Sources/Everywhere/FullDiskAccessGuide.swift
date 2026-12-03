import AppKit
import SwiftUI

struct FullDiskAccessHelpButton: View {
    @State private var showsGuide = false

    var body: some View {
        Button("Set Up Full Disk Access…") {
            showsGuide = true
        }
        .sheet(isPresented: $showsGuide) {
            VStack(alignment: .leading, spacing: 18) {
                FullDiskAccessGuide()
                Button("Done") { showsGuide = false }
                    .keyboardShortcut(.cancelAction)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(24)
            .frame(width: 540)
        }
    }
}

struct FullDiskAccessGuide: View {
    var onSettingsOpened: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var couldNotOpenSettings = false
    @State private var demoReplay = 0
    @State private var demoProgress = 0.0
    @State private var demoOpacity = 0.0

    private var appURL: URL? {
        let url = Bundle.main.bundleURL
        return url.pathExtension == "app" ? url : nil
    }

    private var appIcon: Image { Image(nsImage: NSApp.applicationIconImage) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Allow Full Disk Access")
                .font(.title2.bold())
            Text("Full Disk Access lets Everywhere include protected folders in search results and reduces macOS folder prompts. Everywhere indexes filenames and metadata.")
                .fixedSize(horizontal: false, vertical: true)
            Button("Open Full Disk Access Settings", action: openSettings)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            if couldNotOpenSettings {
                Text("Open System Settings → Privacy & Security → Full Disk Access.")
                    .foregroundStyle(.secondary)
            }
            if let appURL {
                Text("If Everywhere is missing from the list, drag the app icon below into Full Disk Access or use the Add (+) button in System Settings.")
                    .fixedSize(horizontal: false, vertical: true)
                dragDemo(appURL: appURL)
                Text("Turn on Everywhere in the list. If macOS asks, quit and reopen the app.")
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("For a command-line build, grant Full Disk Access to the terminal that launches Everywhere.")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func dragDemo(appURL: URL) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            GeometryReader { geometry in
                HStack(spacing: 14) {
                    VStack(spacing: 4) {
                        appIcon.resizable().frame(width: 46, height: 46)
                            .onDrag { NSItemProvider(object: appURL as NSURL) }
                            .accessibilityLabel("Everywhere app icon")
                            .accessibilityHint("Drag into Full Disk Access in System Settings")
                        Text("Everywhere.app")
                            .font(.caption)
                            .accessibilityHidden(true)
                    }
                    .frame(width: 110)
                    Image(systemName: "arrow.right")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Full Disk Access", systemImage: "lock.shield")
                            .font(.headline)
                        Text("System Settings")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                }
                .frame(height: geometry.size.height)
                if !reduceMotion {
                    appIcon.resizable().frame(width: 40, height: 40)
                        .position(x: 55 + (geometry.size.width - 88) * demoProgress,
                                  y: 37 + 7 * demoProgress)
                        .opacity(demoOpacity)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .frame(height: 88)
            if !reduceMotion {
                Button {
                    demoReplay += 1
                } label: {
                    Label("Replay Drag Demo", systemImage: "arrow.counterclockwise")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .task(id: demoReplay) { await animateDemo() }
    }

    private func animateDemo() async {
        guard !reduceMotion else { return }
        demoProgress = 0
        demoOpacity = 0
        do {
            try await Task.sleep(for: .milliseconds(500))
            withAnimation(.easeIn(duration: 0.15)) { demoOpacity = 1 }
            withAnimation(.easeInOut(duration: 0.9)) { demoProgress = 1 }
            try await Task.sleep(for: .milliseconds(1350))
            withAnimation(.easeOut(duration: 0.3)) { demoOpacity = 0 }
        } catch {}
    }

    private func openSettings() {
        let addresses = [
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
        ]
        let opened = addresses.compactMap(URL.init(string:)).contains { NSWorkspace.shared.open($0) }
        couldNotOpenSettings = !opened
        if opened { onSettingsOpened() }
    }
}
