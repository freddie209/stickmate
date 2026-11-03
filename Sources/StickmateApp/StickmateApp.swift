import AppKit
import StickmateCore
import SwiftUI

@main
struct StickmateApp: App {
    @StateObject private var model = AppModel()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup("Stickmate") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 900, minHeight: 520)
        }
        .windowToolbarStyle(.unified)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when running the bare executable during development (inside Stickmate.app it's automatic).
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if model.rows.isEmpty {
                emptyState
            } else {
                table
            }
            if let msg = model.message {
                Divider()
                Text(msg).font(.callout).padding(10).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .sheet(isPresented: $model.showSignIn) {
            SignInView(onToken: { model.tokenCaptured($0) }, onCancel: { model.showSignIn = false })
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Toggle(isOn: $model.lowQualityOnly) { Label("Low quality only", systemImage: "line.3.horizontal.decrease.circle") }
                    .help("Show only tracks worth buying in better quality")
            }
            ToolbarItem {
                Button { model.revealInFinder() } label: { Label("Show in Finder", systemImage: "folder") }
            }
            ToolbarItem {
                if model.signedIn {
                    Menu {
                        Button("Sign out", role: .destructive) { model.signOut() }
                    } label: { Label("SoundCloud: signed in", systemImage: "person.crop.circle.badge.checkmark") }
                } else {
                    Button { model.showSignIn = true } label: { Label("Sign in to SoundCloud", systemImage: "person.crop.circle.badge.plus") }
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            TextField("Paste a SoundCloud playlist link", text: $model.playlistURL)
                .textFieldStyle(.roundedBorder)
                .onSubmit { Task { await model.download() } }
            Button {
                Task { await model.download() }
            } label: {
                if model.busy { ProgressView().controlSize(.small) } else { Text("Download") }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(model.busy || model.playlistURL.isEmpty)
        }
        .padding(12)
        .overlay(alignment: .bottomLeading) {
            if !model.playlistTitle.isEmpty {
                Text("\(model.playlistTitle) — \(model.summary)")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 14).offset(y: 8)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "music.note.list").font(.system(size: 44)).foregroundStyle(.tertiary)
            Text(model.signedIn ? "Paste a playlist link to download it." : "Sign in to SoundCloud for Go+ tracks and original files.")
                .foregroundStyle(.secondary)
            if !model.signedIn {
                Button("Sign in to SoundCloud") { model.showSignIn = true }.controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var table: some View {
        Table(model.visibleRows) {
            TableColumn("#") { Text("\($0.position)").monospacedDigit().foregroundStyle(.secondary) }.width(28)
            TableColumn("Title") { row in
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.track?.title ?? "…").lineLimit(1)
                    if let note = row.track?.note { Text(note).font(.caption).foregroundStyle(.orange).lineLimit(1) }
                }
            }
            TableColumn("Artist") { Text($0.track?.artist ?? "").lineLimit(1) }
            TableColumn("BPM") { Text($0.track?.bpm.map { $0 == $0.rounded() ? String(Int($0)) : String(format: "%.1f", $0) } ?? "").monospacedDigit() }
                .width(48)
            TableColumn("Key") { row in
                if let key = row.track?.key { KeyBadge(key: key) }
            }.width(44)
            TableColumn("Quality") { row in
                if let q = row.track?.quality { QualityBadge(quality: q) }
            }.width(min: 90, ideal: 120)
            TableColumn("Status") { row in StatusView(row: row) }.width(min: 140, ideal: 230)
        }
    }
}

struct KeyBadge: View {
    let key: MusicalKey
    var body: some View {
        Text(key.camelot)
            .font(.caption.weight(.semibold)).monospacedDigit()
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color(hue: key.hue, saturation: 0.55, brightness: 0.85), in: Capsule())
            .foregroundStyle(.black.opacity(0.8))
            .help(key.musicalName)
    }
}

struct QualityBadge: View {
    let quality: AudioQuality
    var body: some View {
        Text(quality.badge)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background((quality.isLowQuality ? Color.orange : Color.green).opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
            .foregroundStyle(quality.isLowQuality ? Color.orange : Color.green)
    }
}

struct StatusView: View {
    let row: TrackRow
    var body: some View {
        switch row.state {
        case .waiting: Text("Waiting").foregroundStyle(.tertiary)
        case .working: HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Downloading…") }
        case .done:
            if let t = row.track {
                switch t.status {
                case .downloaded: Label("Downloaded", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                case .previewOnly: Label("Preview only – Go+ needed", systemImage: "lock").foregroundStyle(.orange)
                case .externalDownload(let url):
                    Button("Get download") { NSWorkspace.shared.open(url) }.controlSize(.small)
                case .unavailable(let why):
                    Label(t.file != nil ? "Using your approved copy" : why, systemImage: t.file != nil ? "checkmark.circle" : "lock.fill")
                        .foregroundStyle(t.file != nil ? Color.secondary : Color.red).help(why)
                case .failed(let why): Label(why, systemImage: "exclamationmark.triangle").foregroundStyle(.red).help(why)
                }
            }
        }
    }
}
