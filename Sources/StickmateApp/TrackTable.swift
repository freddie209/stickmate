import StickmateCore
import SwiftUI
import UniformTypeIdentifiers

struct TrackTable: View {
    @EnvironmentObject var model: AppModel
    @State private var selection = Set<TrackRecord.ID>()
    @State private var sortOrder: [KeyPathComparator<TrackRecord>] = []

    private var rows: [TrackRecord] {
        sortOrder.isEmpty ? model.visibleTracks : model.visibleTracks.sorted(using: sortOrder)
    }

    private var positions: [String: Int] {
        Dictionary(model.visibleTracks.enumerated().map { ($1.id, $0 + 1) }, uniquingKeysWith: { a, _ in a })
    }

    var body: some View {
        let pos = positions
        Table(rows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("") { t in Artwork(id: t.id) }.width(34)
            TableColumn("#") { t in Text("\(pos[t.id] ?? 0)").monospacedDigit().foregroundStyle(.secondary) }.width(30)
            TableColumn("Title", value: \.title) { t in
                VStack(alignment: .leading, spacing: 1) {
                    Text(t.title).lineLimit(1)
                    if let note = t.note { Text(note).font(.caption).foregroundStyle(.orange).lineLimit(1) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                // Drop an audio file onto a SoundCloud track to use it for that track.
                // (Onto a file from this Mac: add the dropped files alongside it.)
                .dropDestination(for: URL.self) { urls, _ in
                    let files = urls.filter(\.isFileURL)
                    guard let f = files.first else { return false }
                    if t.isLocal { model.addLocalFiles(files) } else { model.attach(file: f, to: t) }
                    return true
                }
            }
            .width(min: 140, ideal: 220)
            TableColumn("Artist", value: \.artist) { t in Text(t.artist).lineLimit(1) }.width(min: 80, ideal: 130)
            TableColumn("BPM", value: \.sortBPM) { t in Text(t.bpmText).monospacedDigit() }.width(46)
            TableColumn("Key", value: \.sortKey) { t in if let k = t.key { KeyBadge(key: k) } }.width(46)
            TableColumn("Time", value: \.durationSeconds) { t in Text(t.lengthText).monospacedDigit().foregroundStyle(.secondary) }.width(46)
            TableColumn("Quality", value: \.sortQuality) { t in if let q = t.quality, t.hasFile { QualityBadge(quality: q) } }
                .width(min: 80, ideal: 104)
            TableColumn("Status") { t in TrackStatusView(track: t, working: model.working.contains(t.id)) }
                .width(min: 120, ideal: 190)
        }
        .contextMenu(forSelectionType: TrackRecord.ID.self) { ids in
            if ids.count == 1, let id = ids.first, let t = model.tracks.first(where: { $0.id == id }) {
                TrackMenu(track: t)
            }
            if case .playlist(let pid) = model.selection, !ids.isEmpty, !model.isMyMusicSelected {
                Divider()
                if pid == LocalFiles.playlistID {
                    Button(ids.count == 1 ? "Remove from Stickmate" : "Remove \(ids.count) from Stickmate") {
                        model.removeLocal(Array(ids))
                    }
                } else {
                    Button(ids.count == 1 ? "Remove from This Playlist (Stickmate Only)" : "Remove \(ids.count) from This Playlist (Stickmate Only)") {
                        model.removeFromPlaylistHere(Array(ids))
                    }
                }
            }
        }
 primaryAction: { ids in
            if let id = ids.first, let t = model.tracks.first(where: { $0.id == id }) { model.reveal(t) }
        }
        .onDeleteCommand {
            if case .playlist = model.selection, !selection.isEmpty { model.removeFromPlaylistHere(Array(selection)) }
        }
    }
}

struct TrackMenu: View {
    @EnvironmentObject var model: AppModel
    let track: TrackRecord
    var body: some View {
        if track.hasFile { Button("Show in Finder") { model.reveal(track) } }
        if !track.isLocal {
            Button("Open on SoundCloud") { model.open(track.url) }
            soundCloudItems
        }
        Divider()
        Button("Find to Buy on Beatport") {
            let q = "\(track.artist) \(track.title)".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            model.open("https://www.beatport.com/search?q=\(q)")
        }
        Button("Find to Buy on Bandcamp") {
            let q = "\(track.artist) \(track.title)".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            model.open("https://bandcamp.com/search?q=\(q)")
        }
    }

    @ViewBuilder private var soundCloudItems: some View {
        Divider()
        if track.isLocked || track.quality?.origin == .youtube {
            Button("Find Elsewhere…") { model.findElsewhereFor = track }
        }
        if let ext = track.externalDownloadURL { Button("Open Download Page") { model.open(ext) } }
        Button("Attach a File…") { model.chooseFileToAttach(for: track) }
        if !track.hasFile { Button("Try Again") { model.retry(track) } }
        if track.removedAt != nil, track.hasFile {
            Button("Delete Now", role: .destructive) { model.deleteRemovedNow(track) }
        }
    }
}

struct TrackStatusView: View {
    @EnvironmentObject var model: AppModel
    let track: TrackRecord
    let working: Bool

    var body: some View {
        if working {
            HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Downloading…").foregroundStyle(.secondary) }
        } else if let removedAt = track.removedAt, track.hasFile {
            let left = max(0, model.removedBinDays - Int(Date().timeIntervalSince(removedAt) / 86_400))
            Label("Removed · deleted in \(left) day\(left == 1 ? "" : "s")", systemImage: "trash").foregroundStyle(.secondary)
        } else if track.goneFromSoundCloud, track.hasFile {
            Label("Gone from SoundCloud – kept", systemImage: "exclamationmark.icloud").foregroundStyle(.orange)
        } else if track.hasFile {
            switch track.quality?.origin {
            case .youtube?: Label("From YouTube", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                    .help("A copy you approved because SoundCloud wouldn't provide this track. Worth buying properly.")
            case .bandcamp?: Label("From Bandcamp", systemImage: "checkmark.circle").foregroundStyle(.secondary)
            case .attached? where track.isLocal: Label("From this Mac", systemImage: "laptopcomputer").foregroundStyle(.secondary)
            case .attached?: Label("Your file", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            default: Label("Downloaded", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            }
        } else {
            switch track.status {
            case .previewOnly, .unavailable:
                HStack(spacing: 6) {
                    Image(systemName: "lock.fill").foregroundStyle(.orange)
                    Text(track.status == .previewOnly ? "Preview only" : "Protected").foregroundStyle(.secondary)
                    Button("Find…") { model.findElsewhereFor = track }.controlSize(.small)
                }
                .help(track.status.label)
            case .externalDownload(let url):
                HStack(spacing: 6) {
                    Button("Get Download") { NSWorkspace.shared.open(url) }.controlSize(.small)
                    Text("then drop the file here").font(.caption).foregroundStyle(.secondary)
                }
            case .failed(let why) where why == "Not downloaded yet":
                Text("Waiting").foregroundStyle(.tertiary)
            case .failed(let why):
                Label(why, systemImage: "exclamationmark.triangle").foregroundStyle(.red).lineLimit(1).help(why)
            case .downloaded:
                Text("File missing").foregroundStyle(.red)
            }
        }
    }
}

struct Artwork: View {
    let id: String
    var body: some View {
        let url = Media.thumbnailURL(for: id)
        Group {
            if let img = NSImage(contentsOf: url) {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
            } else {
                Rectangle().fill(.quaternary).overlay(Image(systemName: "music.note").font(.caption2).foregroundStyle(.tertiary))
            }
        }
        .frame(width: 26, height: 26)
        .clipShape(RoundedRectangle(cornerRadius: 3))
    }
}

struct KeyBadge: View {
    let key: MusicalKey
    var body: some View {
        Text(key.camelot)
            .font(.caption.weight(.semibold)).monospacedDigit()
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color(hue: key.hue, saturation: 0.55, brightness: 0.88), in: Capsule())
            .foregroundStyle(.black.opacity(0.8))
            .help("\(key.musicalName) — mixes with \(key.compatible.dropFirst().map(\.camelot).joined(separator: ", "))")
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
            .help(quality.isLowQuality ? "Worth buying in better quality" : "Good quality")
    }
}

// Sort keys for table columns.
extension TrackRecord {
    var sortBPM: Double { bpm ?? 0 }
    var sortKey: String { key.map { String(format: "%02d%@", $0.number, $0.isMajor ? "B" : "A") } ?? "99" }
    var sortQuality: Int {
        guard let q = quality else { return -1 }
        return q.isLossless ? 10_000 : (q.kbps ?? 0)
    }
}
