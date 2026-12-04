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
    @State private var selectedFolderID: String?
    @State private var folderSheet: GigFolderSheet?

    var body: some View {
        let ticks = usb.ticks(volume)
        let needed = usb.bytesNeeded(volume)
        let mode = usb.mode(volume)
        let folders = usb.folders(volume)
        let folder = folders.first { $0.id == selectedFolderID } ?? folders.first
        VStack(spacing: 0) {
            header(mode: mode)
            Divider()
            if !volume.isDeckCompatible && mode == .rekordbox {
                formatWarning
                Divider()
            }
            folderBar(folders, selected: folder)
            Divider()
            List {
                Section {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Search playlists", text: $query).textFieldStyle(.plain)
                        if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless) }
                    }
                    ForEach(model.syncedPlaylists.filter { PlaylistSearch.matches($0.title, query: query) }) { p in
                        Toggle(isOn: Binding(
                            get: { folder.map { usb.isTicked(p.id, in: $0.id, on: volume) } ?? ticks.contains(p.id) },
                            set: { _ in if let folder { usb.toggle(p.id, in: folder.id, on: volume) } else { usb.toggle(p.id, on: volume) } })) {
                            HStack {
                                Text(p.title)
                                if folder != nil {
                                    let elsewhere = folders.filter { $0.id != folder?.id && $0.playlistIDs.contains(p.id) }.map(\.name)
                                    if !elsewhere.isEmpty {
                                        Text("also in \(elsewhere.joined(separator: ", "))").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if usb.isOnStick(p, folder: folder, on: volume) {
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
                        Text(folder.map { "Playlists in “\($0.name)”" } ?? "Playlists for this stick")
                        Spacer()
                        presetsMenu(folder: folder)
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
            footer(needed: needed, ticked: ticks.count, folders: folders.count)
        }
        .navigationTitle(volume.name)
        .navigationSubtitle("\(volume.formatName) · \(volume.freeBytes.sizeText) free of \(volume.capacityBytes.sizeText)")
        .sheet(isPresented: Binding(get: { usb.stepNeedsSheet }, set: { if !$0 { usb.dismissStep() } })) {
            ScrollView { stepSheet.padding(20) }.frame(width: 560, height: 380)
        }
        .sheet(isPresented: $showSavePreset) { savePresetSheet(folder: folder) }
        .sheet(item: $folderSheet) { FolderNameSheet(sheet: $0, volume: volume, selected: $selectedFolderID) }
        .onChange(of: volume.id) { selectedFolderID = nil }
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

    /// Optional gig folders: none → a quiet "New Folder" offer; some → pick one, rename, reorder, delete.
    private func folderBar(_ folders: [GigFolder], selected: GigFolder?) -> some View {
        HStack(spacing: 8) {
            if folders.isEmpty {
                Image(systemName: "folder").foregroundStyle(.secondary)
                Text("Optional: put playlists in folders on the stick, like one per gig.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("New Folder…") { folderSheet = .new }
            } else {
                Image(systemName: "folder.fill").foregroundStyle(.secondary)
                Picker("Folder", selection: Binding(get: { selected?.id ?? "" }, set: { selectedFolderID = $0 })) {
                    ForEach(folders) { g in Text("\(g.name) (\(g.playlistIDs.count))").tag(g.id) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                if let selected {
                    Menu {
                        Button("Rename “\(selected.name)”…") { folderSheet = .rename(selected) }
                        Button("Move Left") { usb.moveFolder(selected.id, by: -1, on: volume) }.disabled(folders.first?.id == selected.id)
                        Button("Move Right") { usb.moveFolder(selected.id, by: 1, on: volume) }.disabled(folders.last?.id == selected.id)
                        Divider()
                        Button(folders.count == 1 ? "Delete Folder (back to no folders)" : "Delete “\(selected.name)”", role: .destructive) {
                            usb.deleteFolder(selected.id, on: volume)
                            selectedFolderID = nil
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize()
                    .help("Rename, move or delete this folder. Deleting it never deletes any music.")
                }
                Spacer()
                Button("New Folder…") { folderSheet = .new }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    private func presetsMenu(folder: GigFolder?) -> some View {
        Menu("Presets") {
            ForEach(usb.presets.keys.sorted(), id: \.self) { name in
                Button(name) { usb.applyPreset(name, to: volume, folder: folder?.id) }
            }
            if !usb.presets.isEmpty { Divider() }
            Button(folder.map { "Save “\($0.name)” as Preset…" } ?? "Save Ticks as Preset…") { newPresetName = ""; showSavePreset = true }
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
                let gigs = usb.folders(volume).map(\.name)
                Text(gigs.isEmpty ? """
                1. Open rekordbox and switch to EXPORT mode (the menu at the top left).
                2. In the tree on the left, open Playlists → Stickmate. You'll see a folder called “USB” with your ticked playlists.
                3. Find your stick “\(volume.name)” under Devices, and drag the “USB” folder onto it. Wait until rekordbox finishes exporting.
                4. Come back here and click Check the Stick.
                """ : """
                1. Open rekordbox and switch to EXPORT mode (the menu at the top left).
                2. In the tree on the left, open Playlists → Stickmate → USB. You'll see your folders: \(gigs.joined(separator: ", ")).
                3. Find your stick “\(volume.name)” under Devices, and drag each of those folders onto it, one at a time. Wait until rekordbox finishes each export.
                4. Come back here and click Check the Stick.
                On the decks, choose the USB, then Playlist, and you'll see your folders.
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
                Button("Close") { usb.step = .idle }.keyboardShortcut(.cancelAction)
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

    private func footer(needed: Int64, ticked: Int, folders: Int) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(ticked) playlist\(ticked == 1 ? "" : "s")\(folders > 0 ? " in \(folders) folder\(folders == 1 ? "" : "s")" : " ticked") · \(needed.sizeText) of music").font(.callout)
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

    private func savePresetSheet(folder: GigFolder?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Save these ticks as a preset").font(.headline)
            TextField("e.g. Black tie, House party", text: $newPresetName).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel") { showSavePreset = false }.keyboardShortcut(.cancelAction)
                Button("Save") { usb.savePreset(newPresetName, from: volume, folder: folder?.id); showSavePreset = false }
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

/// New gig folder, or renaming one.
enum GigFolderSheet: Identifiable {
    case new, rename(GigFolder)
    var id: String { if case .rename(let g) = self { g.id } else { "new" } }
}

/// Name a new gig folder, or rename one.
private struct FolderNameSheet: View {
    @ObservedObject var usb = USBModel.shared
    @Environment(\.dismiss) var dismiss
    let sheet: GigFolderSheet
    let volume: USBVolume
    @Binding var selected: String?
    @State private var name = ""

    private var renaming: GigFolder? { if case .rename(let g) = sheet { g } else { nil } }
    private var free: Bool { usb.folderNameFree(name, on: volume, except: renaming?.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(renaming == nil ? "New folder on “\(volume.name)”" : "Rename “\(renaming!.name)”").font(.headline)
            if renaming == nil {
                Text(usb.usesFolders(volume)
                     ? "Then tick the playlists that go in it."
                     : "Then tick the playlists that go in it. The playlists you've already ticked go into this first folder.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            TextField("e.g. Birmingham, Fred's party", text: $name).textFieldStyle(.roundedBorder).onSubmit(save)
            if !name.trimmingCharacters(in: .whitespaces).isEmpty && !free {
                Text("There's already a folder called that on this stick.").font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(renaming == nil ? "Create" : "Rename", action: save).keyboardShortcut(.defaultAction).disabled(!free)
            }
        }
        .padding(20).frame(width: 400)
        .onAppear { name = renaming?.name ?? "" }
    }

    private func save() {
        guard free else { return }
        if let g = renaming { usb.renameFolder(g.id, to: name, on: volume) } else { selected = usb.addFolder(name, on: volume).id }
        dismiss()
    }
}
