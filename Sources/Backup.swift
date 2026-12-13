import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Full backup to a folder the user picks (iCloud Drive, On My iPhone, …)

/// What a Pulse Backup folder contains. Small enough to read before restoring.
struct BackupManifest: Codable, Sendable {
    var version: String
    var created: Date
    var songs: Int
    var lyrics: Int
    var skipped: Int
    var bytes: Int64
    var hasStats: Bool
    var hasFavorites: Bool

    private enum CodingKeys: String, CodingKey {
        case version, created, songs, lyrics, skipped, bytes, hasStats, hasFavorites
    }

    init(version: String, created: Date, songs: Int, lyrics: Int, skipped: Int,
         bytes: Int64, hasStats: Bool, hasFavorites: Bool) {
        self.version = version
        self.created = created
        self.songs = songs
        self.lyrics = lyrics
        self.skipped = skipped
        self.bytes = bytes
        self.hasStats = hasStats
        self.hasFavorites = hasFavorites
    }

    // Read every field as optional, so a backup made by another version still opens.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? "2.1.2"
        created = try c.decodeIfPresent(Date.self, forKey: .created) ?? .now
        songs = try c.decodeIfPresent(Int.self, forKey: .songs) ?? 0
        lyrics = try c.decodeIfPresent(Int.self, forKey: .lyrics) ?? 0
        skipped = try c.decodeIfPresent(Int.self, forKey: .skipped) ?? 0
        bytes = try c.decodeIfPresent(Int64.self, forKey: .bytes) ?? 0
        hasStats = try c.decodeIfPresent(Bool.self, forKey: .hasStats) ?? false
        hasFavorites = try c.decodeIfPresent(Bool.self, forKey: .hasFavorites) ?? false
    }

    static func load(from folder: URL) throws -> BackupManifest {
        let f = folder.appendingPathComponent("manifest.json", isDirectory: false)
        guard FileManager.default.fileExists(atPath: f.path) else { throw BackupError.notABackup }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try PulseBackup.coordinatedRead(f) { url in
            do { return try d.decode(BackupManifest.self, from: Data(contentsOf: url)) }
            catch is DecodingError { throw BackupError.notABackup }
            catch { throw BackupError.unreadable }
        }
    }
}

enum BackupError: LocalizedError {
    case notABackup
    case unreadable

    var errorDescription: String? {
        switch self {
        case .notABackup: "That folder isn't a Pulse backup."
        case .unreadable: "Pulse couldn't read that backup folder."
        }
    }
}

/// Copies the library into a timestamped folder, then reads it back on restore.
/// The caller holds the security-scoped resource for the chosen folder.
enum PulseBackup {
    static let statsName = "stats.json"
    static let favoritesName = "favorites.json"

    static func makeBackup(in parent: URL, songs: [URL], lyricsFolder: URL,
                           stats: Data, favorites: [String], version: String,
                           isCancelled: @escaping () -> Bool = { false }) throws -> BackupManifest {
        // A folder in iCloud Drive is an iCloud document: Apple says file coordination is mandatory there.
        // Coordinating the parent also keeps the iCloud daemon from inspecting the folder halfway through a copy.
        var coordError: NSError?
        var result: Result<BackupManifest, Error>?
        NSFileCoordinator().coordinate(writingItemAt: parent, options: .forMerging, error: &coordError) { url in
            result = Result {
                try writeBackup(in: url, songs: songs, lyricsFolder: lyricsFolder,
                                stats: stats, favorites: favorites, version: version,
                                isCancelled: isCancelled)
            }
        }
        if let coordError { throw coordError }
        guard let result else { throw BackupError.unreadable }
        return try result.get()
    }

    private static func writeBackup(in parent: URL, songs: [URL], lyricsFolder: URL,
                                    stats: Data, favorites: [String], version: String,
                                    isCancelled: @escaping () -> Bool) throws -> BackupManifest {
        let fm = FileManager.default
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let name = "Pulse Backup \(stamp.string(from: .now))"

        var dest = parent.appendingPathComponent(name, isDirectory: true)
        var n = 2
        while fm.fileExists(atPath: dest.path) {
            dest = parent.appendingPathComponent("\(name) \(n)", isDirectory: true)
            n += 1
        }

        // A killed backup leaves a hidden staging folder, never a folder that looks restorable.
        for old in (try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil, options: [])) ?? []
        where old.lastPathComponent.hasPrefix(".PulseBackup-") {
            try? fm.removeItem(at: old)
        }

        let staging = parent.appendingPathComponent(".PulseBackup-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)

        do {
            let music = staging.appendingPathComponent("Music", isDirectory: true)
            let lyrics = staging.appendingPathComponent("Lyrics", isDirectory: true)
            try fm.createDirectory(at: music, withIntermediateDirectories: true)
            try fm.createDirectory(at: lyrics, withIntermediateDirectories: true)

            var copiedSongs = 0
            var skipped = 0
            var bytes: Int64 = 0

            for src in songs {
                if isCancelled() { throw CancellationError() }
                guard fm.fileExists(atPath: src.path) else { skipped += 1; continue }
                let to = music.appendingPathComponent(src.lastPathComponent, isDirectory: false)
                guard !fm.fileExists(atPath: to.path) else { skipped += 1; continue }
                do {
                    try fm.copyItem(at: src, to: to)
                    copiedSongs += 1
                    bytes += Self.size(of: src)
                } catch {
                    skipped += 1
                }
            }

            var copiedLyrics = 0
            let lyricFiles = (try? fm.contentsOfDirectory(at: lyricsFolder, includingPropertiesForKeys: nil,
                                                          options: .skipsHiddenFiles)) ?? []
            for src in lyricFiles where src.pathExtension.lowercased() == "json" {
                if isCancelled() { throw CancellationError() }
                let to = lyrics.appendingPathComponent(src.lastPathComponent, isDirectory: false)
                guard !fm.fileExists(atPath: to.path) else { continue }
                if (try? fm.copyItem(at: src, to: to)) != nil {
                    copiedLyrics += 1
                    bytes += Self.size(of: src)
                }
            }

            if isCancelled() { throw CancellationError() }

            let statsFile = staging.appendingPathComponent(Self.statsName, isDirectory: false)
            try stats.write(to: statsFile, options: .atomic)
            bytes += Int64(stats.count)

            let favData = try JSONEncoder().encode(favorites)
            try favData.write(to: staging.appendingPathComponent(Self.favoritesName, isDirectory: false), options: .atomic)
            bytes += Int64(favData.count)

            let manifest = BackupManifest(version: version, created: .now,
                                          songs: copiedSongs, lyrics: copiedLyrics, skipped: skipped,
                                          bytes: bytes, hasStats: !stats.isEmpty, hasFavorites: !favorites.isEmpty)
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            enc.dateEncodingStrategy = .iso8601
            try enc.encode(manifest).write(to: staging.appendingPathComponent("manifest.json", isDirectory: false),
                                           options: .atomic)
            if isCancelled() { throw CancellationError() }
            try fm.moveItem(at: staging, to: dest)
            return manifest
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    /// Copies through a file coordinator, so a source in iCloud Drive is read with the daemon's cooperation.
    /// The destination is always app-local, so only the source needs coordinated access.
    static func coordinatedCopy(from src: URL, to dest: URL) throws {
        var coordError: NSError?
        var copyError: Error?
        var copied = false
        NSFileCoordinator().coordinate(readingItemAt: src, options: [], error: &coordError) { read in
            do {
                try FileManager.default.copyItem(at: read, to: dest)
                copied = true
            } catch {
                copyError = error
            }
        }
        if let coordError { throw coordError }
        if let copyError { throw copyError }
        guard copied else { throw BackupError.unreadable }
    }

    /// Reads through a file coordinator. Used for manifests, stats and favorites in a user-picked iCloud folder.
    static func coordinatedRead<T>(_ url: URL, _ body: (URL) throws -> T) throws -> T {
        var coordError: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordError) { read in
            result = Result { try body(read) }
        }
        if let coordError { throw coordError }
        guard let result else { throw BackupError.unreadable }
        return try result.get()
    }

    static func songURLs(in folder: URL) throws -> [URL] {
        let fm = FileManager.default
        let music = folder.appendingPathComponent("Music", isDirectory: true)
        guard fm.fileExists(atPath: music.path) else { return [] }
        return try PulseBackup.coordinatedRead(music) { url in
            do {
                let files = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                                        options: .skipsHiddenFiles)
                return files.filter { Player.exts.contains($0.pathExtension.lowercased()) }
            } catch {
                throw BackupError.unreadable
            }
        }
    }

    static func lyricURLs(in folder: URL) throws -> [URL] {
        let fm = FileManager.default
        let lyrics = folder.appendingPathComponent("Lyrics", isDirectory: true)
        guard fm.fileExists(atPath: lyrics.path) else { return [] }
        return try PulseBackup.coordinatedRead(lyrics) { url in
            do {
                let files = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                                        options: .skipsHiddenFiles)
                return files.filter { $0.pathExtension.lowercased() == "json" }
            } catch {
                throw BackupError.unreadable
            }
        }
    }

    static func statsData(at folder: URL) throws -> Data? {
        let f = folder.appendingPathComponent(statsName, isDirectory: false)
        guard FileManager.default.fileExists(atPath: f.path) else { return nil }
        return try PulseBackup.coordinatedRead(f) { url in
            do { return try Data(contentsOf: url) }
            catch { throw BackupError.unreadable }
        }
    }

    static func favorites(at folder: URL) throws -> [String]? {
        let f = folder.appendingPathComponent(favoritesName, isDirectory: false)
        guard FileManager.default.fileExists(atPath: f.path) else { return nil }
        let data = try PulseBackup.coordinatedRead(f) { url in
            do { return try Data(contentsOf: url) }
            catch { throw BackupError.unreadable }
        }
        do { return try JSONDecoder().decode([String].self, from: data) }
        catch { throw BackupError.notABackup }
    }

    struct LyricsRestoreResult: Sendable {
        var restored = 0
        var failed = 0
    }

    /// Copies saved lyrics over the app's own copies, replacing each file atomically.
    static func restoreLyrics(_ files: [URL], to folder: URL) throws -> LyricsRestoreResult {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var result = LyricsRestoreResult()
        for src in files where src.pathExtension.lowercased() == "json" {
            let to = folder.appendingPathComponent(src.lastPathComponent, isDirectory: false)
            let tmp = folder.appendingPathComponent(".incoming-\(src.lastPathComponent)", isDirectory: false)
            do {
                try? fm.removeItem(at: tmp)
                try coordinatedCopy(from: src, to: tmp)
                if fm.fileExists(atPath: to.path) {
                    _ = try fm.replaceItemAt(to, withItemAt: tmp)
                } else {
                    try fm.moveItem(at: tmp, to: to)
                }
                result.restored += 1
            } catch {
                try? fm.removeItem(at: tmp)
                result.failed += 1
            }
        }
        return result
    }

    private static func size(of url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
}

// MARK: - Folder picker

/// The system folder picker. Presenting it from the top view controller gives it its real
/// navigation bar and Cancel button (a picker hosted inside another sheet does not).
@MainActor
final class FolderPicker: NSObject, UIDocumentPickerDelegate {
    static let shared = FolderPicker()
    private var completion: ((URL?) -> Void)?

    private override init() { super.init() }

    func present(completion: @escaping (URL?) -> Void) {
        guard let host = Self.topViewController() else { completion(nil); return }
        self.completion = completion
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        host.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        finish(urls.first)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        finish(nil)
    }

    private func finish(_ url: URL?) {
        let c = completion
        completion = nil
        c?(url)
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap { $0.windows }.first(where: { $0.isKeyWindow })
            ?? scenes.first?.windows.first
        guard var top = window?.rootViewController else { return nil }
        while let presented = top.presentedViewController { top = presented }
        return top
    }
}

// MARK: - Settings card

/// The backup review, shown inline under the buttons so it can't be lost while the picker closes.
private struct RestoreReview: View {
    let manifest: BackupManifest
    let restore: (Bool) -> Void
    let cancel: () -> Void
    @State private var mergeStats = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                IconTile(systemImage: "arrow.counterclockwise.circle.fill", colors: [.orange, .pink])
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ready to Restore")
                    Text("\(manifest.songs) songs · \(manifest.lyrics) lyrics · "
                         + manifest.bytes.formatted(.byteCount(style: .file)))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text(manifest.created.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            Text("Missing songs are added, and a matching file may be updated. Favorites are merged.")
                .font(.footnote)
                .foregroundStyle(.secondary)

            if manifest.hasStats {
                VStack(alignment: .leading, spacing: 6) {
                    Picker("Listening stats", selection: $mergeStats) {
                        Text("Replace").tag(false)
                        Text("Merge").tag(true)
                    }
                    .pickerStyle(.segmented)
                    Text(mergeStats ? "Adds the backup's listening to this iPhone's."
                                    : "Uses only the listening stats from the backup.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 10) {
                Button("Cancel", action: cancel)
                    .buttonStyle(.bordered)
                    .tint(.secondary)
                Spacer(minLength: 0)
                Button("Restore") { restore(mergeStats) }
                    .buttonStyle(.borderedProminent)
                    .tint(.pulse)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 22, style: .continuous))
    }
}

/// The two buttons and progress under Settings → iCloud Backup.
struct BackupSettingsCard: View {
    @Environment(Player.self) private var player
    @State private var restoring = false
    @State private var busy: String?
    @State private var notice: String?
    @State private var noticeIsError = false
    @State private var pending: PendingRestore?

    private struct PendingRestore: Identifiable {
        let id = UUID()
        let url: URL
        let manifest: BackupManifest
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Button {
                    FolderPicker.shared.present { url in
                        Task { @MainActor in
                            guard let url else { return }
                            await backUp(to: url)
                        }
                    }
                } label: {
                    ActionTile(icon: "icloud.and.arrow.up", title: "Back Up",
                               subtitle: "Songs, lyrics and stats")
                }
                .buttonStyle(CardPressStyle())
                .disabled(busy != nil || pending != nil)
                .accessibilityHint("Saves everything to a folder you choose")

                Button { restoring = true } label: {
                    ActionTile(icon: "icloud.and.arrow.down", title: "Restore",
                               subtitle: "From a Pulse Backup folder")
                }
                .buttonStyle(CardPressStyle())
                .disabled(busy != nil || pending != nil)
                .accessibilityHint("Restores a backup you made earlier")
            }

            if let busy {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(busy)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
            } else if let pending {
                RestoreReview(manifest: pending.manifest) { mergeStats in
                    Task { @MainActor in await restore(pending, mergeStats: mergeStats) }
                } cancel: {
                    self.pending = nil
                }
                .id(pending.id)
            } else if let notice {
                Label(notice, systemImage: noticeIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(noticeIsError ? AnyShapeStyle(Color.red) : AnyShapeStyle(HierarchicalShapeStyle.secondary))
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .fileImporter(isPresented: $restoring, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Task { @MainActor in await prepareRestore(url) }
            case .failure(let error):
                let ns = error as NSError
                if ns.domain != NSCocoaErrorDomain || ns.code != CocoaError.Code.userCancelled.rawValue {
                    Task { @MainActor in show("Couldn't open that folder.", error: true) }
                }
            }
        }
    }

    @MainActor
    private func backUp(to folder: URL) async {
        guard busy == nil else { return }
        busy = "Backing up…"
        notice = nil

        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        guard access || FileManager.default.isWritableFile(atPath: folder.path) else {
            busy = nil
            show("Pulse couldn't write to that folder.", error: true)
            Haptic.warning()
            return
        }

        player.logListening()
        let songs = player.tracks.map(\.url)
        let lyrics = LyricsStore.folder
        let stats = player.stats.exported()
        let favorites = Array(player.favorites).sorted()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.1.2"

        let work = Task.detached(priority: .userInitiated) {
            try PulseBackup.makeBackup(in: folder, songs: songs, lyricsFolder: lyrics,
                                       stats: stats, favorites: favorites, version: version,
                                       isCancelled: { withUnsafeCurrentTask { $0?.isCancelled ?? false } })
        }
        // A large library can outlive the background window. Cancel the copy when iOS asks for the task back
        // instead of letting the system kill the app and leave a half-written backup behind.
        let background = UIApplication.shared.beginBackgroundTask(withName: "Pulse Backup") {
            work.cancel()
        }
        defer { if background != .invalid { UIApplication.shared.endBackgroundTask(background) } }

        do {
            let manifest = try await work.value
            busy = nil
            if manifest.skipped > 0 {
                show("Backed up \(manifest.songs) songs. \(manifest.skipped) couldn't be copied.", error: true)
                Haptic.warning()
            } else {
                show("Backed up \(manifest.songs) songs, \(manifest.lyrics) lyric files and your stats.", error: false)
                Haptic.success()
            }
        } catch is CancellationError {
            busy = nil
            show("Backup canceled.", error: false)
        } catch {
            busy = nil
            show("Backup failed: \(error.localizedDescription)", error: true)
            Haptic.warning()
        }
    }

    @MainActor
    private func prepareRestore(_ folder: URL) async {
        pending = nil
        notice = nil
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        guard access || FileManager.default.isReadableFile(atPath: folder.path) else {
            show("Pulse couldn't open that folder.", error: true)
            return
        }
        do {
            let manifest = try BackupManifest.load(from: folder)
            pending = PendingRestore(url: folder, manifest: manifest)
        } catch {
            show(error.localizedDescription, error: true)
        }
    }

    @MainActor
    private func restore(_ item: PendingRestore, mergeStats: Bool) async {
        guard busy == nil else { return }
        pending = nil
        busy = "Restoring music and lyrics…"
        notice = nil
        let background = UIApplication.shared.beginBackgroundTask(withName: "Pulse Restore")
        defer { if background != .invalid { UIApplication.shared.endBackgroundTask(background) } }

        let access = item.url.startAccessingSecurityScopedResource()
        defer { if access { item.url.stopAccessingSecurityScopedResource() } }
        guard access || FileManager.default.isReadableFile(atPath: item.url.path) else {
            busy = nil
            show("Pulse couldn't open that backup folder.", error: true)
            Haptic.warning()
            return
        }

        do {
            let songs = try PulseBackup.songURLs(in: item.url)
            if item.manifest.songs > 0, songs.isEmpty { throw BackupError.unreadable }
            let restored: (skipped: [String], replaced: [String])
            if songs.isEmpty {
                restored = (skipped: [], replaced: [])
            } else {
                restored = await player.restoreBackupSongs(songs)
            }

            let lyrics = try PulseBackup.lyricURLs(in: item.url)
            if item.manifest.lyrics > 0, lyrics.isEmpty { throw BackupError.unreadable }
            let lyricsResult = try await Task.detached(priority: .utility) {
                try PulseBackup.restoreLyrics(lyrics, to: LyricsStore.folder)
            }.value

            if let data = try PulseBackup.statsData(at: item.url) {
                // Decode directly: a backup made before any listening has valid, all-zero stats,
                // which ListenStats.imported (rightly) refuses as a stats export.
                let iso = JSONDecoder()
                iso.dateDecodingStrategy = .iso8601
                let stats = (try? iso.decode(ListenStats.self, from: data))
                    ?? (try? JSONDecoder().decode(ListenStats.self, from: data))
                guard let stats else { throw BackupError.notABackup }
                player.importStats(stats, merge: mergeStats)
            } else if item.manifest.hasStats {
                throw BackupError.unreadable
            }
            if let names = try PulseBackup.favorites(at: item.url) {
                player.restoreFavorites(Set(names))
            } else if item.manifest.hasFavorites {
                throw BackupError.unreadable
            }

            player.refreshCurrentLyrics()
            busy = nil
            let skippedSongs = restored.skipped.count
            let failedLyrics = lyricsResult.failed
            let problem = skippedSongs + failedLyrics
            show("Restored \(songs.count - skippedSongs) songs and \(lyricsResult.restored) lyric files"
                 + (problem > 0 ? ". \(problem) items couldn't be restored." : "."), error: problem > 0)
            if problem > 0 { Haptic.warning() } else { Haptic.success() }
        } catch {
            busy = nil
            show("Restore failed: \(error.localizedDescription)", error: true)
            Haptic.warning()
        }
    }

    @MainActor
    private func show(_ text: String, error: Bool) {
        notice = text
        noticeIsError = error
    }
}
