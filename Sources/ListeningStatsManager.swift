import Foundation
import SwiftUI

// MARK: - Периоды и модели расширенной статистики Cloud X (в стиле Wrapped / Replay)

enum ListeningStatsPeriod: String, CaseIterable, Identifiable {
    case week = "week"
    case month = "month"
    case allTime = "allTime"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .week: return "Неделя"
        case .month: return "Месяц"
        case .allTime: return "Всё время"
        }
    }

    var subtitle: String {
        switch self {
        case .week: return "За последние 7 дней"
        case .month: return "За последние 30 дней"
        case .allTime: return "За всё время в Cloud X"
        }
    }
}

struct TrackListeningStat: Codable, Identifiable, Equatable {
    let id: Int
    var title: String
    var artist: String
    var artworkURL: String?
    var playCount: Int
    var secondsListened: Double
    var lastPlayedAt: Date
}

struct DailyTrackEntry: Codable {
    var plays: Int = 0
    var seconds: Double = 0
}

struct PeriodTrackStat: Identifiable, Equatable {
    let id: Int
    let title: String
    let artist: String
    let artworkURL: String?
    let playCount: Int
    let secondsListened: Double
}

struct PeriodArtistStat: Identifiable, Equatable {
    var id: String { name }
    let name: String
    let artworkURL: String?
    let playCount: Int
    let secondsListened: Double
}

struct DailyActivityBar: Identifiable, Equatable {
    let id: String
    let label: String
    let seconds: Double
    let isToday: Bool
}

struct PeriodStatsSnapshot: Equatable {
    let period: ListeningStatsPeriod
    let totalSeconds: Double
    let totalPlays: Int
    let uniqueTracks: Int
    let topTracks: [PeriodTrackStat]
    let topArtists: [PeriodArtistStat]
    let dailyBars: [DailyActivityBar]

    var favoriteTrack: PeriodTrackStat? { topTracks.first }
    var totalMinutes: Int { Int(totalSeconds / 60.0) }
}

private struct ListeningStatsStore: Codable {
    var dailySeconds: [String: Double] = [:] // "yyyy-MM-dd" -> секунды
    var dailyTrackStats: [String: [String: DailyTrackEntry]] = [:] // "yyyy-MM-dd" -> [trackID -> entry]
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
    @Published private(set) var revision: Int = 0

    private var store = ListeningStatsStore()
    private var remoteStore: ListeningStatsStore? = nil
    private var activeUserID: Int? = nil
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

    private static let shortWeekdayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "EE"
        return f
    }()

    private var docsDir: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }

    private var fileURL: URL {
        if let uid = activeUserID, uid > 0 {
            return docsDir.appendingPathComponent("cloudx_listening_stats_\(uid).json")
        }
        return docsDir.appendingPathComponent("cloudx_listening_stats.json")
    }

    private var remoteFileURL: URL {
        if let uid = activeUserID, uid > 0 {
            return docsDir.appendingPathComponent("cloudx_listening_stats_pc_\(uid).json")
        }
        return docsDir.appendingPathComponent("cloudx_listening_stats_pc_guest.json")
    }

    private init() {
        activeUserID = SoundCloudAPI.shared.currentUser?.id
        load()
        recomputePublished()
    }

    func switchAccount(userID: Int?) {
        let normalized = (userID ?? 0) > 0 ? userID : nil
        guard normalized != activeUserID else { return }
        save()
        activeUserID = normalized
        store = ListeningStatsStore()
        remoteStore = nil
        currentTrackID = nil
        currentTrackSessionSeconds = 0
        currentTrackPlayCounted = false
        load()
        recomputePublished()
    }

    /// Экспорт компактного JSON-снимка локальной статистики iOS для синхронизации с ПК (общая статистика аккаунта)
    func exportCompactJSON() -> Data? {
        let cal = Calendar(identifier: .gregorian)
        let today = cal.startOfDay(for: Date())
        var recentDaily: [String: Double] = [:]
        var recentDailyTracks: [String: [String: DailyTrackEntry]] = [:]
        for offset in 0..<30 {
            if let d = cal.date(byAdding: .day, value: -offset, to: today) {
                let k = Self.dayFormatter.string(from: d)
                if let s = store.dailySeconds[k], s > 0 { recentDaily[k] = s }
                if let m = store.dailyTrackStats[k], !m.isEmpty { recentDailyTracks[k] = m }
            }
        }
        let topTracksArr = store.tracks.values
            .sorted { ($0.playCount != $1.playCount) ? ($0.playCount > $1.playCount) : ($0.secondsListened > $1.secondsListened) }
            .prefix(25)
        var compactTracks: [String: TrackListeningStat] = [:]
        for t in topTracksArr {
            compactTracks[String(t.id)] = t
        }
        let payload = ListeningStatsStore(
            dailySeconds: recentDaily,
            dailyTrackStats: recentDailyTracks,
            totalSeconds: store.totalSeconds,
            totalPlays: store.totalPlays,
            tracks: compactTracks
        )
        return try? JSONEncoder().encode(payload)
    }

    func applyRemoteStatsJSON(_ data: Data) {
        guard let decoded = try? JSONDecoder().decode(ListeningStatsStore.self, from: data) else { return }
        remoteStore = decoded
        try? data.write(to: remoteFileURL, options: .atomic)
        recomputePublished()
    }

    private func mergedStore() -> ListeningStatsStore {
        guard let rem = remoteStore else { return store }
        var out = store
        out.totalSeconds += rem.totalSeconds
        out.totalPlays += rem.totalPlays
        for (day, sec) in rem.dailySeconds {
            out.dailySeconds[day, default: 0] += sec
        }
        for (day, map) in rem.dailyTrackStats {
            var dst = out.dailyTrackStats[day] ?? [:]
            for (tid, e) in map {
                var cur = dst[tid] ?? DailyTrackEntry()
                cur.plays += e.plays
                cur.seconds += e.seconds
                dst[tid] = cur
            }
            out.dailyTrackStats[day] = dst
        }
        for (tid, t) in rem.tracks {
            if var cur = out.tracks[tid] {
                cur.playCount += t.playCount
                cur.secondsListened += t.secondsListened
                if cur.artworkURL == nil { cur.artworkURL = t.artworkURL }
                if t.lastPlayedAt > cur.lastPlayedAt { cur.lastPlayedAt = t.lastPlayedAt }
                out.tracks[tid] = cur
            } else {
                out.tracks[tid] = t
            }
        }
        return out
    }

    func recordPlaybackDelta(track: SCTrack, deltaSeconds: Double) {
        guard deltaSeconds > 0, deltaSeconds < 5.0 else { return }

        if currentTrackID != track.id {
            currentTrackID = track.id
            currentTrackSessionSeconds = 0
            currentTrackPlayCounted = false
        }

        let todayKey = Self.dayFormatter.string(from: Date())
        let key = String(track.id)

        store.dailySeconds[todayKey, default: 0] += deltaSeconds
        store.totalSeconds += deltaSeconds
        currentTrackSessionSeconds += deltaSeconds

        var dayMap = store.dailyTrackStats[todayKey] ?? [:]
        var dayEntry = dayMap[key] ?? DailyTrackEntry()
        dayEntry.seconds += deltaSeconds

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

        if !currentTrackPlayCounted && currentTrackSessionSeconds >= 10.0 {
            currentTrackPlayCounted = true
            stat.playCount += 1
            dayEntry.plays += 1
            store.totalPlays += 1
        }

        dayMap[key] = dayEntry
        store.dailyTrackStats[todayKey] = dayMap
        store.tracks[key] = stat

        let now = Date()
        if now.timeIntervalSince(lastSaveAt) >= 12.0 {
            lastSaveAt = now
            recomputePublished()
            save()
            RemoteConnectManager.shared.publishLocalStatsToCloud()
        }
    }

    func flush() {
        recomputePublished()
        save()
        RemoteConnectManager.shared.publishLocalStatsToCloud()
    }

    func resetAll() {
        store = ListeningStatsStore()
        remoteStore = nil
        currentTrackID = nil
        currentTrackSessionSeconds = 0
        currentTrackPlayCounted = false
        try? FileManager.default.removeItem(at: remoteFileURL)
        recomputePublished()
        save()
        RemoteConnectManager.shared.publishLocalStatsToCloud()
    }

    func refreshForUI() {
        recomputePublished()
    }

    func snapshot(for period: ListeningStatsPeriod) -> PeriodStatsSnapshot {
        let combined = mergedStore()
        let cal = Calendar(identifier: .gregorian)
        let today = cal.startOfDay(for: Date())

        // 7-дневный график активности (всегда последние 7 дней)
        var bars: [DailyActivityBar] = []
        for offset in (0..<7).reversed() {
            if let day = cal.date(byAdding: .day, value: -offset, to: today) {
                let k = Self.dayFormatter.string(from: day)
                let label = Self.shortWeekdayFormatter.string(from: day)
                    .trimmingCharacters(in: .punctuationCharacters)
                    .capitalized
                bars.append(DailyActivityBar(
                    id: k,
                    label: label,
                    seconds: combined.dailySeconds[k] ?? 0,
                    isToday: offset == 0
                ))
            }
        }

        if period == .allTime {
            let allTracks = combined.tracks.values.map {
                PeriodTrackStat(
                    id: $0.id,
                    title: $0.title,
                    artist: $0.artist,
                    artworkURL: $0.artworkURL,
                    playCount: $0.playCount,
                    secondsListened: $0.secondsListened
                )
            }
            let sortedTracks = allTracks
                .filter { $0.playCount > 0 || $0.secondsListened >= 10 }
                .sorted { ($0.playCount != $1.playCount) ? ($0.playCount > $1.playCount) : ($0.secondsListened > $1.secondsListened) }

            let artists = buildTopArtists(from: sortedTracks)
            return PeriodStatsSnapshot(
                period: .allTime,
                totalSeconds: combined.totalSeconds,
                totalPlays: combined.totalPlays,
                uniqueTracks: sortedTracks.count,
                topTracks: Array(sortedTracks.prefix(5)),
                topArtists: Array(artists.prefix(4)),
                dailyBars: bars
            )
        }

        let daysCount = (period == .week) ? 7 : 30
        var totalSec: Double = 0
        var totalPl: Int = 0
        var aggByTrack: [String: (plays: Int, sec: Double)] = [:]

        for offset in 0..<daysCount {
            guard let day = cal.date(byAdding: .day, value: -offset, to: today) else { continue }
            let k = Self.dayFormatter.string(from: day)
            totalSec += combined.dailySeconds[k] ?? 0
            if let dayTracks = combined.dailyTrackStats[k] {
                for (tid, entry) in dayTracks {
                    var cur = aggByTrack[tid] ?? (0, 0)
                    cur.plays += entry.plays
                    cur.sec += entry.seconds
                    aggByTrack[tid] = cur
                    totalPl += entry.plays
                }
            }
        }

        if aggByTrack.isEmpty && totalSec > 0 {
            let cutoff = cal.date(byAdding: .day, value: -daysCount, to: Date()) ?? Date.distantPast
            for (tid, t) in combined.tracks where t.lastPlayedAt >= cutoff {
                aggByTrack[tid] = (t.playCount, t.secondsListened)
                totalPl += t.playCount
            }
        }

        var periodTracks: [PeriodTrackStat] = []
        for (tid, agg) in aggByTrack {
            guard agg.plays > 0 || agg.sec >= 10, let meta = combined.tracks[tid] else { continue }
            periodTracks.append(PeriodTrackStat(
                id: meta.id,
                title: meta.title,
                artist: meta.artist,
                artworkURL: meta.artworkURL,
                playCount: agg.plays,
                secondsListened: agg.sec
            ))
        }
        periodTracks.sort { ($0.playCount != $1.playCount) ? ($0.playCount > $1.playCount) : ($0.secondsListened > $1.secondsListened) }

        let artists = buildTopArtists(from: periodTracks)
        return PeriodStatsSnapshot(
            period: period,
            totalSeconds: totalSec,
            totalPlays: totalPl,
            uniqueTracks: periodTracks.count,
            topTracks: Array(periodTracks.prefix(5)),
            topArtists: Array(artists.prefix(4)),
            dailyBars: bars
        )
    }

    private func buildTopArtists(from tracks: [PeriodTrackStat]) -> [PeriodArtistStat] {
        var buckets: [String: (plays: Int, sec: Double, art: String?)] = [:]
        for t in tracks where !t.artist.isEmpty {
            var cur = buckets[t.artist] ?? (0, 0, t.artworkURL)
            cur.plays += max(1, t.playCount)
            cur.sec += t.secondsListened
            if cur.art == nil { cur.art = t.artworkURL }
            buckets[t.artist] = cur
        }
        return buckets.map { name, info in
            PeriodArtistStat(name: name, artworkURL: info.art, playCount: info.plays, secondsListened: info.sec)
        }.sorted { $0.secondsListened > $1.secondsListened }
    }

    static func formatListeningTime(_ seconds: Double) -> String {
        let totalMinutes = Int(seconds / 60.0)
        if totalMinutes < 1 { return "0 мин" }
        if totalMinutes < 60 { return "\(totalMinutes) мин" }
        let hours = totalMinutes / 60
        let mins = totalMinutes % 60
        return mins == 0 ? "\(hours) ч" : "\(hours) ч \(mins) м"
    }

    static func russianPlays(_ count: Int) -> String {
        let mod10 = count % 10
        let mod100 = count % 100
        if mod10 == 1 && mod100 != 11 { return "\(count) раз" }
        if (2...4).contains(mod10) && !(12...14).contains(mod100) { return "\(count) раза" }
        return "\(count) раз"
    }

    static func russianMinutes(_ count: Int) -> String {
        let mod10 = count % 10
        let mod100 = count % 100
        if mod10 == 1 && mod100 != 11 { return "минута" }
        if (2...4).contains(mod10) && !(12...14).contains(mod100) { return "минуты" }
        return "минут"
    }

    private func recomputePublished() {
        let combined = mergedStore()
        let weekSnap = snapshot(for: .week)
        let monthSnap = snapshot(for: .month)
        weekSeconds = weekSnap.totalSeconds
        monthSeconds = monthSnap.totalSeconds
        allTimeSeconds = combined.totalSeconds
        totalPlays = combined.totalPlays

        let allTracks = Array(combined.tracks.values)
        favoriteTrack = allTracks
            .filter { $0.playCount > 0 || $0.secondsListened >= 10 }
            .max { a, b in
                if a.playCount != b.playCount { return a.playCount < b.playCount }
                return a.secondsListened < b.secondsListened
            }

        var artistBuckets: [String: Double] = [:]
        for t in allTracks where !t.artist.isEmpty {
            artistBuckets[t.artist, default: 0] += t.secondsListened
        }
        topArtistName = artistBuckets.max(by: { $0.value < $1.value }).flatMap { $0.value >= 10 ? $0.key : nil }
        revision &+= 1
    }

    private func load() {
        let legacyURL = docsDir.appendingPathComponent("cloudx_listening_stats.json")
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(ListeningStatsStore.self, from: data) {
            store = decoded
        } else if fileURL != legacyURL,
                  let data = try? Data(contentsOf: legacyURL),
                  let decoded = try? JSONDecoder().decode(ListeningStatsStore.self, from: data) {
            store = decoded
            save()
        }
        if let rData = try? Data(contentsOf: remoteFileURL),
           let rDecoded = try? JSONDecoder().decode(ListeningStatsStore.self, from: rData) {
            remoteStore = rDecoded
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(store) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
