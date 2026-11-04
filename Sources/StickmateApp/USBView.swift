import StickmateCore
import SwiftUI

/// The gig-prep screen: tick the playlists you want on this stick, then Update USB.
struct USBView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var usb = USBModel.shared
    let volume: USBVolume

    @State private var newPresetName = ""
    @State private var showSavePreset = false
    @State private var showFormat = false
    @State private var formatConfirm = ""
    @State private var query = ""

    var body: some View {
        let ticks = usb.ticks(volume)
        let needed = usb.bytesNeeded(volume)
        let mode = usb.mode(volume)
        VStack(spacing: 0) {
            header(mode: mode)
            Divider()
            if !volume.isDeckCompatible && mode == .rekordbox {
                formatWarning
                Divider()
            }
            List {
                Section {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Search playlists", text: $query).textFieldStyle(.plain)
                        if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless) }
                    }
                    ForEach(model.syncedPlaylists.filter { PlaylistSearch.matches($0.title, query: query) }) { p in
                        Toggle(isOn: Binding(get: { ticks.contains(p.id) }, set: { _ in usb.toggle(p.id, on: volume) })) {
                            HStack {
                                Text(p.title)
                                Spacer()
                                if usb.contents[volume.id]?.playlistNames.contains(p.title) == true {
                                    Text("on the stick").font(.caption).foregroundStyle(.green)
                                }
                                let ready = usb.files(for: [p.id]).count
                                Text("\(ready == p.trackCount ? "\(ready) tracks" : "\(ready) of \(p.trackCount) ready") · \(USBManager.bytesNeeded(trackFiles: usb.files(for: [p.id])).sizeText)")
                                    .help(ready == p.trackCount ? "" : "\(p.trackCount - ready) track(s) have no file yet (locked or not downloaded), so they can't go on the stick.")
                                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                } header: {
                    HStack {
                        Text("Playlists for this stick")
                        Spacer()
                        presetsMenu
                    }
                }
                let leftovers = usb.plan(volume).leftovers
                if mode == .rekordbox, !leftovers.isEmpty {
                    Section("On the stick from last time (will be removed)") {
                        ForEach(leftovers, id: \.self) { Text($0).foregroundStyle(.secondary) }
                    }
                }
            }
            Divider()
            stepView
            Divider()
            footer(needed: needed, ticked: ticks.count)
        }
        .navigationTitle(volume.name)
        .navigationSubtitle("\(volume.formatName) · \(volume.freeBytes.sizeText) free of \(volume.capacityBytes.sizeText)")
        .sheet(isPresented: Binding(get: { usb.stepNeedsSheet }, set: { if !$0 { usb.dismissStep() } })) {
            ScrollView { stepSheet.padding(20) }.frame(width: 560, height: 380)
        }
        .sheet(isPresented: $showSavePreset) { savePresetSheet }
        .sheet(isPresented: $showFormat) { formatSheet }
        .task(id: volume.id) { await usb.read(volume) }
    }

    // MARK: Pieces

    private func header(mode: USBModel.Mode) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "externaldrive.fill").font(.largeTitle).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(volume.name).font(.title2.weight(.semibold))
                if let c = usb.contents[volume.id], c.hasRekordboxData {
                    let n = c.playlistNames.count
                    Text("rekordbox library on the stick: \(n) playlist\(n == 1 ? "" : "s"), \(c.trackCount) track\(c.trackCount == 1 ? "" : "s")")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("No rekordbox library on this stick yet").font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Picker("For", selection: Binding(get: { mode }, set: { usb.setMode($0, for: volume) })) {
                ForEach(USBModel.Mode.allCases) { Text($0.title).tag($0) }
            }
            .frame(width: 300)
        }
        .padding(14)
    }

    private var formatWarning: some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text("This stick is \(volume.formatName), which Pioneer decks can't read. Format it as exFAT to use it (this erases it).")
            Spacer()
            Button("Format as exFAT…") { showFormat = true }
        }
        .padding(10).background(.orange.opacity(0.12))
    }

    private var presetsMenu: some View {
        Menu("Presets") {
            ForEach(usb.presets.keys.sorted(), id: \.self) { name in
                Button(name) { usb.applyPreset(name, to: volume) }
            }
            if !usb.presets.isEmpty { Divider() }
            Button("Save Ticks as Preset…") { newPresetName = ""; showSavePreset = true }
            if !usb.presets.isEmpty {
                Menu("Delete Preset") {
                    ForEach(usb.presets.keys.sorted(), id: \.self) { name in Button(name) { usb.deletePreset(name) } }
                }
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    /// One-line status under the list (working / failed). The bigger steps open as a sheet.
    @ViewBuilder
    private var stepView: some View {
        switch usb.step {
        case .working(let what):
            HStack {
                ProgressView().controlSize(.small)
                Text(what)
                if let p = usb.progress { Text("\(p.done) of \(p.total)").monospacedDigit().foregroundStyle(.secondary) }
                Spacer()
            }
            .padding(12)
        case .failed(let why):
            HStack {
                Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                Text(why).lineLimit(3)
                Spacer()
                Button("OK") { usb.step = .idle }
            }
            .padding(12)
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var stepSheet: some View {
        switch usb.step {
        case .idle, .working, .failed:
            EmptyView()
        case .working(let what):
            HStack {
                ProgressView().controlSize(.small)
                Text(what)
                if let p = usb.progress { Text("\(p.done) of \(p.total)").monospacedDigit().foregroundStyle(.secondary) }
                Spacer()
            }
            .padding(12)
        case .confirmClear(let leftovers):
            VStack(alignment: .leading, spacing: 8) {
                Text("Clear the old rekordbox data on “\(volume.name)” first?").font(.headline)
                Text("So the stick ends up with exactly your ticks, Stickmate removes what rekordbox put on it last time (\(leftovers.count) playlist\(leftovers.count == 1 ? "" : "s") you've unticked, e.g. \(leftovers.prefix(3).joined(separator: ", "))). Only rekordbox's own folders (PIONEER and Contents) are removed — any other files on the stick stay. rekordbox then copies your ticked playlists fresh.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Cancel") { usb.step = .idle }
                    Button("Clear and Continue", role: .destructive) { usb.confirmClear(volume) }.buttonStyle(.borderedProminent)
                }
            }
            .padding(12)
        case .exportInRekordbox:
            VStack(alignment: .leading, spacing: 8) {
                Text("One step in rekordbox").font(.headline)
                Text("""
                1. Open rekordbox and switch to EXPORT mode (the menu at the top left).
                2. In the tree on the left, open Playlists → Stickmate. You'll see a folder called “USB” with your ticked playlists.
                3. Find your stick “\(volume.name)” under Devices, and drag the “USB” folder onto it. Wait until rekordbox finishes exporting.
                4. Come back here and click Check the Stick.
                """)
                .font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                HStack {
                    Button("Open rekordbox") { usb.openRekordbox() }
                    Spacer()
                    Button("Check the Stick") { Task { await usb.check(volume) } }.buttonStyle(.borderedProminent)
                }
            }
            .padding(12)
        case .checked(let ok, let message):
            HStack {
                Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill").foregroundStyle(ok ? .green : .orange)
                Text(message).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if ok { Button("Eject") { usb.eject(volume) }.buttonStyle(.borderedProminent) }
                else if usb.mode(volume) == .rekordbox { Button("Check Again") { Task { await usb.check(volume) } } }
            }
            .padding(12)
        case .failed(let why):
            HStack {
                Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                Text(why).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("OK") { usb.step = .idle }
            }
            .padding(12)
        }
    }

    private func footer(needed: Int64, ticked: Int) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(ticked) playlist\(ticked == 1 ? "" : "s") ticked · \(needed.sizeText) of music").font(.callout)
                let fits = needed < volume.freeBytes + (usb.contents[volume.id]?.hasRekordboxData == true ? volume.capacityBytes / 2 : 0)
                Text(fits ? "\(volume.freeBytes.sizeText) free on the stick" : "That's more than fits on this stick")
                    .font(.caption).foregroundStyle(fits ? Color.secondary : Color.red)
            }
            Spacer()
            Button("Eject") { usb.eject(volume) }
            Button("Update USB") { usb.update(volume) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(isBusy)
        }
        .padding(14)
    }

    private var isBusy: Bool { if case .working = usb.step { true } else { false } }

    private var savePresetSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Save these ticks as a preset").font(.headline)
            TextField("e.g. Black tie, House party", text: $newPresetName).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel") { showSavePreset = false }.keyboardShortcut(.cancelAction)
                Button("Save") { usb.savePreset(newPresetName, from: volume); showSavePreset = false }
                    .keyboardShortcut(.defaultAction).disabled(newPresetName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20).frame(width: 380)
    }

    private var formatSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Format “\(volume.name)” as exFAT?").font(.headline)
            Text("This erases EVERYTHING on the stick — every file, not just music. It can't be undone. Type the stick's name to confirm.")
                .foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            TextField(volume.name, text: $formatConfirm).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel") { showFormat = false; formatConfirm = "" }.keyboardShortcut(.cancelAction)
                Button("Erase and Format", role: .destructive) {
                    showFormat = false
                    usb.format(volume, name: volume.name)
                    formatConfirm = ""
                }
                .disabled(formatConfirm != volume.name)
            }
        }
        .padding(20).frame(width: 420)
    }
}
