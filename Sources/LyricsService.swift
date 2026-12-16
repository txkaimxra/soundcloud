import Foundation

// MARK: - Модели текстов песен (LRCLIB караоке + Genius фоллбэк)

enum LyricsSource: String, Codable {
    case lrclib
    case genius

    var displayTitle: String {
        switch self {
        case .lrclib: return "LRCLIB • Синхронизировано"
        case .genius: return "Genius • Текст песни"
        }
    }
}

struct LyricLine: Identifiable, Codable, Equatable {
    let id: Int
    let time: TimeInterval
    let text: String
}

struct CachedLyrics: Codable, Equatable {
    let syncedLines: [LyricLine]
    let plainText: String?
    let source: LyricsSource
    let matchedQuery: String

    var isSynced: Bool {
        !syncedLines.isEmpty
    }
}

// MARK: - Сервис поиска и кэширования текстов песен (LRCLIB -> Genius)

actor LyricsService {
    static let shared = LyricsService()

    private var memoryCache: [Int: CachedLyrics] = [:]
    private let cacheDirectory: URL
    private let directSession: URLSession

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        self.cacheDirectory = caches.appendingPathComponent("LyricsCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)

        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 18
        cfg.connectionProxyDictionary = [:]
        self.directSession = URLSession(configuration: cfg)
    }

    /// Пробует прямой запрос (обходит Cloudflare 403 на VPN/датацентр-прокси), при ошибке откатывается на прокси-сессию
    private func fetchLyricsData(for request: URLRequest, proxySession: URLSession) async -> Data? {
        if let (data, resp) = try? await directSession.data(for: request),
           (resp as? HTTPURLResponse)?.statusCode == 200 {
            return data
        }
        if let (data, resp) = try? await proxySession.data(for: request),
           (resp as? HTTPURLResponse)?.statusCode == 200 {
            return data
        }
        return nil
    }

    nonisolated static func normalizedTokens(_ s: String) -> [String] {
        let lowered = s.lowercased()
        let cleaned = lowered.replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression)
        return cleaned
            .split(separator: " ")
            .map(String.init)
            .filter { $0.count >= 2 }
    }

    nonisolated static func artistMatches(expected: String, candidate: String) -> Bool {
        let exp = expected.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cand = candidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !exp.isEmpty, !cand.isEmpty else { return false }
        if cand.contains(exp) || exp.contains(cand) { return true }
        let expTokens = Set(normalizedTokens(exp))
        let candTokens = Set(normalizedTokens(cand))
        return !expTokens.isDisjoint(with: candTokens)
    }

    // MARK: - Умная очистка SoundCloud-названий

    nonisolated static func cleanTrackQuery(rawTitle: String, rawArtist: String) -> (artist: String, title: String) {
        func stripNoise(_ input: String) -> String {
            var s = input
            // Удаляем содержимое скобок (...) и [...]
            let bracketPatterns = [
                #"\([^)]*\)"#,
                #"\[[^\]]*\]"#,
                #"\{[^}]*\}"#
            ]
            for pat in bracketPatterns {
                if let regex = try? NSRegularExpression(pattern: pat) {
                    let range = NSRange(s.startIndex..<s.endIndex, in: s)
                    s = regex.stringByReplacingMatches(in: s, range: range, withTemplate: " ")
                }
            }

            // Удаляем служебные слова SoundCloud (prod., feat., ft., official, slowed, reverb, sped up и т.п.)
            let noisePatterns = [
                #"(?i)\b(prod\.?\s*by\s+[^\-\|]+|prod\.?\s+[^\-\|]+)"#,
                #"(?i)\b(feat\.?|ft\.?|featuring)\s+[^\-\|]+"#,
                #"(?i)\b(official\s*(audio|video|music\s*video|lyric\s*video)?|audio|slowed|reverb|sped\s*up|nightcore|bass\s*boosted|lyrics|hq|hd|free\s*dl|out\s*now)\b"#,
                #"(?i)\+"#
            ]
            for pat in noisePatterns {
                if let regex = try? NSRegularExpression(pattern: pat) {
                    let range = NSRange(s.startIndex..<s.endIndex, in: s)
                    s = regex.stringByReplacingMatches(in: s, range: range, withTemplate: " ")
                }
            }

            return s
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—|•:")))
        }

        let cleanRaw = stripNoise(rawTitle)
        let separators = [" - ", " — ", " – ", " | "]

        for sep in separators {
            if let range = cleanRaw.range(of: sep) {
                let left = String(cleanRaw[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let right = String(cleanRaw[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !left.isEmpty && !right.isEmpty {
                    return (stripNoise(left), stripNoise(right))
                }
            }
        }

        return (stripNoise(rawArtist), cleanRaw)
    }

    // MARK: - Получение текста для трека (кэш -> LRCLIB -> Genius)

    func fetchLyrics(for track: SCTrack, forceRefresh: Bool = false) async -> CachedLyrics? {
        if !forceRefresh {
            if let mem = memoryCache[track.id] {
                return mem
            }
            if let disk = loadFromDisk(trackID: track.id) {
                memoryCache[track.id] = disk
                return disk
            }
        }

        let cleaned = Self.cleanTrackQuery(rawTitle: track.displayTitle, rawArtist: track.artistName)
        let combinedQuery = [cleaned.artist, cleaned.title]
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        let result = await performSearch(
            artist: cleaned.artist,
            title: cleaned.title,
            fullQuery: combinedQuery.isEmpty ? track.displayTitle : combinedQuery,
            durationSeconds: track.realTrackDurationSeconds
        )

        if let result {
            memoryCache[track.id] = result
            saveToDisk(result, trackID: track.id)
        }
        return result
    }

    /// Ручной поиск текста по исправленному пользователем запросу
    func searchLyricsManually(trackID: Int, query: String) async -> CachedLyrics? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let cleaned = Self.cleanTrackQuery(rawTitle: trimmed, rawArtist: "")
        let result = await performSearch(
            artist: cleaned.artist,
            title: cleaned.title.isEmpty ? trimmed : cleaned.title,
            fullQuery: trimmed,
            durationSeconds: 0
        )

        if let result {
            memoryCache[trackID] = result
            saveToDisk(result, trackID: trackID)
        }
        return result
    }

    private func performSearch(
        artist: String,
        title: String,
        fullQuery: String,
        durationSeconds: TimeInterval
    ) async -> CachedLyrics? {
        let session = await MainActor.run { ProxyURLSessionManager.shared.session }

        // ШАГ 1: LRCLIB (/api/get + /api/search с обязательной проверкой совпадения артиста)
        var plainFallback: CachedLyrics?

        if !artist.isEmpty && !title.isEmpty,
           let direct = await fetchLRCLIBDirect(artist: artist, title: title, duration: durationSeconds, session: session) {
            if direct.isSynced {
                return direct
            }
            plainFallback = direct
        }

        if let searched = await fetchLRCLIBSearch(
            query: fullQuery,
            expectedArtist: artist,
            duration: durationSeconds,
            session: session
        ) {
            if searched.isSynced {
                return searched
            }
            if plainFallback == nil {
                plainFallback = searched
            }
        }

        // ШАГ 2: Genius (полный запрос "артист название" — приоритетнее слепого поиска по одному названию!)
        if let geniusLyrics = await fetchGeniusLyrics(
            query: fullQuery,
            expectedArtist: artist,
            expectedTitle: title,
            session: session
        ) {
            return geniusLyrics
        }

        if let plainFallback {
            return plainFallback
        }

        // ШАГ 3: Если на SoundCloud трек залит с фан-аккаунта и Genius по паре не нашёл — пробуем по одному названию
        if !title.isEmpty && title.lowercased() != fullQuery.lowercased() {
            if let geniusTitle = await fetchGeniusLyrics(
                query: title,
                expectedArtist: "",
                expectedTitle: title,
                session: session
            ) {
                return geniusTitle
            }
            if let titleOnly = await fetchLRCLIBSearch(
                query: title,
                expectedArtist: "",
                duration: durationSeconds,
                strictDurationTolerance: durationSeconds > 15 ? 5.0 : nil,
                requireExactTitle: title,
                session: session
            ) {
                return titleOnly
            }
        }

        return nil
    }

    // MARK: - Шаг 1: LRCLIB API

    private struct LRCLIBRecord: Decodable {
        let trackName: String?
        let artistName: String?
        let duration: Double?
        let plainLyrics: String?
        let syncedLyrics: String?
    }

    private func fetchLRCLIBDirect(
        artist: String,
        title: String,
        duration: TimeInterval,
        session: URLSession
    ) async -> CachedLyrics? {
        var comps = URLComponents(string: "https://lrclib.net/api/get")
        var items = [
            URLQueryItem(name: "artist_name", value: artist),
            URLQueryItem(name: "track_name", value: title)
        ]
        if duration > 15 {
            items.append(URLQueryItem(name: "duration", value: "\(Int(duration.rounded()))"))
        }
        comps?.queryItems = items
        guard let url = comps?.url else { return nil }

        var req = URLRequest(url: url)
        req.setValue("SoundCloudPlus-iOS/1.1", forHTTPHeaderField: "User-Agent")

        guard let data = await fetchLyricsData(for: req, proxySession: session),
              let rec = try? JSONDecoder().decode(LRCLIBRecord.self, from: data) else {
            return nil
        }

        return buildLyrics(from: rec, query: "\(artist) - \(title)")
    }

    private func fetchLRCLIBSearch(
        query: String,
        expectedArtist: String,
        duration: TimeInterval,
        strictDurationTolerance: TimeInterval? = nil,
        requireExactTitle: String? = nil,
        session: URLSession
    ) async -> CachedLyrics? {
        var comps = URLComponents(string: "https://lrclib.net/api/search")
        comps?.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = comps?.url else { return nil }

        var req = URLRequest(url: url)
        req.setValue("SoundCloudPlus-iOS/1.1", forHTTPHeaderField: "User-Agent")

        guard let data = await fetchLyricsData(for: req, proxySession: session),
              let records = try? JSONDecoder().decode([LRCLIBRecord].self, from: data),
              !records.isEmpty else {
            return nil
        }

        var candidates = records
        if !expectedArtist.isEmpty {
            let artistFiltered = candidates.filter { rec in
                Self.artistMatches(expected: expectedArtist, candidate: rec.artistName ?? "")
            }
            guard !artistFiltered.isEmpty else { return nil }
            candidates = artistFiltered
        }
        if let reqTitle = requireExactTitle, !reqTitle.isEmpty {
            let targetNorm = Self.normalizedTokens(reqTitle).joined(separator: " ")
            candidates = candidates.filter { rec in
                let recNorm = Self.normalizedTokens(rec.trackName ?? "").joined(separator: " ")
                return !targetNorm.isEmpty && recNorm == targetNorm
            }
        }
        if let tol = strictDurationTolerance, duration > 15 {
            candidates = candidates.filter { rec in
                guard let d = rec.duration else { return false }
                return abs(d - duration) <= tol
            }
        }
        guard !candidates.isEmpty else { return nil }

        // Приоритет записям с syncedLyrics и ближайшей длительностью
        let sorted = candidates.sorted { a, b in
            let aHasSync = !(a.syncedLyrics ?? "").isEmpty
            let bHasSync = !(b.syncedLyrics ?? "").isEmpty
            if aHasSync != bHasSync { return aHasSync }
            if duration > 15, let da = a.duration, let db = b.duration {
                return abs(da - duration) < abs(db - duration)
            }
            return false
        }

        for rec in sorted {
            if let built = buildLyrics(from: rec, query: query) {
                return built
            }
        }
        return nil
    }

    private func buildLyrics(from rec: LRCLIBRecord, query: String) -> CachedLyrics? {
        if let rawSync = rec.syncedLyrics, !rawSync.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let parsed = Self.parseLRC(rawSync)
            if !parsed.isEmpty {
                return CachedLyrics(
                    syncedLines: parsed,
                    plainText: rec.plainLyrics,
                    source: .lrclib,
                    matchedQuery: query
                )
            }
        }

        if let plain = rec.plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines), !plain.isEmpty {
            return CachedLyrics(
                syncedLines: [],
                plainText: plain,
                source: .lrclib,
                matchedQuery: query
            )
        }
        return nil
    }

    /// Парсит `.lrc` таймкоды формата `[mm:ss.xx]` или `[mm:ss.xxx]`
    nonisolated static func parseLRC(_ raw: String) -> [LyricLine] {
        guard let regex = try? NSRegularExpression(pattern: #"\[(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?\]"#) else {
            return []
        }

        var rawEntries: [(TimeInterval, String)] = []

        for line in raw.components(separatedBy: .newlines) {
            let nsLine = line as NSString
            let matches = regex.matches(in: line, range: NSRange(location: 0, length: nsLine.length))
            guard !matches.isEmpty else { continue }

            let lastEnd = matches.last!.range.location + matches.last!.range.length
            let lyricText = nsLine.substring(from: lastEnd).trimmingCharacters(in: .whitespacesAndNewlines)
            if lyricText.isEmpty { continue }

            for match in matches {
                let minsStr = nsLine.substring(with: match.range(at: 1))
                let secsStr = nsLine.substring(with: match.range(at: 2))
                var fracSeconds: Double = 0
                if match.range(at: 3).location != NSNotFound {
                    let fracStr = nsLine.substring(with: match.range(at: 3))
                    if let fracVal = Double(fracStr) {
                        fracSeconds = fracStr.count == 3 ? (fracVal / 1000.0) : (fracVal / pow(10.0, Double(fracStr.count)))
                    }
                }
                let time = (Double(minsStr) ?? 0) * 60.0 + (Double(secsStr) ?? 0) + fracSeconds
                rawEntries.append((time, lyricText))
            }
        }

        rawEntries.sort { $0.0 < $1.0 }
        return rawEntries.enumerated().map { idx, item in
            LyricLine(id: idx, time: item.0, text: item.1)
        }
    }

    // MARK: - Шаг 2: Фоллбэк на Genius (через ProxyURLSessionManager)

    private func fetchGeniusLyrics(
        query: String,
        expectedArtist: String,
        expectedTitle: String,
        session: URLSession
    ) async -> CachedLyrics? {
        var comps = URLComponents(string: "https://genius.com/api/search/multi")
        comps?.queryItems = [
            URLQueryItem(name: "per_page", value: "5"),
            URLQueryItem(name: "q", value: query)
        ]
        guard let searchURL = comps?.url else { return nil }

        var req = URLRequest(url: searchURL)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("ru-RU,ru;q=0.9,en-US;q=0.8,en;q=0.7", forHTTPHeaderField: "Accept-Language")

        guard let data = await fetchLyricsData(for: req, proxySession: session),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let responseDict = json["response"] as? [String: Any],
              let sections = responseDict["sections"] as? [[String: Any]] else {
            return nil
        }

        var scoredHits: [(score: Int, url: String)] = []
        for section in sections {
            guard let hits = section["hits"] as? [[String: Any]] else { continue }
            for hit in hits {
                guard let type = hit["type"] as? String, type == "song",
                      let result = hit["result"] as? [String: Any],
                      let urlStr = result["url"] as? String else { continue }
                let fullTitle = (result["full_title"] as? String) ?? ""
                let songTitle = (result["title"] as? String) ?? ""
                let artistNames = (result["artist_names"] as? String) ?? ""
                let lowerArtist = artistNames.lowercased()
                if lowerArtist.contains("genius russia") || lowerArtist == "genius" {
                    continue
                }
                var score = 0
                if !expectedArtist.isEmpty {
                    if Self.artistMatches(expected: expectedArtist, candidate: artistNames) ||
                       Self.artistMatches(expected: expectedArtist, candidate: fullTitle) {
                        score += 50
                    }
                }
                if !expectedTitle.isEmpty {
                    if Self.artistMatches(expected: expectedTitle, candidate: songTitle) ||
                       Self.artistMatches(expected: expectedTitle, candidate: fullTitle) {
                        score += 40
                    }
                }
                if !expectedArtist.isEmpty && score < 40 {
                    continue
                }
                scoredHits.append((score, urlStr))
            }
        }

        scoredHits.sort { $0.score > $1.score }
        guard let pageURLStr = scoredHits.first?.url, let pageURL = URL(string: pageURLStr) else {
            return nil
        }

        var pageReq = URLRequest(url: pageURL)
        pageReq.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")

        guard let htmlData = await fetchLyricsData(for: pageReq, proxySession: session) else {
            return nil
        }

        let html = String(decoding: htmlData, as: UTF8.self)
        guard let extracted = Self.extractGeniusLyricsFromHTML(html), !extracted.isEmpty else {
            return nil
        }

        return CachedLyrics(
            syncedLines: [],
            plainText: extracted,
            source: .genius,
            matchedQuery: query
        )
    }

    /// Извлекает текст из всех блоков `data-lyrics-container="true"` на странице Genius с очисткой HTML
    nonisolated static func extractGeniusLyricsFromHTML(_ html: String) -> String? {
        let marker = "data-lyrics-container=\"true\""
        var chunks: [String] = []
        var searchStart = html.startIndex

        while let markerRange = html.range(of: marker, range: searchStart..<html.endIndex) {
            guard let openTagEnd = html.range(of: ">", range: markerRange.upperBound..<html.endIndex) else {
                break
            }

            // Ищем закрывающий </div> с учётом вложенных <div>
            var depth = 1
            var cursor = openTagEnd.upperBound
            var blockEnd: String.Index?

            while cursor < html.endIndex && depth > 0 {
                let nextOpen = html.range(of: "<div", options: .caseInsensitive, range: cursor..<html.endIndex)
                let nextClose = html.range(of: "</div>", options: .caseInsensitive, range: cursor..<html.endIndex)

                guard let closeRange = nextClose else { break }

                if let openRange = nextOpen, openRange.lowerBound < closeRange.lowerBound {
                    depth += 1
                    cursor = openRange.upperBound
                } else {
                    depth -= 1
                    if depth == 0 {
                        blockEnd = closeRange.lowerBound
                    }
                    cursor = closeRange.upperBound
                }
            }

            if let endIdx = blockEnd {
                let rawBlock = String(html[openTagEnd.upperBound..<endIdx])
                chunks.append(cleanHTMLToPlainText(rawBlock))
                searchStart = endIdx
            } else {
                break
            }
        }

        let joined = chunks
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return joined.isEmpty ? nil : joined
    }

    private nonisolated static func stripExcludedDivs(_ input: String) -> String {
        var s = input
        let marker = "data-exclude-from-selection=\"true\""
        while let markerRange = s.range(of: marker) {
            guard let divStart = s.range(of: "<div", options: [.backwards, .caseInsensitive], range: s.startIndex..<markerRange.lowerBound),
                  let openEnd = s.range(of: ">", range: markerRange.upperBound..<s.endIndex) else {
                break
            }
            var depth = 1
            var cursor = openEnd.upperBound
            var removeEnd: String.Index?
            while cursor < s.endIndex && depth > 0 {
                let nextOpen = s.range(of: "<div", options: .caseInsensitive, range: cursor..<s.endIndex)
                let nextClose = s.range(of: "</div>", options: .caseInsensitive, range: cursor..<s.endIndex)
                guard let closeRange = nextClose else { break }
                if let openRange = nextOpen, openRange.lowerBound < closeRange.lowerBound {
                    depth += 1
                    cursor = openRange.upperBound
                } else {
                    depth -= 1
                    if depth == 0 {
                        removeEnd = closeRange.upperBound
                    }
                    cursor = closeRange.upperBound
                }
            }
            if let endIdx = removeEnd {
                s.removeSubrange(divStart.lowerBound..<endIdx)
            } else {
                break
            }
        }
        return s
    }

    private nonisolated static func cleanHTMLToPlainText(_ raw: String) -> String {
        var s = stripExcludedDivs(raw)
        s = s.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"</p>|</div>"#, with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)

        let entities: [(String, String)] = [
            ("&amp;", "&"),
            ("&quot;", "\""),
            ("&#x27;", "'"),
            ("&#39;", "'"),
            ("&apos;", "'"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&nbsp;", " ")
        ]
        for (k, v) in entities {
            s = s.replacingOccurrences(of: k, with: v)
        }
        return s
    }

    // MARK: - Локальный дисковый кэш

    private func fileURL(for trackID: Int) -> URL {
        cacheDirectory.appendingPathComponent("lyrics_v2_\(trackID).json")
    }

    private func loadFromDisk(trackID: Int) -> CachedLyrics? {
        guard let data = try? Data(contentsOf: fileURL(for: trackID)) else { return nil }
        return try? JSONDecoder().decode(CachedLyrics.self, from: data)
    }

    private func saveToDisk(_ lyrics: CachedLyrics, trackID: Int) {
        if let data = try? JSONEncoder().encode(lyrics) {
            try? data.write(to: fileURL(for: trackID), options: .atomic)
        }
    }

    func seedDemoLyrics(_ lyrics: CachedLyrics, forTrackID trackID: Int) {
        memoryCache[trackID] = lyrics
    }
}
