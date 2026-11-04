import StickmateCore
import SwiftUI

/// Review copies of a locked track found elsewhere. Nothing is saved until you click "Use This".
struct FindElsewhereView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    let track: TrackRecord

    @State private var offered: [AltSourceFinder.Result] = []
    @State private var rejected: [AltSourceFinder.Result] = []
    @State private var searching = true
    @State private var saving: String?
    @State private var error: String?
    @State private var showRejected = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Find elsewhere").font(.title2.weight(.semibold))
                Text("\(track.artist) – \(track.title) · \(track.lengthText)").font(.headline)
                Text("SoundCloud won't provide this track. These are copies of the same mix at the same length. Listen first — nothing is saved until you click Use This. It'll be marked “From YouTube” so you know to buy it properly later.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            Divider()
            Group {
                if searching {
                    ProgressView("Searching…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error {
                    Text(error).foregroundStyle(.red).padding().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        if offered.isEmpty {
                            Text("No safe match found. Every result was a different mix, a different length, or altered audio.")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(offered, id: \.candidate.url) { r in candidateRow(r) }
                        if !rejected.isEmpty {
                            DisclosureGroup("\(rejected.count) results rejected", isExpanded: $showRejected) {
                                ForEach(rejected, id: \.candidate.url) { r in
                                    VStack(alignment: .leading) {
                                        Text(r.candidate.title).lineLimit(1)
                                        if case .rejected(let why) = r.verdict { Text(why).font(.caption).foregroundStyle(.secondary) }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity)
            Divider()
            HStack {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(12)
        }
        .frame(width: 640, height: 540)
        .task {
            do {
                (offered, rejected) = try await model.engine.findElsewhere(trackID: track.id)
            } catch {
                self.error = model.friendly(error)
            }
            searching = false
        }
    }

    private func candidateRow(_ r: AltSourceFinder.Result) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: r.verdict == .strong ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(r.verdict == .strong ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(r.candidate.title).lineLimit(2)
                HStack(spacing: 6) {
                    Text(r.candidate.channel)
                    if let d = r.candidate.durationSeconds {
                        Text("· \(Int(d) / 60):\(String(format: "%02d", Int(d) % 60))")
                        let diff = Int((d - track.durationSeconds).rounded())
                        Text(diff == 0 ? "(same length)" : "(\(diff > 0 ? "+" : "")\(diff) s)")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
                if case .possible(let why) = r.verdict { Text(why).font(.caption).foregroundStyle(.orange) }
            }
            Spacer()
            Button("Preview") { model.open(r.candidate.url) }
            Button(saving == r.candidate.url ? "Saving…" : "Use This") {
                saving = r.candidate.url
                Task {
                    try? await model.engine.attach(candidate: r.candidate, toTrack: track.id)
                    model.reload()
                    model.scheduleRekordboxUpdate()
                    saving = nil
                    dismiss()
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(saving != nil)
        }
        .padding(.vertical, 4)
    }
}
