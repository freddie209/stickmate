import StickmateCore
import SwiftUI

/// First-launch setup: 7 short steps, every one with a sensible default.
struct SetupWizard: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("setupDone") private var setupDone = false
    @AppStorage("deckType") private var deckType = DeckType.oneLibrary.rawValue
    @State private var step = 0
    @State private var showSignIn = false
    @State private var rekordboxCheck = RekordboxCheck.current()

    private let steps = ["Welcome", "Music folder", "SoundCloud", "Spotify", "Your decks", "Playlists", "Done"]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(steps.indices, id: \.self) { i in
                    Capsule().fill(i <= step ? Color.accentColor : Color.secondary.opacity(0.25)).frame(height: 4)
                }
            }
            .padding(.horizontal, 28).padding(.top, 22)

            Group {
                switch step {
                case 0: welcome
                case 1: musicFolder
                case 2: soundcloud
                case 3: spotify
                case 4: decks
                case 5: playlists
                default: done
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(28)

            Divider()
            HStack {
                if step > 0 && step < steps.count - 1 { Button("Back") { step -= 1 } }
                Spacer()
                Text("Step \(step + 1) of \(steps.count)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if step < steps.count - 1 {
                    Button(nextLabel) { step += 1 }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                } else {
                    Button("Start Using Stickmate") { finish() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                }
            }
            .padding(16)
        }
        .frame(width: 620, height: 520)
        .sheet(isPresented: $showSignIn) {
            SignInView(onToken: { model.tokenCaptured($0, profile: $1); showSignIn = false }, onCancel: { showSignIn = false })
        }
    }

    private var nextLabel: String {
        switch step {
        case 0: "Get Started"
        case 2 where !model.signedIn: "Skip for Now"
        case 3: "Skip — Maybe Later"
        default: "Continue"
        }
    }

    // MARK: Steps

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "music.note.list").font(.system(size: 54)).foregroundStyle(Color.accentColor)
            Text("Welcome to Stickmate").font(.largeTitle.weight(.bold))
            Text("Stickmate keeps your SoundCloud playlists downloaded on this Mac, keeps them up to date, puts them in rekordbox, and gets the ones you pick onto a USB stick for the decks.")
                .font(.title3).fixedSize(horizontal: false, vertical: true)
            Text("Setup takes about two minutes. Every choice can be changed later in Settings.").foregroundStyle(.secondary)
        }
    }

    private var musicFolder: some View {
        VStack(alignment: .leading, spacing: 14) {
            title("Where should your music go?", "folder")
            Text("Every downloaded track is stored here once, however many playlists it's in.").foregroundStyle(.secondary)
            HStack {
                Text(model.musicFolder).font(.body.monospaced()).lineLimit(1).truncationMode(.middle)
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                Button("Change…") {
                    let p = NSOpenPanel()
                    p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
                    if p.runModal() == .OK, let u = p.url { model.musicFolder = u.path; model.settingsChanged() }
                }
            }
            Text("The suggested folder (Music → Stickmate) is a good choice. About 9 MB per track.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var soundcloud: some View {
        VStack(alignment: .leading, spacing: 14) {
            title("Connect SoundCloud", "cloud")
            Text("Signing in lets Stickmate see your playlists and likes, and get the best quality your account allows (Go+ gets higher quality). You sign in on SoundCloud's own page — Stickmate never sees your password.")
                .fixedSize(horizontal: false, vertical: true)
            if model.signedIn {
                Label("Connected to SoundCloud", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.title3)
            } else {
                Button { showSignIn = true } label: { Label("Sign In to SoundCloud", systemImage: "person.crop.circle.badge.plus") }
                    .controlSize(.large).buttonStyle(.borderedProminent)
                Text("You can skip this: public playlists still work, just at lower quality.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var spotify: some View {
        VStack(alignment: .leading, spacing: 14) {
            title("Spotify (optional)", "arrow.left.arrow.right")
            Text("Stickmate can keep matching SoundCloud and Spotify playlists in step. It's off by default — SoundCloud is the main source, and nothing on Spotify is changed unless you turn this on.")
                .fixedSize(horizontal: false, vertical: true)
            Text("You can switch it on any time in Settings → Spotify.").foregroundStyle(.secondary)
        }
    }

    private var decks: some View {
        VStack(alignment: .leading, spacing: 12) {
            title("Which decks do you play on?", "dial.medium")
            Picker("", selection: $deckType) {
                ForEach(DeckType.allCases) { t in
                    VStack(alignment: .leading) {
                        Text(t.title)
                        Text(t.detail).font(.caption).foregroundStyle(.secondary)
                    }
                    .tag(t.rawValue)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            if DeckType(rawValue: deckType)?.needsRekordbox == true {
                Divider()
                rekordboxStatus
            }
        }
        .onAppear { rekordboxCheck = RekordboxCheck.current() }
    }

    @ViewBuilder
    private var rekordboxStatus: some View {
        switch rekordboxCheck {
        case .ok(let v):
            Label("rekordbox \(v) is installed — perfect.", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .tooOld(let v):
            VStack(alignment: .leading, spacing: 6) {
                Label("rekordbox \(v) is too old — these decks need rekordbox 7.2.11 or newer.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                installHelp
            }
        case .missing:
            VStack(alignment: .leading, spacing: 6) {
                Label("rekordbox isn't installed yet. It's free, and it's what writes USB sticks the decks can read.", systemImage: "info.circle")
                installHelp
            }
        }
    }

    private var installHelp: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("1. Click Download rekordbox, then download rekordbox 7 for Mac.\n2. Open the downloaded file and follow the installer.\n3. Open rekordbox once, make a free account, then quit it.\n4. Come back here and click Check Again.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Download rekordbox") { model.open("https://rekordbox.com/en/download/") }
                Button("Check Again") { rekordboxCheck = RekordboxCheck.current() }
            }
        }
    }

    private var playlists: some View {
        VStack(alignment: .leading, spacing: 14) {
            title("Choose your playlists", "checklist")
            Text("Next you'll see all your SoundCloud playlists. Tick the ones you want on this Mac — nothing downloads until you click Done.")
                .fixedSize(horizontal: false, vertical: true)
            Text("You can also add any public playlist by its link, and change your choices any time with Manage Playlists (⇧⌘M).")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var done: some View {
        VStack(alignment: .leading, spacing: 14) {
            title("You're all set", "checkmark.seal")
            VStack(alignment: .leading, spacing: 8) {
                Label("Stickmate syncs when it opens and when your Mac wakes.", systemImage: "arrow.triangle.2.circlepath")
                Label("Closing the window keeps it in the menu bar (🎵).", systemImage: "menubar.rectangle")
                Label("Plug in a USB stick to pick what goes on it.", systemImage: "externaldrive")
                if DeckType(rawValue: deckType)?.needsRekordbox == true {
                    Label("Your playlists appear in rekordbox in a folder called Stickmate.", systemImage: "opticaldisc")
                }
            }
            if model.loginItemAvailable {
                Toggle("Open Stickmate automatically when I log in", isOn: $model.openAtLogin)
                    .onChange(of: model.openAtLogin) { model.applyLoginItem() }
            }
        }
    }

    private func title(_ t: String, _ icon: String) -> some View {
        Label(t, systemImage: icon).font(.title.weight(.semibold))
    }

    private func finish() {
        setupDone = true
        model.updateRekordbox = DeckType(rawValue: deckType)?.needsRekordbox ?? true
        model.applyLoginItem()
        model.showSetup = false
        model.showManage = true
    }
}

enum DeckType: String, CaseIterable, Identifiable {
    case oneLibrary, olderPioneer, other
    var id: String { rawValue }
    var title: String {
        switch self {
        case .oneLibrary: "OPUS-QUAD, XDJ-AZ, CDJ-3000X or OMNIS-DUO"
        case .olderPioneer: "Older Pioneer / AlphaTheta (CDJ-3000, CDJ-2000NXS2, XDJ-RX, XDJ-XZ…)"
        case .other: "Something else (Denon, Traktor, Serato, a laptop…)"
        }
    }
    var detail: String {
        switch self {
        case .oneLibrary: "Uses rekordbox's newest USB format. Stickmate goes through rekordbox (free)."
        case .olderPioneer: "Also via rekordbox, which writes the format these decks read."
        case .other: "Plain folders of files, one per playlist, plus a rekordbox XML file. No rekordbox needed."
        }
    }
    var needsRekordbox: Bool { self != .other }
}

enum RekordboxCheck: Equatable {
    case ok(String), tooOld(String), missing

    static func current() -> RekordboxCheck {
        let fm = FileManager.default
        let apps = ((try? fm.contentsOfDirectory(atPath: "/Applications")) ?? []).filter { $0.lowercased().hasPrefix("rekordbox") }
        let versions = apps.compactMap { dir -> String? in
            let plist = "/Applications/\(dir)/rekordbox.app/Contents/Info.plist"
            return (NSDictionary(contentsOfFile: plist)?["CFBundleShortVersionString"] as? String)
        }
        guard let best = versions.max(by: { $0.compare($1, options: .numeric) == .orderedAscending }) else { return .missing }
        let short = best.split(separator: ".").prefix(3).joined(separator: ".")
        return best.compare("7.2.11", options: .numeric) == .orderedAscending ? .tooOld(short) : .ok(short)
    }
}
