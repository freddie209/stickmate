import AppKit
import StickmateCore
import SwiftUI

@main
struct StickmateApp: App {
    @StateObject private var model = AppModel()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup("Stickmate", id: "main") {
            MainView()
                .environmentObject(model)
                .frame(minWidth: 980, minHeight: 560)
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1320, height: 780)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Playlist Link…") { model.showAddLink = true }.keyboardShortcut("n")
                Button("Manage Playlists…") { model.showManage = true }.keyboardShortcut("m", modifiers: [.command, .shift])
            }
            CommandMenu("Library") {
                Button("Sync Now") { model.syncAll() }.keyboardShortcut("r")
                Divider()
                Button("All Tracks") { model.selection = .allTracks }.keyboardShortcut("1")
                Button("Needs Attention") { model.selection = .needsAttention }.keyboardShortcut("2")
                Button("Low Quality") { model.selection = .lowQuality }.keyboardShortcut("3")
                Divider()
                Button("Show Music Folder in Finder") {
                    NSWorkspace.shared.open(model.settings.musicDirectory)
                }
            }
            CommandGroup(after: .windowArrangement) {
                OpenLogButton()
            }
        }

        Window("Activity Log", id: "log") {
            LogView().environmentObject(model)
        }
        .defaultSize(width: 720, height: 480)

        Settings {
            SettingsView().environmentObject(model)
        }
    }
}

struct OpenLogButton: View {
    @Environment(\.openWindow) var openWindow
    var body: some View {
        Button("Activity Log") { openWindow(id: "log") }.keyboardShortcut("l", modifiers: [.command, .shift])
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct LogView: View {
    @EnvironmentObject var model: AppModel
    @State private var entries: [LogEntry] = []

    var body: some View {
        VStack(spacing: 0) {
            if entries.isEmpty {
                Text("Nothing has gone wrong. 🎉").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Table(entries) {
                    TableColumn("When") { Text($0.date, style: .relative).foregroundStyle(.secondary) }.width(110)
                    TableColumn("Track") { Text($0.title).lineLimit(1) }.width(min: 160, ideal: 220)
                    TableColumn("What happened") { Text($0.message).lineLimit(2).textSelection(.enabled) }
                }
            }
            Divider()
            HStack {
                Text("Problems with downloads are listed here. Most fix themselves on the next sync.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Copy All") {
                    let text = entries.map { "\($0.date)\t\($0.title)\t\($0.message)" }.joined(separator: "\n")
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                Button("Refresh") { load() }
            }
            .padding(10)
        }
        .onAppear(perform: load)
    }

    private func load() { entries = (try? model.store.logEntries()) ?? [] }
}

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var ytdlpVersion = "…"
    @State private var updating = false

    var body: some View {
        TabView {
            Form {
                LabeledContent("Music folder") {
                    HStack {
                        Text(model.musicFolder).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Button("Change…") {
                            let p = NSOpenPanel()
                            p.canChooseDirectories = true
                            p.canChooseFiles = false
                            p.canCreateDirectories = true
                            if p.runModal() == .OK, let u = p.url {
                                model.musicFolder = u.path
                                model.settingsChanged()
                            }
                        }
                    }
                }
                Toggle("Keep lossless originals (WAV/FLAC) as AIFF instead of MP3 320", isOn: $model.keepLosslessAsAIFF)
                    .onChange(of: model.keepLosslessAsAIFF) { model.settingsChanged() }
                Text("MP3 and AAC downloads are never re-encoded, so they never lose quality.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .tabItem { Label("General", systemImage: "gearshape") }

            Form {
                LabeledContent("SoundCloud") {
                    if model.signedIn {
                        Button("Sign Out", role: .destructive) { model.signOut() }
                    } else {
                        Button("Sign In…") { model.showSignIn = true }
                    }
                }
                LabeledContent("Profile") {
                    TextField("https://soundcloud.com/your-name", text: model.$profileURL).frame(width: 280)
                }
            }
            .tabItem { Label("Accounts", systemImage: "person.crop.circle") }

            Form {
                LabeledContent("yt-dlp (downloads from SoundCloud)") {
                    HStack {
                        Text(ytdlpVersion).monospacedDigit()
                        Button(updating ? "Updating…" : "Update Now") {
                            updating = true
                            Task {
                                ytdlpVersion = (try? await SoundCloudClient().updateYtdlp()) ?? ytdlpVersion
                                updating = false
                            }
                        }
                        .disabled(updating)
                    }
                }
                Text("If downloads suddenly stop working, SoundCloud probably changed something. Updating yt-dlp usually fixes it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .tabItem { Label("Helpers", systemImage: "wrench.and.screwdriver") }
        }
        .padding(20)
        .frame(width: 560)
        .task { ytdlpVersion = (try? await SoundCloudClient().ytdlpVersion()) ?? "not found" }
    }
}
