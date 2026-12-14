import SwiftUI
import UIKit

struct CachedTrackRecord: Codable, Identifiable, Hashable {
    var id: Int { track.id }
    let track: SCTrack
    let audioFilename: String
    let artworkFilename: String?
    let cachedAt: Date
    let fileSizeBytes: Int64
}

/// Управляет офлайн-кэшем треков и обложек в `Documents/OfflineCache`
/// для воспроизведения без интернета и без прокси, а также скачиванием плейлистов целиком.
@MainActor
final class OfflineCacheManager: ObservableObject {
    static let shared = OfflineCacheManager()

    @Published private(set) var cachedRecords: [Int: CachedTrackRecord] = [:]
    @Published private(set) var activeTrackDownloads: [Int: Double] = [:]
    @Published private(set) var activePlaylistProgress: [Int: Double] = [:]
    @Published private(set) var totalCacheBytes: Int64 = 0

    let cacheDirectory: URL
    private let indexFileURL: URL

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.cacheDirectory = docs.appendingPathComponent("OfflineCache", isDirectory: true)
        self.indexFileURL = cacheDirectory.appendingPathComponent("index.json")
        ensureDirectoryExists()
        loadIndex()
        recalculateCacheSize()
    }

    var sortedOfflineTracks: [SCTrack] {
        cachedRecords.values
            .sorted { $0.cachedAt > $1.cachedAt }
            .map(\.track)
    }

    var formattedCacheSize: String {
        if totalCacheBytes <= 0 {
            return "0 МБ"
        }
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: totalCacheBytes)
    }

    func isTrackCached(_ trackId: Int) -> Bool {
        guard let record = cachedRecords[trackId] else { return false }
        let fileURL = cacheDirectory.appendingPathComponent(record.audioFilename)
        return FileManager.default.fileExists(atPath: fileURL.path)
    }

    func localAudioURL(for trackId: Int) -> URL? {
        guard let record = cachedRecords[trackId] else { return nil }
        let url = cacheDirectory.appendingPathComponent(record.audioFilename)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func localArtworkURL(for trackId: Int) -> URL? {
        guard let record = cachedRecords[trackId], let artFile = record.artworkFilename else { return nil }
        let url = cacheDirectory.appendingPathComponent(artFile)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: - Скачивание одиночного трека (поддержка Progressive MP3 и HLS fMP4 / MP3)

    func downloadTrack(_ track: SCTrack) async throws {
        if isTrackCached(track.id) || activeTrackDownloads[track.id] != nil {
            return
        }

        ensureDirectoryExists()
        activeTrackDownloads[track.id] = 0.02
        defer {
            activeTrackDownloads.removeValue(forKey: track.id)
        }

        let resolved = try await SoundCloudAPI.shared.resolveBestStream(
            for: track,
            quality: ThemeManager.shared.qualityPreference
        )

        let session = ProxyURLSessionManager.shared.session
        let audioFilename: String
        let destinationURL: URL

        if !resolved.isHLS {
            // Прямой progressive поток (.mp3)
            audioFilename = "track_\(track.id).mp3"
            destinationURL = cacheDirectory.appendingPathComponent(audioFilename)
            let (data, _) = try await session.data(from: resolved.url)
            try data.write(to: destinationURL, options: .atomic)
            activeTrackDownloads[track.id] = 0.90
        } else {
            // HLS .m3u8 (поддержка современного SoundCloud fMP4 init.mp4 + .m4s и классического .mp3 сегментирования)
            let (audioData, ext) = try await downloadHLSStream(playlistURL: resolved.url, session: session) { [weak self] progress in
                Task { @MainActor in
                    self?.activeTrackDownloads[track.id] = min(0.92, max(0.05, progress * 0.90))
                }
            }
            audioFilename = "track_\(track.id).\(ext)"
            destinationURL = cacheDirectory.appendingPathComponent(audioFilename)
            try audioData.write(to: destinationURL, options: .atomic)
        }

        // Скачивание обложки 500x500 для полного офлайна
        var savedArtworkFilename: String?
        if let artURL = track.highResArtworkURL {
            if let (artData, _) = try? await session.data(from: artURL), UIImage(data: artData) != nil {
                let artName = "art_\(track.id).jpg"
                let artDest = cacheDirectory.appendingPathComponent(artName)
                try? artData.write(to: artDest, options: .atomic)
                savedArtworkFilename = artName
            }
        }

        let attrs = try? FileManager.default.attributesOfItem(atPath: destinationURL.path)
        let bytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

        let record = CachedTrackRecord(
            track: track,
            audioFilename: audioFilename,
            artworkFilename: savedArtworkFilename,
            cachedAt: Date(),
            fileSizeBytes: bytes
        )
        cachedRecords[track.id] = record
        saveIndex()
        recalculateCacheSize()
    }

    // MARK: - Скачивание плейлиста целиком

    func downloadPlaylist(playlistId: Int, tracks: [SCTrack]) async {
        let validTracks = tracks.filter { !$0.isBlockedInRegion }
        guard !validTracks.isEmpty else { return }
        if activePlaylistProgress[playlistId] != nil { return }

        activePlaylistProgress[playlistId] = 0.01
        defer {
            activePlaylistProgress.removeValue(forKey: playlistId)
        }

        for (index, track) in validTracks.enumerated() {
            if !isTrackCached(track.id) {
                try? await downloadTrack(track)
            }
            activePlaylistProgress[playlistId] = Double(index + 1) / Double(validTracks.count)
        }
    }

    func removeCachedTrack(_ trackId: Int) {
        guard let record = cachedRecords.removeValue(forKey: trackId) else { return }
        try? FileManager.default.removeItem(at: cacheDirectory.appendingPathComponent(record.audioFilename))
        if let art = record.artworkFilename {
            try? FileManager.default.removeItem(at: cacheDirectory.appendingPathComponent(art))
        }
        saveIndex()
        recalculateCacheSize()
    }

    func clearAllCache() {
        cachedRecords.removeAll()
        try? FileManager.default.removeItem(at: cacheDirectory)
        ensureDirectoryExists()
        ArtworkMemoryCache.shared.clear()
        recalculateCacheSize()
    }

    func recalculateCacheSize() {
        var total: Int64 = 0
        if let enumerator = FileManager.default.enumerator(
            at: cacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]
        ) {
            for case let fileURL as URL in enumerator {
                if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                   values.isRegularFile == true,
                   let size = values.fileSize {
                    total += Int64(size)
                }
            }
        }
        totalCacheBytes = total
    }

    // MARK: - Сборка HLS потока в единый медиафайл (.m4a для fMP4 AAC / .mp3 для MPEG-сегментов)

    private nonisolated func downloadHLSStream(
        playlistURL: URL,
        session: URLSession,
        onProgress: @Sendable @escaping (Double) -> Void
    ) async throws -> (Data, String) {
        let (rawM3U8, _) = try await session.data(from: playlistURL)
        guard var m3u8Text = String(data: rawM3U8, encoding: .utf8) else {
            throw URLError(.cannotDecodeContentData)
        }

        var baseURL = playlistURL

        // Если это master-плейлист (например abr_sq с #EXT-X-STREAM-INF), выбираем вариант с максимальным BANDWIDTH
        if m3u8Text.contains("#EXT-X-STREAM-INF") {
            if let variantURL = Self.extractBestVariantURL(from: m3u8Text, relativeTo: baseURL) {
                let (subData, _) = try await session.data(from: variantURL)
                if let subText = String(data: subData, encoding: .utf8) {
                    m3u8Text = subText
                    baseURL = variantURL
                }
            }
        }

        var initMapURL: URL?
        var segmentURLs: [URL] = []

        for rawLine in m3u8Text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }

            if line.hasPrefix("#EXT-X-MAP:") {
                if let uri = Self.extractQuotedURI(from: line),
                   let resolved = URL(string: uri, relativeTo: baseURL)?.absoluteURL {
                    initMapURL = resolved
                }
            } else if !line.hasPrefix("#") {
                if let segURL = URL(string: line, relativeTo: baseURL)?.absoluteURL {
                    segmentURLs.append(segURL)
                }
            }
        }

        guard !segmentURLs.isEmpty else {
            throw URLError(.cannotParseResponse)
        }

        var combined = Data()
        if let initURL = initMapURL {
            let (initData, _) = try await session.data(from: initURL)
            combined.append(initData)
        }

        for (i, segURL) in segmentURLs.enumerated() {
            let (segData, _) = try await session.data(from: segURL)
            combined.append(segData)
            onProgress(Double(i + 1) / Double(segmentURLs.count))
        }

        let fileExtension = (initMapURL != nil) ? "m4a" : "mp3"
        return (combined, fileExtension)
    }

    private nonisolated static func extractQuotedURI(from line: String) -> String? {
        guard let uriRange = line.range(of: "URI=\"") else { return nil }
        let afterStart = line[uriRange.upperBound...]
        guard let endQuote = afterStart.firstIndex(of: "\"") else { return nil }
        return String(afterStart[..<endQuote])
    }

    private nonisolated static func extractBestVariantURL(from masterM3U8: String, relativeTo baseURL: URL) -> URL? {
        let lines = masterM3U8.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var bestBandwidth = -1
        var bestURL: URL?

        for i in 0..<lines.count where lines[i].hasPrefix("#EXT-X-STREAM-INF") {
            var bw = 0
            if let bwRange = lines[i].range(of: "BANDWIDTH=") {
                let tail = lines[i][bwRange.upperBound...]
                let digits = tail.prefix { $0.isNumber }
                bw = Int(digits) ?? 0
            }
            if i + 1 < lines.count {
                let nextLine = lines[i + 1]
                if !nextLine.isEmpty, !nextLine.hasPrefix("#"),
                   let resolved = URL(string: nextLine, relativeTo: baseURL)?.absoluteURL,
                   bw >= bestBandwidth {
                    bestBandwidth = bw
                    bestURL = resolved
                }
            }
        }
        return bestURL
    }

    // MARK: - Хранение индекса кэша

    private func ensureDirectoryExists() {
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    private func loadIndex() {
        guard let data = try? Data(contentsOf: indexFileURL),
              let records = try? JSONDecoder().decode([CachedTrackRecord].self, from: data) else {
            return
        }
        var valid: [Int: CachedTrackRecord] = [:]
        for record in records {
            let path = cacheDirectory.appendingPathComponent(record.audioFilename).path
            if FileManager.default.fileExists(atPath: path) {
                valid[record.track.id] = record
            }
        }
        self.cachedRecords = valid
    }

    private func saveIndex() {
        let list = Array(cachedRecords.values)
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: indexFileURL, options: .atomic)
        }
    }
}

// MARK: - Загрузчик и SwiftUI-компонент обложек через прокси + офлайн-кэш

final class ArtworkMemoryCache {
    static let shared = ArtworkMemoryCache()
    private let cache = NSCache<NSString, UIImage>()

    private init() {
        cache.countLimit = 180
    }

    func image(for key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    func insert(_ image: UIImage, for key: String) {
        cache.setObject(image, forKey: key as NSString)
    }

    func clear() {
        cache.removeAllObjects()
    }

    func loadImage(url: URL?, trackId: Int? = nil) async -> UIImage? {
        if let trackId {
            let localURL = await MainActor.run { OfflineCacheManager.shared.localArtworkURL(for: trackId) }
            if let localURL {
                if let mem = image(for: localURL.path) { return mem }
                if let data = try? Data(contentsOf: localURL), let img = UIImage(data: data) {
                    insert(img, for: localURL.path)
                    return img
                }
            }
        }

        guard let url else { return nil }
        let key = url.absoluteString
        if let mem = image(for: key) {
            return mem
        }

        do {
            let (data, _) = try await ProxyURLSessionManager.shared.session.data(from: url)
            if let img = UIImage(data: data) {
                insert(img, for: key)
                return img
            }
        } catch {
            return nil
        }
        return nil
    }
}

struct ArtworkImageView: View {
    let url: URL?
    var trackId: Int? = nil
    var cornerRadius: CGFloat = 8
    var placeholderIcon: String = "music.note"
    var onImageLoaded: ((UIImage) -> Void)? = nil

    @State private var loadedImage: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.secondary.opacity(0.20), Color.secondary.opacity(0.08)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            if let loadedImage {
                Image(uiImage: loadedImage)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            } else {
                Image(systemName: placeholderIcon)
                    .font(.system(size: max(14, cornerRadius * 1.15), weight: .medium))
                    .foregroundStyle(.secondary.opacity(0.65))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        }
        .task(id: "\(trackId ?? 0)_\(url?.absoluteString ?? "nil")") {
            let img = await ArtworkMemoryCache.shared.loadImage(url: url, trackId: trackId)
            if let img {
                withAnimation(.easeOut(duration: 0.2)) {
                    loadedImage = img
                }
                onImageLoaded?(img)
            }
        }
    }
}

/// Аватар артиста или пользователя с аккуратным цветным градиентом и инициалами / SF Symbol,
/// если у профиля нет аватарки или SoundCloud вернул default_avatar.
struct ArtistAvatarView: View {
    let url: URL?
    let name: String
    var size: CGFloat = 36

    @State private var loadedImage: UIImage?

    private var isDefaultSoundCloudPlaceholder: Bool {
        guard let raw = url?.absoluteString.lowercased(), !raw.isEmpty else { return true }
        return raw.contains("default_avatar")
    }

    private var gradientPair: [Color] {
        let palettes: [[Color]] = [
            [Color(hex: 0x007AFF), Color(hex: 0x5856D6)],
            [Color(hex: 0xFA243C), Color(hex: 0xFF6B8B)],
            [Color(hex: 0xFF9500), Color(hex: 0xFF3B30)],
            [Color(hex: 0x34C759), Color(hex: 0x00C7BE)],
            [Color(hex: 0xAF52DE), Color(hex: 0x5E5CE6)],
            [Color(hex: 0x32ADE6), Color(hex: 0x007AFF)]
        ]
        let hash = abs(name.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) })
        return palettes[hash % palettes.count]
    }

    private var initials: String {
        let cleaned = name
            .replacingOccurrences(of: "@", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = cleaned.split(whereSeparator: { $0.isWhitespace || $0 == "_" || $0 == "-" })
        if parts.count >= 2, let first = parts[0].first, let second = parts[1].first {
            return "\(first)\(second)".uppercased()
        }
        if let first = cleaned.first {
            return String(first).uppercased()
        }
        return ""
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(
                    LinearGradient(
                        colors: gradientPair,
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            if let loadedImage {
                Image(uiImage: loadedImage)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            } else if !initials.isEmpty {
                Text(initials)
                    .font(.system(size: max(10, size * 0.40), weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
            } else {
                Image(systemName: "person.fill")
                    .font(.system(size: max(11, size * 0.44), weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay {
            Circle()
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
        }
        .task(id: url?.absoluteString ?? "none") {
            guard !isDefaultSoundCloudPlaceholder, let url else {
                loadedImage = nil
                return
            }
            let img = await ArtworkMemoryCache.shared.loadImage(url: url)
            if let img {
                withAnimation(.easeOut(duration: 0.2)) {
                    loadedImage = img
                }
            }
        }
    }
}
