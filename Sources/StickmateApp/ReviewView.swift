import StickmateCore
import SwiftUI

/// Copies found for locked tracks, waiting for your OK. Listen with ▶︎, then approve.
struct ReviewView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let strong = model.review.filter { $0.matches.first?.strong == true }.count
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("SoundCloud won't provide these tracks, so Stickmate found the same mix elsewhere.")
                    Text("Strong = same mix, same length. Listen with ▶︎ if you like, then Use This — or Wrong if it isn't the right song. Approved copies are marked “From YouTube”, so you know to buy them later.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    model.approveAllStrong()
                } label: {
                    Label(strong == 0 ? "No strong matches" : "Approve All \(strong) Strong", systemImage: "checkmark.seal")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(strong == 0 || model.approving)
            }
            .padding(14)
            Divider()
            List(model.review, id: \.track.id) { item in
                ReviewRow(track: item.track, match: item.matches[0], others: item.matches.count - 1)
            }
        }
    }
}

struct ReviewRow: View {
    @EnvironmentObject var model: AppModel
    let track: TrackRecord
    let match: MatchRecord
    let others: Int

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Artwork(id: track.id).frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("\(track.artist) – \(track.title)").font(.body.weight(.medium)).lineLimit(1)
                    let from = model.playlistNames(for: track)
                    if !from.isEmpty {
                        Label(from, systemImage: "music.note.list")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            .help("In your playlist\(from.contains(",") ? "s" : ""): \(from)")
                    }
                }
                HStack(spacing: 6) {
                    Image(systemName: match.strong ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(match.strong ? .green : .orange)
                    Text(match.title).lineLimit(1)
                    Text("· \(match.channel)").foregroundStyle(.secondary).lineLimit(1)
                }
                .font(.caption)
                HStack(spacing: 6) {
                    Text(lengthText)
                    if let note = match.note { Text("· \(note)").foregroundStyle(.orange) }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                model.togglePreview(match)
            } label: {
                if model.previewing == match.url && !model.previewPlaying {
                    ProgressView().controlSize(.mini).frame(width: 16)
                } else {
                    Image(systemName: model.previewing == match.url ? "stop.fill" : "play.fill").frame(width: 16)
                }
            }
            .help("Listen to this copy (nothing is saved)")
            if others > 0 {
                Button("Others…") { model.findElsewhereFor = track }.help("See the other matches")
            }
            Button("Wrong") { model.rejectMatches(for: track) }
                .help("None of these is right: don't download it. It stays locked in your playlist and Stickmate won't look for it again (Find… still works).")
                .disabled(model.working.contains(track.id))
            if model.working.contains(track.id) {
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Saving…").font(.caption).foregroundStyle(.secondary) }
                    .frame(width: 90)
            } else {
                Button("Use This") { model.use(match, for: track) }.buttonStyle(.borderedProminent)
            }
        }
        .padding(.vertical, 4)
    }

    private var lengthText: String {
        guard let d = match.durationSeconds else { return "length unknown" }
        let diff = Int((d - track.durationSeconds).rounded())
        return diff == 0 ? "same length as yours (\(track.lengthText))"
            : "\(abs(diff)) s \(diff > 0 ? "longer" : "shorter") than yours"
    }
}
