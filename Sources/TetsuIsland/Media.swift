import AppKit
import Combine
import SwiftUI

struct MediaSnapshot: Equatable, Sendable {
    let title: String
    let artist: String
    let isPlaying: Bool
}

// Optional, passive player announcements, not a system-wide Now Playing API.
// Source names/keys follow the notification fallback documented in ILoveNotch v2.0.0.
enum IslandPlayer: String, Sendable, CaseIterable {
    case music = "com.apple.Music.playerInfo"
    case spotify = "com.spotify.client.PlaybackStateChanged"

    var bundleID: String { self == .music ? "com.apple.Music" : "com.spotify.client" }

    static func decode(_ info: [AnyHashable: Any]?) -> MediaSnapshot? {
        guard let info, info["Player State"] as? String == "Playing" else { return nil }
        func clean(_ key: String, limit: Int) -> String {
            guard let raw = info[key] as? String else { return "" }
            let clipped = raw.unicodeScalars.prefix(limit * 4).map { scalar -> String in
                switch scalar.properties.generalCategory {
                case .control, .lineSeparator, .paragraphSeparator, .format: return " "
                default: return String(scalar)
                }
            }.joined().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            return String(clipped.prefix(limit))
        }
        let title = clean("Name", limit: 96)
        guard !title.isEmpty else { return nil }
        return MediaSnapshot(title: title, artist: clean("Artist", limit: 80), isPlaying: true)
    }
}

private final class IslandPlayerListener: NSObject, Sendable {
    let update: @Sendable (IslandPlayer, MediaSnapshot?) -> Void
    init(_ update: @escaping @Sendable (IslandPlayer, MediaSnapshot?) -> Void) { self.update = update }

    @objc func changed(_ note: NSNotification) {
        guard let player = IslandPlayer(rawValue: note.name.rawValue) else { return }
        // Never forward the untyped notification dictionary across actor boundaries.
        update(player, IslandPlayer.decode(note.userInfo))
    }

    @objc func terminated(_ note: NSNotification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let source = IslandPlayer.allCases.first(where: { $0.bundleID == app.bundleIdentifier })
        else { return }
        update(source, nil)
    }
}

@MainActor final class MediaModel: ObservableObject {
    @Published private(set) var nowPlaying: MediaSnapshot?
    var onEvent: ((String, String) -> Void)?
    private let subscribeToPlayers: Bool
    private let expiryDuration: Duration
    init(subscribeToPlayers: Bool = true, expiryDuration: Duration = .seconds(300)) {
        self.subscribeToPlayers = subscribeToPlayers
        self.expiryDuration = expiryDuration
    }
    private var started = false
    private var suspended = false
    private var generation: UInt64 = 0
    private var source: IslandPlayer?
    private var observer: IslandPlayerListener?
    private var expiry: Task<Void, Never>?

    // By request, passive player announcements are enabled for every running
    // app session. Creation alone does not attach observers.
    func start(suspended: Bool = false) {
        guard !started else { return }
        self.suspended = suspended
        started = true
        refresh()
    }

    func stop() {
        guard started else { return }
        started = false
        refresh()
    }

    func setSuspended(_ flag: Bool) {
        guard suspended != flag else { return }
        suspended = flag
        refresh()
    }

    private func refresh() {
        generation &+= 1
        if let observer {
            DistributedNotificationCenter.default().removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            self.observer = nil
        }
        clear()
        guard started, !suspended, subscribeToPlayers else { return }
        let epoch = generation
        let listener = IslandPlayerListener { [weak self] player, data in
            Task { @MainActor [weak self] in
                guard let self, self.generation == epoch else { return }
                self.accept(player, data)
            }
        }
        observer = listener
        for player in IslandPlayer.allCases {
            DistributedNotificationCenter.default().addObserver(listener,
                selector: #selector(IslandPlayerListener.changed(_:)), name: .init(player.rawValue),
                object: nil, suspensionBehavior: .drop)
        }
        NSWorkspace.shared.notificationCenter.addObserver(listener,
            selector: #selector(IslandPlayerListener.terminated(_:)),
            name: NSWorkspace.didTerminateApplicationNotification, object: nil)
    }

    // Local summaries expire rather than polling another process for missing stop events.
    func accept(_ player: IslandPlayer, _ data: MediaSnapshot?) {
        guard started, !suspended else { return }
        guard let data, data.isPlaying else {
            if source == player { clear() }
            return
        }
        let changed = nowPlaying != data || source != player
        source = player
        if nowPlaying != data { nowPlaying = data }
        expiry?.cancel()
        expiry = Task { [weak self, expiryDuration] in
            do { try await Task.sleep(for: expiryDuration) } catch { return }
            guard !Task.isCancelled else { return }
            self?.clear()
        }
        if changed { onEvent?("music.note", data.title) }
    }

    private func clear() {
        expiry?.cancel()
        expiry = nil
        source = nil
        if nowPlaying != nil { nowPlaying = nil }
    }
}

struct MediaPane: View {
    @ObservedObject var model: MediaModel

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Image(systemName: model.nowPlaying != nil ? "music.note.list" : "music.note")
                    .font(.system(size: 20, weight: .medium)).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.nowPlaying?.title ?? "Нет данных о воспроизведении")
                        .font(.system(size: 17, weight: .semibold)).lineLimit(1)
                    if let song = model.nowPlaying, !song.artist.isEmpty {
                        Text(song.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            Text(model.nowPlaying != nil
                 ? "Управление воспроизведением остаётся в плеере."
                 : "Островок автоматически показывает сведения от Apple Music и Spotify, если плеер их передаёт. Браузеры пока не подключены.")
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
