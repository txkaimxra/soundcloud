import SwiftUI
import UIKit

struct CachedTrackRecord: Codable, Identifiable, Hashable {
    var id: Int { track.id }
    let track: SCTrack
    let audioFilename: String
    let artworkFilename: String?
    let cachedAt: Date
    let fileSizeBytes: Int64
    let isAutoCached: Bool

    init(
        track: SCTrack,
        audioFilename: String,
        artworkFilename: String?,
        cachedAt: Date,
        fileSizeBytes: Int64,
        isAutoCached: Bool = false
    ) {
        self.track = track
        self.audioFilename = audioFilename
        self.artworkFilename = artworkFilename
        self.cachedAt = cachedAt
        self.fileSizeBytes = fileSizeBytes
        self.isAutoCached = isAutoCached
    }

    enum CodingKeys: String, CodingKey {
        case track
        case audioFilename
        case artworkFilename
        case cachedAt
        case fileSizeBytes
        case isAutoCached
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.track = try c.decode(SCTrack.self, forKey: .track)
        self.audioFilename = try c.decode(String.self, forKey: .audioFilename)
        self.artworkFilename = try c.decodeIfPresent(String.self, forKey: .artworkFilename)
        self.cachedAt = try c.decode(Date.self, forKey: .cachedAt)
        self.fileSizeBytes = try c.decode(Int64.self, forKey: .fileSizeBytes)
        self.isAutoCached = (try? c.decodeIfPresent(Bool.self, forKey: .isAutoCached)) ?? false
    }

    var formattedSize: String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: fileSizeBytes)
    }
}

/// Управляет офлайн-кэшем и автокэшированием треков и обложек в `Documents/OfflineCache`
/// с лимитом размера, LRU-очисткой и параллельной сборкой HLS потоков.
@MainActor
final class OfflineCacheManager: ObservableObject {
    static let shared = OfflineCacheManager()

    @Published private(set) var cachedRecords: [Int: CachedTrackRecord] = [:]
    @Published private(set) var activeTrackDownloads: [Int: Double] = [:]
    @Published private(set) var activePlaylistProgress: [Int: Double] = [:]
    @Published private(set) var totalCacheBytes: Int64 = 0

    @Published var autoCacheEnabled: Bool {
        didSet { UserDefaults.standard.set(autoCacheEnabled, forKey: Keys.autoCacheEnabled) }
    }

    @Published var cacheSizeLimit: CacheSizeLimit {
        didSet {
            UserDefaults.standard.set(cacheSizeLimit.rawValue, forKey: Keys.cacheSizeLimit)
            enforceCacheLimit()
        }
    }

    let cacheDirectory: URL
    let tempStreamDirectory: URL
    private let indexFileURL: URL

    private enum Keys {
        static let autoCacheEnabled = "sc.cache.autoEnabled"
        static let cacheSizeLimit = "sc.cache.sizeLimit"
    }

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.cacheDirectory = docs.appendingPathComponent("OfflineCache", isDirectory: true)
        self.indexFileURL = cacheDirectory.appendingPathComponent("index.json")

        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        self.tempStreamDirectory = caches.appendingPathComponent("StreamTemp", isDirectory: true)

        if UserDefaults.standard.object(forKey: Keys.autoCacheEnabled) == nil {
            self.autoCacheEnabled = true
        } else {
            self.autoCacheEnabled = UserDefaults.standard.bool(forKey: Keys.autoCacheEnabled)
        }

        let savedLimit = UserDefaults.standard.object(forKey: Keys.cacheSizeLimit) as? Int64 ?? CacheSizeLimit.gb3.rawValue
        self.cacheSizeLimit = CacheSizeLimit(rawValue: savedLimit) ?? .gb3

        ensureDirectoryExists()
        loadIndex()
        recalculateCacheSize()
    }

    var sortedCachedRecords: [CachedTrackRecord] {
        cachedRecords.values.sorted { $0.cachedAt > $1.cachedAt }
    }

    var sortedOfflineTracks: [SCTrack] {
        sortedCachedRecords.map(\.track)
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

    func tempPlaybackURL(for trackId: Int) -> URL? {
        for ext in ["m4a", "mp3"] {
            let candidate = tempStreamDirectory.appendingPathComponent("temp_\(trackId).\(ext)")
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    func localArtworkURL(for trackId: Int) -> URL? {
        guard let record = cachedRecords[trackId], let artFile = record.artworkFilename else { return nil }
        let url = cacheDirectory.appendingPathComponent(artFile)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: - Быстрая подготовка локального файла для DSP-движка (AVAudioEngine) и автокэширования

    /// Загружает аудиопоток в локальный файл (в постоянный кэш, если включено автокэширование,
    /// либо во временную папку StreamTemp для работы эквалайзера, Preamp и кроссфейда).
    func prepareLocalFileForPlayback(
        track: SCTrack,
        resolved: ResolvedAudioStream
    ) async throws -> URL {
        if let existing = localAudioURL(for: track.id) {
            return existing
        }
        if let tempExisting = tempPlaybackURL(for: track.id) {
            return tempExisting
        }

        ensureDirectoryExists()
        let session = ProxyURLSessionManager.shared.session
        let audioData: Data
        let ext: String

        if !resolved.isHLS {
            let (data, _) = try await session.data(from: resolved.url)
            audioData = data
            ext = "mp3"
        } else {
            let (data, resolvedExt) = try await downloadHLSStream(playlistURL: resolved.url, session: session) { _ in }
            audioData = data
            ext = resolvedExt
        }

        if Task.isCancelled { throw CancellationError() }

        if autoCacheEnabled {
            let audioFilename = "track_\(track.id).\(ext)"
            let dest = cacheDirectory.appendingPathComponent(audioFilename)
            try audioData.write(to: dest, options: .atomic)

            var savedArtworkFilename: String?
            if let artURL = track.highResArtworkURL,
               let (artData, _) = try? await session.data(from: artURL),
               UIImage(data: artData) != nil {
                let artName = "art_\(track.id).jpg"
                let artDest = cacheDirectory.appendingPathComponent(artName)
                try? artData.write(to: artDest, options: .atomic)
                savedArtworkFilename = artName
            }

            let record = CachedTrackRecord(
                track: track,
                audioFilename: audioFilename,
                artworkFilename: savedArtworkFilename,
                cachedAt: Date(),
                fileSizeBytes: Int64(audioData.count),
                isAutoCached: true
            )
            cachedRecords[track.id] = record
            saveIndex()
            recalculateCacheSize()
            enforceCacheLimit(excludingTrackID: track.id)
            return dest
        } else {
            let tempFile = tempStreamDirectory.appendingPathComponent("temp_\(track.id).\(ext)")
            try audioData.write(to: tempFile, options: .atomic)
            trimTempDirectory(keepLatestCount: 4, excludingURL: tempFile)
            return tempFile
        }
    }

    // MARK: - Ручное скачивание одиночного трека

    func downloadTrack(_ track: SCTrack, isAutoCached: Bool = false) async throws {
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
            audioFilename = "track_\(track.id).mp3"
            destinationURL = cacheDirectory.appendingPathComponent(audioFilename)
            let (data, _) = try await session.data(from: resolved.url)
            try data.write(to: destinationURL, options: .atomic)
            activeTrackDownloads[track.id] = 0.90
        } else {
            let (audioData, ext) = try await downloadHLSStream(playlistURL: resolved.url, session: session) { [weak self] progress in
                Task { @MainActor in
                    self?.activeTrackDownloads[track.id] = min(0.92, max(0.05, progress * 0.90))
                }
            }
            audioFilename = "track_\(track.id).\(ext)"
            destinationURL = cacheDirectory.appendingPathComponent(audioFilename)
            try audioData.write(to: destinationURL, options: .atomic)
        }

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
            fileSizeBytes: bytes,
            isAutoCached: isAutoCached
        )
        cachedRecords[track.id] = record
        saveIndex()
        recalculateCacheSize()
        enforceCacheLimit(excludingTrackID: track.id)
    }

    // MARK: - Скачивание плейлиста целиком

    func downloadPlaylist(playlistId: Int, tracks: [SCTrack]) async {
        let validTracks = tracks.filter { !$0.isBlockedInRegion && !$0.isPreviewOnly }
        guard !validTracks.isEmpty else { return }
        if activePlaylistProgress[playlistId] != nil { return }

        activePlaylistProgress[playlistId] = 0.01
        defer {
            activePlaylistProgress.removeValue(forKey: playlistId)
        }

        for (index, track) in validTracks.enumerated() {
            if !isTrackCached(track.id) {
                try? await downloadTrack(track, isAutoCached: false)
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
        try? FileManager.default.removeItem(at: tempStreamDirectory)
        ensureDirectoryExists()
        ArtworkMemoryCache.shared.clear()
        recalculateCacheSize()
    }

    func enforceCacheLimit(excludingTrackID: Int? = nil) {
        let limitBytes = cacheSizeLimit.rawValue
        guard limitBytes > 0, totalCacheBytes > limitBytes else { return }

        // Сначала очищаем старые автокэшированные треки, затем при необходимости старые скачанные
        let candidates = cachedRecords.values
            .filter { $0.track.id != excludingTrackID }
            .sorted { lhs, rhs in
                if lhs.isAutoCached != rhs.isAutoCached {
                    return lhs.isAutoCached && !rhs.isAutoCached
                }
                return lhs.cachedAt < rhs.cachedAt
            }

        var currentTotal = totalCacheBytes
        var changed = false

        for record in candidates {
            guard currentTotal > limitBytes else { break }
            cachedRecords.removeValue(forKey: record.track.id)
            try? FileManager.default.removeItem(at: cacheDirectory.appendingPathComponent(record.audioFilename))
            if let art = record.artworkFilename {
                try? FileManager.default.removeItem(at: cacheDirectory.appendingPathComponent(art))
            }
            currentTotal -= record.fileSizeBytes
            changed = true
        }

        if changed {
            saveIndex()
            recalculateCacheSize()
        }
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

    private func trimTempDirectory(keepLatestCount: Int, excludingURL: URL) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: tempStreamDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return }

        let sorted = files.sorted { a, b in
            let d1 = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let d2 = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return d1 > d2
        }

        for file in sorted.dropFirst(keepLatestCount) where file != excludingURL {
            try? FileManager.default.removeItem(at: file)
        }
    }

    // MARK: - Параллельная сборка HLS потока (в 5-6 раз быстрее последовательной)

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

        // Параллельная загрузка сегментов окном до 6 одновременных запросов с сохранением строгого порядка
        let totalCount = segmentURLs.count
        var orderedSegments = Array<Data?>(repeating: nil, count: totalCount)
        var completed = 0
        let maxConcurrency = 6

        try await withThrowingTaskGroup(of: (Int, Data).self) { group in
            var nextIndex = 0
            while nextIndex < min(maxConcurrency, totalCount) {
                let idx = nextIndex
                let url = segmentURLs[idx]
                group.addTask {
                    let (segData, _) = try await session.data(from: url)
                    return (idx, segData)
                }
                nextIndex += 1
            }

            for try await (idx, segData) in group {
                orderedSegments[idx] = segData
                completed += 1
                onProgress(Double(completed) / Double(totalCount))

                if nextIndex < totalCount {
                    let nextIdx = nextIndex
                    let url = segmentURLs[nextIdx]
                    group.addTask {
                        let (data, _) = try await session.data(from: url)
                        return (nextIdx, data)
                    }
                    nextIndex += 1
                }
            }
        }

        for chunk in orderedSegments {
            if let chunk {
                combined.append(chunk)
            }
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
        try? FileManager.default.createDirectory(at: tempStreamDirectory, withIntermediateDirectories: true)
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

// MARK: - Общий высокоскоростной in-memory кэш обложек (NSCache<NSURL, UIImage>) с фоновым декодированием

final class ArtworkMemoryCache {
    static let shared = ArtworkMemoryCache()
    private let cache = NSCache<NSURL, UIImage>()

    private init() {
        cache.countLimit = 260
        cache.totalCostLimit = 90 * 1024 * 1024 // ~90 МБ RAM под готовые декодированные обложки
    }

    func image(for url: URL) -> UIImage? {
        cache.object(forKey: url as NSURL)
    }

    func insert(_ image: UIImage, for url: URL) {
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        cache.setObject(image, forKey: url as NSURL, cost: max(1, cost))
    }

    func clear() {
        cache.removeAllObjects()
    }

    /// Мгновенная синхронная проверка RAM-кэша (без await) — обложка появляется в кадр 0 без мигания.
    func cachedImageSync(url: URL?) -> UIImage? {
        guard let url else { return nil }
        return cache.object(forKey: url as NSURL)
    }

    func loadImage(url: URL?, trackId: Int? = nil) async -> UIImage? {
        // 1. Быстрая проверка RAM по удалённому URL
        if let url, let mem = image(for: url) {
            return mem
        }

        // 2. Проверка локальной офлайн-обложки
        if let trackId {
            let localURL = await MainActor.run { OfflineCacheManager.shared.localArtworkURL(for: trackId) }
            if let localURL {
                if let mem = image(for: localURL) {
                    if let url { insert(mem, for: url) }
                    return mem
                }
                let decoded: UIImage? = await Task.detached(priority: .userInitiated) {
                    guard let data = try? Data(contentsOf: localURL),
                          let raw = UIImage(data: data) else { return nil }
                    return raw.preparingForDisplay() ?? raw
                }.value
                if let decoded {
                    insert(decoded, for: localURL)
                    if let url { insert(decoded, for: url) }
                    return decoded
                }
            }
        }

        guard let url else { return nil }
        if let mem = image(for: url) {
            return mem
        }

        do {
            let (data, _) = try await ProxyURLSessionManager.shared.session.data(from: url)
            // Декодируем UIImage строго в фоне, чтобы не нагружать MainActor на 120Hz
            let decoded: UIImage? = await Task.detached(priority: .userInitiated) {
                guard let raw = UIImage(data: data) else { return nil }
                return raw.preparingForDisplay() ?? raw
            }.value
            if let decoded {
                insert(decoded, for: url)
                return decoded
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

    init(
        url: URL?,
        trackId: Int? = nil,
        cornerRadius: CGFloat = 8,
        placeholderIcon: String = "music.note",
        onImageLoaded: ((UIImage) -> Void)? = nil
    ) {
        self.url = url
        self.trackId = trackId
        self.cornerRadius = cornerRadius
        self.placeholderIcon = placeholderIcon
        self.onImageLoaded = onImageLoaded
        // Мгновенно подхватываем готовую картинку из RAM-кэша до первого рендера!
        _loadedImage = State(initialValue: ArtworkMemoryCache.shared.cachedImageSync(url: url))
    }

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
            if let cached = ArtworkMemoryCache.shared.cachedImageSync(url: url) {
                loadedImage = cached
                onImageLoaded?(cached)
                return
            }
            let img = await ArtworkMemoryCache.shared.loadImage(url: url, trackId: trackId)
            if let img {
                withAnimation(.easeOut(duration: 0.18)) {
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
