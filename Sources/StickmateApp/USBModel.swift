import AppKit
import Foundation
import StickmateCore
import SwiftUI

/// Everything the USB screen needs: plugged-in sticks, ticks per stick, presets, and the update flow.
@MainActor
final class USBModel: ObservableObject {
    static let shared = USBModel()

    enum Mode: String, CaseIterable, Identifiable {
        case rekordbox, folders
        var id: String { rawValue }
        var title: String { self == .rekordbox ? "Pioneer decks (via rekordbox)" : "Plain folders (other decks)" }
    }

    enum Step: Equatable {
        case idle
        case working(String)
        case confirmClear(leftovers: [String])
        case exportInRekordbox            // waiting for you to do the one rekordbox step
        case checked(ok: Bool, message: String)
        case failed(String)
    }

    @Published var volumes: [USBVolume] = []

    var stepNeedsSheet: Bool {
        switch step {
        case .confirmClear, .exportInRekordbox, .checked: true
        default: false
        }
    }

    func dismissStep() { step = .idle }
    @Published var contents: [String: USBContents] = [:]          // by volume id
    @Published var step: Step = .idle
    @Published var progress: (done: Int, total: Int)?

    @AppStorage("usbTicks") private var ticksJSON = "{}"           // volume key → [playlist IDs]
    @AppStorage("usbModes") private var modesJSON = "{}"
    @AppStorage("usbPresets") private var presetsJSON = "{}"       // name → [playlist IDs]
    @AppStorage("usbFolders") private var foldersJSON = "{}"       // volume key → [GigFolder] (optional)

    private init() {
        refreshVolumes()
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshVolumes() }
            }
        }
    }

    func refreshVolumes() {
        volumes = USBManager.removableVolumes()
        for v in volumes where contents[v.id] == nil { Task { await read(v) } }
        contents = contents.filter { k, _ in volumes.contains { $0.id == k } }
    }

    func read(_ v: USBVolume) async {
        contents[v.id] = await USBManager.read(v)
        // First time we see this stick: tick what's already on it.
        if storedTicks(v) == nil, let c = contents[v.id] {
            let onStick = c.playlistNames
            let ids = AppModel.shared.syncedPlaylists.filter { onStick.contains($0.title) }.map(\.id)
            setTicks(ids, for: v)
        }
    }

    // MARK: Ticks, modes, presets (remembered per stick)

    private func key(_ v: USBVolume) -> String { v.uuid ?? v.name }

    private func decode<T: Decodable>(_ s: String, _ t: T.Type) -> T? { try? JSONDecoder().decode(T.self, from: Data(s.utf8)) }
    private func encode<T: Encodable>(_ v: T) -> String { (try? String(decoding: JSONEncoder().encode(v), as: UTF8.self)) ?? "{}" }

    private func storedTicks(_ v: USBVolume) -> [String]? { decode(ticksJSON, [String: [String]].self)?[key(v)] }

    func ticks(_ v: USBVolume) -> Set<String> { Set(storedTicks(v) ?? []) }

    func setTicks(_ ids: [String], for v: USBVolume) {
        var all = decode(ticksJSON, [String: [String]].self) ?? [:]
        all[key(v)] = ids
        ticksJSON = encode(all)
        objectWillChange.send()
    }

    func toggle(_ playlistID: String, on v: USBVolume) {
        var t = ticks(v)
        if t.contains(playlistID) { t.remove(playlistID) } else { t.insert(playlistID) }
        setTicks(Array(t), for: v)
        if case .checked = step { step = .idle }
    }

    // MARK: Gig folders (optional: a stick with none works as plain ticks)

    func folders(_ v: USBVolume) -> [GigFolder] { decode(foldersJSON, [String: [GigFolder]].self)?[key(v)] ?? [] }

    func usesFolders(_ v: USBVolume) -> Bool { !folders(v).isEmpty }

    private func setFolders(_ f: [GigFolder], for v: USBVolume) {
        var all = decode(foldersJSON, [String: [GigFolder]].self) ?? [:]
        all[key(v)] = f.isEmpty ? nil : f
        foldersJSON = encode(all)
        // Keep the plain ticks equal to everything on the stick (sizes, "ticked" counts).
        if !f.isEmpty { setTicks(Array(Set(f.flatMap(\.playlistIDs))), for: v) } else { objectWillChange.send() }
        if case .checked = step { step = .idle }
    }

    /// Is this name free on this stick (ignoring the folder being renamed)?
    func folderNameFree(_ name: String, on v: USBVolume, except id: String? = nil) -> Bool {
        let n = name.trimmingCharacters(in: .whitespaces).lowercased()
        return !n.isEmpty && !folders(v).contains { $0.id != id && $0.name.lowercased() == n }
    }

    /// Makes a folder. The first one takes the playlists already ticked, so nothing is lost.
    @discardableResult
    func addFolder(_ name: String, on v: USBVolume) -> GigFolder {
        var f = folders(v)
        let new = GigFolder(name: name.trimmingCharacters(in: .whitespaces), playlistIDs: f.isEmpty ? orderedTicks(v) : [])
        f.append(new)
        setFolders(f, for: v)
        return new
    }

    func renameFolder(_ id: String, to name: String, on v: USBVolume) {
        setFolders(folders(v).map { g in var g = g; if g.id == id { g.name = name.trimmingCharacters(in: .whitespaces) }; return g }, for: v)
    }

    /// Deletes a folder. Deleting the last one goes back to plain ticks (keeping its playlists ticked).
    func deleteFolder(_ id: String, on v: USBVolume) {
        let f = folders(v)
        let rest = f.filter { $0.id != id }
        if rest.isEmpty, let last = f.first(where: { $0.id == id }) { setTicks(last.playlistIDs, for: v) }
        setFolders(rest, for: v)
    }

    func moveFolder(_ id: String, by offset: Int, on v: USBVolume) {
        var f = folders(v)
        guard let i = f.firstIndex(where: { $0.id == id }), f.indices.contains(i + offset) else { return }
        f.swapAt(i, i + offset)
        setFolders(f, for: v)
    }

    func isTicked(_ playlistID: String, in folderID: String, on v: USBVolume) -> Bool {
        folders(v).first { $0.id == folderID }?.playlistIDs.contains(playlistID) ?? false
    }

    func toggle(_ playlistID: String, in folderID: String, on v: USBVolume) {
        let order = AppModel.shared.syncedPlaylists.map(\.id)
        setFolders(folders(v).map { g in
            guard g.id == folderID else { return g }
            var g = g
            if g.playlistIDs.contains(playlistID) { g.playlistIDs.removeAll { $0 == playlistID } }
            else { g.playlistIDs = order.filter { $0 == playlistID || g.playlistIDs.contains($0) } }
            return g
        }, for: v)
    }

    /// What goes on this stick, with gig folders if it has any.
    func layout(_ v: USBVolume) -> USBLayout {
        let order = AppModel.shared.syncedPlaylists.map(\.id)
        let f = folders(v)
        if f.isEmpty { return .flat(orderedTicks(v)) }
        return .folders(f.map { g in var g = g; g.playlistIDs = order.filter(g.playlistIDs.contains); return g })
    }

    func mode(_ v: USBVolume) -> Mode {
        if let m = Mode(rawValue: decode(modesJSON, [String: String].self)?[key(v)] ?? "") { return m }
        // Default from the setup wizard's "Which decks?" answer.
        return UserDefaults.standard.string(forKey: "deckType") == "other" ? .folders : .rekordbox
    }

    func setMode(_ m: Mode, for v: USBVolume) {
        var all = decode(modesJSON, [String: String].self) ?? [:]
        all[key(v)] = m.rawValue
        modesJSON = encode(all)
        objectWillChange.send()
    }

    var presets: [String: [String]] { decode(presetsJSON, [String: [String]].self) ?? [:] }

    /// Saves the ticks (or, with gig folders, the playlists in `folderID`) as a preset.
    func savePreset(_ name: String, from v: USBVolume, folder folderID: String? = nil) {
        var p = presets
        p[name] = folderID.flatMap { id in folders(v).first { $0.id == id }?.playlistIDs } ?? orderedTicks(v)
        presetsJSON = encode(p)
        objectWillChange.send()
    }

    /// Ticks a preset's playlists (in `folderID` when the stick has gig folders).
    func applyPreset(_ name: String, to v: USBVolume, folder folderID: String? = nil) {
        guard let ids = presets[name] else { return }
        if let folderID, usesFolders(v) {
            let synced = Set(AppModel.shared.syncedPlaylists.map(\.id))
            setFolders(folders(v).map { g in var g = g; if g.id == folderID { g.playlistIDs = ids.filter(synced.contains) }; return g }, for: v)
        } else {
            setTicks(ids, for: v)
        }
    }

    func deletePreset(_ name: String) {
        var p = presets
        p[name] = nil
        presetsJSON = encode(p)
        objectWillChange.send()
    }

    /// Ticked playlists in sidebar order.
    func orderedTicks(_ v: USBVolume) -> [String] {
        let t = ticks(v)
        return AppModel.shared.syncedPlaylists.map(\.id).filter { t.contains($0) }
    }

    // MARK: Sizes

    func files(for playlistIDs: [String]) -> [URL] {
        let app = AppModel.shared
        return playlistIDs.flatMap { id in
            ((try? app.store.tracks(in: id)) ?? []).compactMap { $0.file.map { LibraryPaths.url(forFile: $0, musicDirectory: app.settings.musicDirectory) } }
        }
    }

    func bytesNeeded(_ v: USBVolume) -> Int64 { USBManager.bytesNeeded(trackFiles: files(for: orderedTicks(v))) }

    func plan(_ v: USBVolume) -> USBPlan {
        let names = layout(v).displayNames { id in AppModel.shared.playlists.first { $0.id == id }?.title }
        let c = contents[v.id]
        return USBPlan(ticked: names, onStick: (usesFolders(v) ? c?.playlistPaths : c?.playlistNames) ?? [])
    }

    /// Is this playlist on the stick already (in this gig folder, when there are folders)?
    func isOnStick(_ p: PlaylistRecord, folder: GigFolder?, on v: USBVolume) -> Bool {
        guard let c = contents[v.id] else { return false }
        if let folder { return c.playlistPaths.contains(USBContents.path(folder: folder.name, playlist: p.title)) }
        return c.playlistNames.contains(p.title)
    }

    // MARK: Update USB

    func update(_ v: USBVolume) {
        switch mode(v) {
        case .rekordbox: Task { await updateViaRekordbox(v) }
        case .folders: Task { await updateFolders(v) }
        }
    }

    /// 1) Make "Stickmate → USB" in rekordbox match the ticks. 2) Clear leftovers on the stick (asks first).
    /// 3) You export that folder in rekordbox. 4) Check.
    func updateViaRekordbox(_ v: USBVolume) async {
        guard RekordboxUpdater.isInstalled else { step = .failed("rekordbox 7 isn't installed."); return }
        guard v.isDeckCompatible else { step = .failed("This stick is \(v.formatName). The decks can't read that — format it as exFAT first."); return }
        if RekordboxUpdater.isRunning {
            step = .failed("Quit rekordbox first. Stickmate needs to set up the USB folder in rekordbox, then you'll open it again for the export.")
            return
        }
        step = .working("Setting up the USB folder in rekordbox…")
        let app = AppModel.shared
        let outcome = await RekordboxUpdater(store: app.store, musicDirectory: app.settings.musicDirectory)
            .update(rekordboxRunning: false, force: true, usb: layout(v))
        if case .failed(let why) = outcome { step = .failed(why); return }
        let p = plan(v)
        if p.needsClear, contents[v.id]?.hasRekordboxData == true {
            step = .confirmClear(leftovers: p.leftovers)
        } else {
            step = .exportInRekordbox
        }
    }

    func confirmClear(_ v: USBVolume) {
        do {
            try USBManager.clearRekordboxData(on: v)
            contents[v.id] = .empty
            step = .exportInRekordbox
        } catch {
            step = .failed("Couldn't clear the old rekordbox data: \(error.localizedDescription)")
        }
    }

    func openRekordbox() {
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/Applications/rekordbox 7/rekordbox.app"),
                                           configuration: NSWorkspace.OpenConfiguration())
    }

    /// After the export: does the stick hold exactly the ticked playlists?
    func check(_ v: USBVolume) async {
        step = .working("Checking the stick…")
        await read(v)
        let p = plan(v)
        if !p.toAdd.isEmpty {
            step = .checked(ok: false, message: usesFolders(v)
                ? "Not on the stick yet: \(p.toAdd.joined(separator: ", ")). In rekordbox, drag each folder from Stickmate → USB onto the stick, then check again."
                : "Not on the stick yet: \(p.toAdd.joined(separator: ", ")). Export the Stickmate → USB folder in rekordbox, then check again.")
        } else if !p.leftovers.isEmpty {
            step = .checked(ok: false, message: "Also on the stick (not ticked): \(p.leftovers.joined(separator: ", ")). Click Update USB again to clear them.")
        } else {
            let n = p.alreadyThere.count, folders = folders(v).count
            step = .checked(ok: true, message: folders > 0
                ? "The stick has your \(folders) folder\(folders == 1 ? "" : "s") with all \(n) playlist\(n == 1 ? "" : "s"). Ready for the decks."
                : "The stick has exactly your \(n) ticked playlist\(n == 1 ? "" : "s"). Ready for the decks.")
        }
    }

    func updateFolders(_ v: USBVolume) async {
        step = .working("Copying to the stick…")
        let app = AppModel.shared
        let entries: [(folder: String?, id: String)] = switch layout(v) {
        case .flat(let ids): ids.map { (nil, $0) }
        case .folders(let gs): gs.flatMap { g in g.playlistIDs.map { (g.name, $0) } }
        }
        let items: [PlainFolderExporter.Item] = entries.compactMap { e in
            guard let p = app.playlists.first(where: { $0.id == e.id }) else { return nil }
            let tracks = ((try? app.store.tracks(in: e.id)) ?? []).compactMap { t -> (URL, String, String, Double?, String?, Double)? in
                guard let f = t.file else { return nil }
                return (LibraryPaths.url(forFile: f, musicDirectory: app.settings.musicDirectory), t.artist, t.title, t.bpm, t.key?.musicalName, t.durationSeconds)
            }
            return .init(playlist: p.title, folder: e.folder, files: tracks)
        }
        do {
            let copied = try await Task.detached {
                try PlainFolderExporter.sync(items, to: v) { done, total in
                    Task { @MainActor in USBModel.shared.progress = (done, total) }
                }
            }.value
            progress = nil
            step = .checked(ok: true, message: "Done — \(items.count) playlist\(items.count == 1 ? "" : "s") in “Stickmate” on the stick (\(copied) file\(copied == 1 ? "" : "s") copied). A rekordbox.xml file is there too.")
        } catch {
            progress = nil
            step = .failed("Copying failed: \(error.localizedDescription)")
        }
    }

    func eject(_ v: USBVolume) {
        do {
            try USBManager.eject(v)
            step = .idle
            AppModel.shared.banner = "“\(v.name)” is safe to unplug."
        } catch {
            step = .failed("Couldn't eject — something is still using the stick (is rekordbox open?). \(error.localizedDescription)")
        }
    }

    func format(_ v: USBVolume, name: String) {
        step = .working("Formatting “\(v.name)” as exFAT…")
        Task {
            do {
                try await USBManager.formatExFAT(v, newName: name)
                step = .idle
                refreshVolumes()
            } catch {
                step = .failed("Formatting failed: \(error.localizedDescription)")
            }
        }
    }
}

extension Int64 {
    var sizeText: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .file) }
}
