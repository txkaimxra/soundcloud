import Foundation
import SwiftUI

// MARK: - Локальная статистика прослушивания Cloud X

struct TrackListeningStat: Codable, Identifiable, Equatable {
    let id: Int
    var title: String
    var artist: String
    var artworkURL: String?
    var playCount: Int
    var secondsListened: Double
    var lastPlayedAt: Date
}

private struct ListeningStatsStore: Codable {
    var dailySeconds: [String: Double] = [:] // "yyyy-MM-dd" -> секунды
    var totalSeconds: Double = 0
    var totalPlays: Int = 0
    var tracks: [String: TrackListeningStat] = [:]
}

@MainActor
final class ListeningStatsManager: ObservableObject {
    static let shared = ListeningStatsManager()

    @Published private(set) var weekSeconds: Double = 0
    @Published private(set) var monthSeconds: Double = 0
    @Published private(set) var allTimeSeconds: Double = 0
    @Published private(set) var totalPlays: Int = 0
    @Published private(set) var favoriteTrack: TrackListeningStat? = nil
    @Published private(set) var topArtistName: String? = nil
    @Published private(set) var topArtistSeconds: Double = 0

    private var store = ListeningStatsStore()
    private var lastSaveAt: Date = .distantPast
    private var currentTrackID: Int? = nil
    private var currentTrackSessionSeconds: Double = 0
    private var currentTrackPlayCounted: Bool = false

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private var fileURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return docs.appendingPathComponent("cloudx_listening_stats.json")
    }

    private init() {
        load()
        recomputePublished()
    }

    func recordPlaybackDelta(track: SCTrack, deltaSeconds: Double) {
        guard deltaSeconds > 0, deltaSeconds < 5.0 else { return }

        if currentTrackID != track.id {
            currentTrackID = track.id
            currentTrackSessionSeconds = 0
            currentTrackPlayCounted = false
        }

        let todayKey = Self.dayFormatter.string(from: Date())
        store.dailySeconds[todayKey, default: 0] += deltaSeconds
        store.totalSeconds += deltaSeconds
        currentTrackSessionSeconds += deltaSeconds

        let key = String(track.id)
        var stat = store.tracks[key] ?? TrackListeningStat(
            id: track.id,
            title: track.displayTitle,
            artist: track.artistName,
            artworkURL: track.highResArtworkURL?.absoluteString ?? track.artworkURL,
            playCount: 0,
            secondsListened: 0,
            lastPlayedAt: Date()
        )
        stat.title = track.displayTitle
        stat.artist = track.artistName
        if let art = track.highResArtworkURL?.absoluteString ?? track.artworkURL {
            stat.artworkURL = art
        }
        stat.secondsListened += deltaSeconds
        stat.lastPlayedAt = Date()

        // Засчитываем прослушивание трека, если он играл не менее 10 секунд
        if !currentTrackPlayCounted && currentTrackSessionSeconds >= 10.0 {
            currentTrackPlayCounted = true
            stat.playCount += 1
            store.totalPlays += 1
        }

        store.tracks[key] = stat

        let now = Date()
        if now.timeIntervalSince(lastSaveAt) >= 12.0 {
            lastSaveAt = now
            recomputePublished()
            save()
        }
    }

    func flush() {
        recomputePublished()
        save()
    }

    func resetAll() {
        store = ListeningStatsStore()
        currentTrackID = nil
        currentTrackSessionSeconds = 0
        currentTrackPlayCounted = false
        recomputePublished()
        save()
    }

    func refreshForUI() {
        recomputePublished()
    }

    static func formatListeningTime(_ seconds: Double) -> String {
        let totalMinutes = Int(seconds / 60.0)
        if totalMinutes < 1 {
            return "0 мин"
        }
        if totalMinutes < 60 {
            return "\(totalMinutes) мин"
        }
        let hours = totalMinutes / 60
        let mins = totalMinutes % 60
        if mins == 0 {
            return "\(hours) ч"
        }
        return "\(hours) ч \(mins) м"
    }

    static func russianPlays(_ count: Int) -> String {
        let mod10 = count % 10
        let mod100 = count % 100
        if mod10 == 1 && mod100 != 11 { return "\(count) раз" }
        if (2...4).contains(mod10) && !(12...14).contains(mod100) { return "\(count) раза" }
        return "\(count) раз"
    }

    private func recomputePublished() {
        let cal = Calendar(identifier: .gregorian)
        let today = cal.startOfDay(for: Date())

        var wSec: Double = 0
        var mSec: Double = 0
        for offset in 0..<30 {
            if let day = cal.date(byAdding: .day, value: -offset, to: today) {
                let k = Self.dayFormatter.string(from: day)
                let val = store.dailySeconds[k] ?? 0
                if offset < 7 { wSec += val }
                mSec += val
            }
        }

        weekSeconds = wSec
        monthSeconds = mSec
        allTimeSeconds = store.totalSeconds
        totalPlays = store.totalPlays

        let allTracks = Array(store.tracks.values)
        favoriteTrack = allTracks
            .filter { $0.playCount > 0 || $0.secondsListened >= 15 }
            .max { a, b in
                if a.playCount != b.playCount { return a.playCount < b.playCount }
                return a.secondsListened < b.secondsListened
            }

        var artistBuckets: [String: Double] = [:]
        for t in allTracks where !t.artist.isEmpty {
            artistBuckets[t.artist, default: 0] += t.secondsListened
        }
        if let best = artistBuckets.max(by: { $0.value < $1.value }), best.value >= 15 {
            topArtistName = best.key
            topArtistSeconds = best.value
        } else {
            topArtistName = nil
            topArtistSeconds = 0
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(ListeningStatsStore.self, from: data) else {
            return
        }
        store = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(store) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
