import AppKit
import Sparkle
import StickmateCore
import SwiftUI
@preconcurrency import UserNotifications

@main
struct StickmateApp: App {
    @StateObject private var model = AppModel.shared
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Stickmate", id: "main") {
            MainView()
                .environmentObject(model)
                .frame(minWidth: 980, minHeight: 560)
                .background(WindowOpenerHook())
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1320, height: 780)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { Updater.shared.checkForUpdates() }
                    .disabled(!Updater.shared.isConfigured)
            }
            CommandGroup(replacing: .newItem) {
                Button("Add Playlist Link…") { model.showAddLink = true }.keyboardShortcut("n")
                Button("Add Files from This Mac…") { model.chooseLocalFiles() }.keyboardShortcut("o")
                Button("Your Own Music Folder…") { model.chooseMyMusicFolder() }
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

        // Menu-bar icon: sync status at a glance, and Stickmate keeps syncing after the window is closed.
        MenuBarExtra {
            MenuBarView().environmentObject(model)
        } label: {
            Image(systemName: model.signInNeeded ? "exclamationmark.arrow.triangle.2.circlepath"
                  : model.syncing.isEmpty ? "music.note.list" : "arrow.triangle.2.circlepath")
        }
        .menuBarExtraStyle(.window)
    }
}

/// Lets non-view code (menu bar, notifications) reopen the main window.
struct WindowOpenerHook: View {
    @Environment(\.openWindow) var openWindow
    var body: some View {
        Color.clear.onAppear { AppModel.shared.openMainWindow = { openWindow(id: "main") } }
    }
}

struct MenuBarView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "music.note.list").font(.title2)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Stickmate").font(.headline)
                    Text(status).font(.caption).foregroundStyle(model.signInNeeded ? .orange : .secondary)
                }
            }
            if let title = model.currentSyncTitle {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Syncing “\(title)”").font(.callout).lineLimit(1)
                    if let id = model.playlists.first(where: { $0.title == title })?.id, let p = model.progress[id] {
                        ProgressView(value: Double(p.done), total: Double(max(p.total, 1)))
                        Text("\(p.done) of \(p.total) new tracks").font(.caption).foregroundStyle(.secondary)
                        if let left = model.timeLeftText {
                            let n = model.tracksLeftToDownload
                            Text("\(left) · \(n) track\(n == 1 ? "" : "s") to go\(model.currentSyncTitle != nil && model.waitingLater > 0 ? " in all playlists" : "")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                }
            }
            if let rb = model.rekordboxStatus {
                Label(rb, systemImage: "opticaldisc").font(.caption).foregroundStyle(.secondary)
            }
            if !model.review.isEmpty {
                Button("Review \(model.review.count) Found Track\(model.review.count == 1 ? "" : "s")…") {
                    model.selection = .review
                    open()
                }
            }
            Divider()
            if model.signInNeeded {
                Button("Reconnect SoundCloud…") { model.reconnect() }.buttonStyle(.borderedProminent)
            }
            Button("Sync Now") { model.syncAll() }.disabled(!model.syncing.isEmpty)
            Button("Open Stickmate") { open() }
            Divider()
            Button("Quit Stickmate") { NSApp.terminate(nil) }
        }
        .buttonStyle(.borderless)
        .padding(14)
        .frame(width: 280, alignment: .leading)
    }

    private var status: String {
        if model.signInNeeded { return "Sign in needed – syncing paused" }
        if !model.syncing.isEmpty { return "Syncing…" }
        var parts: [String] = []
        if let last = model.lastSync { parts.append("Synced \(last.formatted(.relative(presentation: .named)))") }
        else { parts.append("Not synced yet") }
        if let next = model.nextSync { parts.append("next \(next.formatted(date: .omitted, time: .shortened))") }
        else if model.syncOnWake { parts.append("next when your Mac wakes") }
        return parts.joined(separator: " · ")
    }

    private func open() {
        NSApp.setActivationPolicy(.regular)
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct OpenLogButton: View {
    @Environment(\.openWindow) var openWindow
    var body: some View {
        Button("Activity Log") { openWindow(id: "log") }.keyboardShortcut("l", modifiers: [.command, .shift])
    }
}

/// In-app updates (Sparkle). Checks once a day and installs updates quietly; signed with Stickmate's key,
/// so only genuine updates are ever installed.
@MainActor
final class Updater {
    static let shared = Updater()
    private var controller: SPUStandardUpdaterController?

    var isConfigured: Bool {
        let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String ?? ""
        return !feed.isEmpty && !feed.contains("YOUR-GITHUB-NAME") && Bundle.main.bundlePath.hasSuffix(".app")
    }

    func start() {
        guard isConfigured, controller == nil else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    }

    func checkForUpdates() { controller?.checkForUpdates(nil) }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private var launchedAtLogin = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Started by macOS at login → stay in the menu bar, don't pop a window.
        let event = NSAppleEventManager.shared().currentAppleEvent
        launchedAtLogin = event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        Updater.shared.start()
        let model = AppModel.shared
        model.applyLoginItem()
        if launchedAtLogin {
            NSApp.setActivationPolicy(.accessory)
            DispatchQueue.main.async { NSApp.windows.filter { $0.identifier?.rawValue.hasPrefix("main") == true }.forEach { $0.close() } }
        } else {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
        // Closing the main window leaves Stickmate running in the menu bar (and hides the Dock icon).
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { _ in
            DispatchQueue.main.async {
                if !NSApp.windows.contains(where: { $0.isVisible && $0.identifier?.rawValue.hasPrefix("main") == true }) {
                    NSApp.setActivationPolicy(.accessory)
                }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { Task { @MainActor in AppModel.shared.showMainWindow() } }
        return true
    }

    // Notification "Reconnect" button (or clicking the notification).
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        Task { @MainActor in AppModel.shared.reconnect() }
        completionHandler()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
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
                LabeledContent("Your own music") {
                    HStack {
                        Text(model.myMusicFolder.isEmpty ? "No folder chosen" : model.myMusicFolder)
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Button(model.myMusicFolder.isEmpty ? "Choose…" : "Change…") { model.chooseMyMusicFolder() }
                        if !model.myMusicFolder.isEmpty { Button("Stop Using") { model.stopUsingMyMusicFolder() } }
                    }
                }
                Text("A folder for music that isn't on SoundCloud. Each folder inside it shows as a playlist. Stickmate only reads it.")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("Downloads folder") {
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
                Toggle("Sync when Stickmate opens", isOn: $model.syncOnOpen)
                Toggle("Sync when the Mac wakes up", isOn: $model.syncOnWake)
                Picker("Also sync while the Mac is awake", selection: $model.syncIntervalHours) {
                    Text("No").tag(0)
                    Text("Every hour").tag(1)
                    Text("Every 3 hours").tag(3)
                    Text("Every 6 hours").tag(6)
                    Text("Once a day").tag(24)
                }
                Toggle("Open Stickmate at login (it waits quietly in the menu bar)", isOn: $model.openAtLogin)
                    .onChange(of: model.openAtLogin) { model.applyLoginItem() }
                    .disabled(!model.loginItemAvailable)
                if !model.loginItemAvailable {
                    Text("Available once Stickmate is in your Applications folder.").font(.caption).foregroundStyle(.secondary)
                }
                Picker("Keep removed tracks for", selection: $model.removedBinDays) {
                    Text("7 days").tag(7)
                    Text("14 days").tag(14)
                    Text("30 days").tag(30)
                    Text("60 days").tag(60)
                    Text("90 days").tag(90)
                }
                .onChange(of: model.removedBinDays) { model.settingsChanged() }
                Text("When a track is taken out of a playlist on SoundCloud, Stickmate takes it out of the playlist here too, but keeps the file in Removed for this long, in case you change your mind.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .tabItem { Label("Sync", systemImage: "arrow.triangle.2.circlepath") }

            Form {
                Toggle("Keep the Stickmate folder in rekordbox up to date", isOn: $model.updateRekordbox)
                Text("After each sync, your synced playlists are copied into rekordbox (in a folder called Stickmate), in order. Your own rekordbox playlists are never touched, and rekordbox's library is backed up before every change. If rekordbox is open, Stickmate waits until you quit it.")
                    .font(.caption).foregroundStyle(.secondary)
                if let status = model.rekordboxStatus {
                    LabeledContent("Last update", value: status)
                }
                Button("Update rekordbox Now") { Task { await model.updateRekordboxNow(force: true) } }
                    .disabled(!RekordboxUpdater.isInstalled)
                if !RekordboxUpdater.isInstalled {
                    Text("rekordbox 7 isn't installed. Get it free from rekordbox.com.").font(.caption).foregroundStyle(.orange)
                }
            }
            .tabItem { Label("rekordbox", systemImage: "opticaldisc") }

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
