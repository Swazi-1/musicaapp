import SwiftUI
import UIKit

// MARK: - Settings row

/// Settings → Search: opens Lyrics Search and says how many songs are indexed.
struct LyricsSearchRow: View {
    @Environment(Player.self) private var player

    var body: some View {
        let index = LyricsIndex.shared
        HStack(spacing: 14) {
            IconTile(systemImage: "text.magnifyingglass", colors: [.teal, .blue])
            VStack(alignment: .leading, spacing: 2) {
                Text("Lyrics Search").foregroundStyle(.primary)
                Text(index.running ? "Indexing \(index.done) of \(index.total)"
                     : "\(index.indexedCount(player.tracks)) of \(player.tracks.count) songs indexed")
                    .font(.footnote).foregroundStyle(.secondary).contentTransition(.numericText())
            }
            Spacer()
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 22, style: .continuous))
        .contentShape(.rect)
        .task { await index.load() }
    }
}

// MARK: - Lyrics Search screen

/// Apple style: what it does, how many songs are indexed, and one button to index the rest.
struct LyricsSearchView: View {
    @Environment(Player.self) private var player

    var body: some View {
        let index = LyricsIndex.shared
        let missing = index.missing(player.tracks)
        Form {
            Section {
                LabeledContent("Songs Indexed") {
                    Text("\(index.indexedCount(player.tracks)) of \(player.tracks.count)").contentTransition(.numericText())
                }
                if index.running {
                    Button { index.showSheet = true } label: {
                        HStack {
                            Text("Indexing \(index.done) of \(index.total)…")
                            Spacer()
                            ProgressView()
                        }
                    }
                } else if !missing.isEmpty {
                    Button(missing.count == 1 ? "Index 1 Song" : "Index \(missing.count) Songs") { index.index(missing) }
                }
            } footer: {
                Text("Find a song by typing a line from its lyrics in the search field. Indexing gets each song's lyrics once and saves them, so search works offline. Uses \(index.bytes.formatted(.byteCount(style: .file))).")
            }
        }
        .navigationTitle("Lyrics Search")
        .navigationBarTitleDisplayMode(.inline)
        .animation(.default, value: index.running)
        .task { await index.load() }
        .sheet(isPresented: Binding(get: { index.showSheet }, set: { index.showSheet = $0 })) { IndexSheet() }
    }
}

// MARK: - Index sheet

/// The glass sheet: percent and progress while indexing, then how many songs and the space used, then it closes.
private struct IndexSheet: View {
    @Environment(Player.self) private var player
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let index = LyricsIndex.shared
        let share = index.total > 0 ? Double(index.done) / Double(index.total) : 0
        VStack(spacing: 14) {
            if index.finished {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 46))
                    .foregroundStyle(.green)
                    .symbolEffect(.bounce, value: index.finished)
                Text("\(index.indexedCount(player.tracks)) songs indexed").font(.title3.bold())
                Text("\(index.bytes.formatted(.byteCount(style: .file))) used").foregroundStyle(.secondary)
            } else {
                Text("Indexing Lyrics").font(.title3.bold())
                Text(share.formatted(.percent.precision(.fractionLength(0))))
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(.smooth, value: index.done)
                ProgressView(value: share)
                    .tint(.pulse)
                    .animation(.smooth, value: index.done)
                Text("\(index.done) of \(index.total) songs")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
                Button("Stop") { index.stop() }
                    .buttonStyle(.glass)
                    .controlSize(.large)
            }
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .presentationDetents([.height(300)])
        .interactiveDismissDisabled(index.running)
        // Keep the screen on while indexing (leaving the app pauses it, coming back carries on).
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .onChange(of: phase) { _, p in
            if p == .background, index.running {
                index.pause()
            } else if p == .active, index.paused {
                Task {
                    while index.running { try? await Task.sleep(for: .milliseconds(100)) }
                    let left = index.missing(player.tracks)
                    if left.isEmpty {
                        index.completeFromPause()
                    } else {
                        index.index(left)
                    }
                }
            }
        }
        .task(id: index.finished) {
            guard index.finished else { return }
            Haptic.success()
            try? await Task.sleep(for: .seconds(1.8))
            if !Task.isCancelled { index.showSheet = false }
        }
    }
}
