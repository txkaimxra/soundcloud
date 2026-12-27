import AVFoundation
import Foundation
import SwiftUI
import UIKit
import WebKit

// MARK: - Модель варианта источника звука для автофоллбэка и ручного выбора («Выбрать источник звука»)

struct AudioSourceOption: Identifiable, Equatable {
    enum SourceKind: Equatable {
        case soundCloud(SCTrack)
        case youTube(videoID: String)
    }

    let id: String
    let title: String
    let channelName: String
    let sourceLabel: String // "YouTube" или "SoundCloud"
    let durationSeconds: TimeInterval
    let score: Int
    let kind: SourceKind

    var formattedDuration: String {
        TimeFormatter.formatSeconds(durationSeconds)
    }

    var isTopicOrOfficial: Bool {
        let lower = channelName.lowercased()
        return lower.contains("- topic") || lower.hasSuffix("topic") || title.lowercased().contains("official audio")
    }
}

// MARK: - Слабая обёртка для WKScriptMessageHandler (предотвращает retain cycle WKUserContentController)

private final class WeakScriptMessageProxy: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

// MARK: - Резервный плеер на базе официального YouTube IFrame Player API (https://www.youtube.com/iframe_api)

@MainActor
final class YouTubeEmbedPlayer: NSObject, ObservableObject, WKScriptMessageHandler, WKNavigationDelegate {
    static let shared = YouTubeEmbedPlayer()

    let webView: WKWebView

    var onTimeUpdate: ((TimeInterval, TimeInterval) -> Void)?
    var onStateChange: ((Bool, Bool) -> Void)? // (isPlaying, isBuffering)
    var onEnded: (() -> Void)?
    var onUnplayableError: (() -> Void)?

    private(set) var activeVideoID: String?
    private var isIFrameAPIReady: Bool = false
    private var isBootstrapLoaded: Bool = false
    private var candidateVideoIDs: [String] = []
    private var currentCandidateIndex: Int = 0
    private var pendingStartSeconds: TimeInterval = 0
    private var desiredPlaybackRate: Double = 1.0
    private var desiredVolumePercent: Int = 100
    private var isActiveSession: Bool = false

    private var optionsCache: [Int: [AudioSourceOption]] = [:]

    /// Жёсткий стоп-лист: если слова НЕТ в оригинальном названии трека на SC, но оно есть в названии видео или канала YouTube — кандидат отбрасывается.
    nonisolated static let stopWords: [String] = [
        "remix", "rmx", "flip", "edit", "bootleg", "mashup",
        "slowed", "reverb", "sped up", "speed up", "nightcore",
        "8d", "bass boosted", "instrumental", "type beat", "beat",
        "karaoke", "cover", "live", "concert", "reaction",
        "snippet", "teaser", "loop", "extended", "reprod", "tiktok"
    ]

    private override init() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsAirPlayForMediaPlayback = true

        let contentController = WKUserContentController()
        config.userContentController = contentController

        self.webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 220, height: 220), configuration: config)
        super.init()

        contentController.add(WeakScriptMessageProxy(target: self), name: "ytBridge")
        self.webView.navigationDelegate = self
        self.webView.scrollView.isScrollEnabled = false
        self.webView.isOpaque = false
        self.webView.backgroundColor = .clear
        self.webView.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
    }

    // MARK: - 1. Нормализация запроса (очистка мусора и удаление дубля артиста в названии)

    nonisolated static func normalizeTrackMetadata(rawTitle: String, rawArtist: String) -> (artist: String, title: String) {
        func cleanPart(_ input: String) -> String {
            var s = input
            let bracketNoise = [
                #"(?i)[\(\[\{]\s*(?:official\s*(?:audio|music\s*video|video|lyric\s*video|visualizer)?|explicit|clean|audio|hd|hq|4k|lyrics?|prod\.?[^\)\]\}]*|feat\.?[^\)\]\}]*|ft\.?[^\)\]\}]*)\s*[\)\]\}]"#
            ]
            for pat in bracketNoise {
                if let rx = try? NSRegularExpression(pattern: pat) {
                    s = rx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..<s.endIndex, in: s), withTemplate: " ")
                }
            }

            let inlineNoise = [
                #"(?i)\b(?:prod\.?\s*by|prod\.?)\s+[^\-\|•]+"#,
                #"(?i)\b(?:feat\.?|ft\.?|featuring)\s+[^\-\|•]+"#,
                #"(?i)\b(?:official\s*audio|explicit|free\s*dl|out\s*now)\b"#
            ]
            for pat in inlineNoise {
                if let rx = try? NSRegularExpression(pattern: pat) {
                    s = rx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..<s.endIndex, in: s), withTemplate: " ")
                }
            }

            return s
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—|•:")))
        }

        let cleanedArtistBase = cleanPart(rawArtist)
        var cleanedTitleBase = cleanPart(rawTitle)

        // Если в названии есть разделитель "Artist - Title" или "Title - Artist"
        let separators = [" - ", " — ", " – ", " | "]
        for sep in separators {
            if let range = cleanedTitleBase.range(of: sep) {
                let left = cleanPart(String(cleanedTitleBase[..<range.lowerBound]))
                let right = cleanPart(String(cleanedTitleBase[range.upperBound...]))
                if !left.isEmpty && !right.isEmpty {
                    if artistsRoughlyMatch(left, cleanedArtistBase) {
                        return (cleanedArtistBase.isEmpty ? left : cleanedArtistBase, right)
                    } else if artistsRoughlyMatch(right, cleanedArtistBase) {
                        return (cleanedArtistBase.isEmpty ? right : cleanedArtistBase, left)
                    } else {
                        return (left, right)
                    }
                }
            }
        }

        // Убираем дублирование имени артиста в начале названия (например "Homixide Gvng DeathLOK")
        if !cleanedArtistBase.isEmpty {
            let escapedArtist = NSRegularExpression.escapedPattern(for: cleanedArtistBase)
            if let rx = try? NSRegularExpression(pattern: "^(?i)\(escapedArtist)\\s*[-–—:]?\\s+") {
                let stripped = rx.stringByReplacingMatches(
                    in: cleanedTitleBase,
                    range: NSRange(cleanedTitleBase.startIndex..<cleanedTitleBase.endIndex, in: cleanedTitleBase),
                    withTemplate: ""
                ).trimmingCharacters(in: .whitespacesAndNewlines)
                if !stripped.isEmpty {
                    cleanedTitleBase = stripped
                }
            }
        }

        return (cleanedArtistBase, cleanedTitleBase.isEmpty ? rawTitle : cleanedTitleBase)
    }

    private nonisolated static func artistsRoughlyMatch(_ a: String, _ b: String) -> Bool {
        let al = a.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let bl = b.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !al.isEmpty, !bl.isEmpty else { return false }
        if al == bl || al.contains(bl) || bl.contains(al) { return true }
        let aTokens = Set(al.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).filter { $0.count >= 3 })
        let bTokens = Set(bl.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).filter { $0.count >= 3 })
        return !aTokens.isDisjoint(with: bTokens)
    }

    nonisolated static func containsWord(_ word: String, in textLower: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: word.lowercased())
        let pattern = "(?:^|[^\\p{L}\\p{N}])\(escaped)(?:$|[^\\p{L}\\p{N}])"
        guard let rx = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return textLower.contains(word.lowercased())
        }
        let range = NSRange(textLower.startIndex..<textLower.endIndex, in: textLower)
        return rx.firstMatch(in: textLower, range: range) != nil
    }

    /// Проверяет стоп-слова: если слова НЕТ в исходном названии на SC, но оно есть в названии видео или имени канала — отбрасываем
    nonisolated static func containsUnexpectedStopWord(
        candidateTitle: String,
        candidateChannel: String,
        originalSCTitleLower: String
    ) -> Bool {
        let titleLower = candidateTitle.lowercased()
        let channelLower = candidateChannel.lowercased()
        for kw in stopWords {
            if !containsWord(kw, in: originalSCTitleLower) {
                if containsWord(kw, in: titleLower) || containsWord(kw, in: channelLower) {
                    return true
                }
            }
        }
        return false
    }

    // MARK: - 2. Каскадный поиск оригинальных релизов на YouTube (без ремиксов и тайп-битов)

    func searchRankedAudioOptions(for rawTrack: SCTrack, forceRefresh: Bool = false) async -> [AudioSourceOption] {
        if !forceRefresh, let cached = optionsCache[rawTrack.id], !cached.isEmpty {
            return cached
        }

        // Гарантируем реальную длительность full_duration даже для 30-сек SNIP треков
        let track = await SoundCloudAPI.shared.fetchHydratedTrackIfNeeded(rawTrack)
        let normalized = Self.normalizeTrackMetadata(rawTitle: track.displayTitle, rawArtist: track.artistName)
        let cleanTitle = normalized.title.isEmpty ? track.displayTitle : normalized.title
        let cleanArtist = normalized.artist.isEmpty ? track.artistName : normalized.artist
        let originalSCTitleLower = track.displayTitle.lowercased()

        let rawTargetDuration = track.realTrackDurationSeconds
        let targetDuration = rawTargetDuration > 35.0 ? rawTargetDuration : 0

        // Каскад из 3 запросов по спецификации
        let cascadeQueries = [
            "\(cleanArtist) - \(cleanTitle) Topic",
            "\(cleanArtist) - \(cleanTitle) Official Audio",
            "\(cleanArtist) \(cleanTitle)"
        ]

        var byVideoID: [String: AudioSourceOption] = [:]

        for (stepIndex, query) in cascadeQueries.enumerated() {
            // Если после Topic + Official Audio уже есть >= 3 надёжных студийных совпадения, 3-й широкий запрос делаем только для добора топ-5
            if stepIndex == 2 && byVideoID.values.filter({ $0.score >= 95 }).count >= 4 {
                break
            }
            let found = await performPublicYouTubeSearch(
                query: query,
                cleanArtist: cleanArtist,
                cleanTitle: cleanTitle,
                originalSCTitleLower: originalSCTitleLower,
                targetDuration: targetDuration
            )
            for item in found {
                if let existing = byVideoID[item.id] {
                    if item.score > existing.score {
                        byVideoID[item.id] = item
                    }
                } else {
                    byVideoID[item.id] = item
                }
            }
        }

        let ranked = byVideoID.values
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                if targetDuration > 35 {
                    return abs(lhs.durationSeconds - targetDuration) < abs(rhs.durationSeconds - targetDuration)
                }
                return false
            }

        let topList = Array(ranked.prefix(6))
        if !topList.isEmpty {
            optionsCache[rawTrack.id] = topList
        }
        return topList
    }

    func searchOfficialAudioVideoIDs(for track: SCTrack) async -> [String] {
        let options = await searchRankedAudioOptions(for: track)
        return options.compactMap { opt in
            if case .youTube(let vid) = opt.kind { return vid }
            return nil
        }
    }

    private func performPublicYouTubeSearch(
        query: String,
        cleanArtist: String,
        cleanTitle: String,
        originalSCTitleLower: String,
        targetDuration: TimeInterval
    ) async -> [AudioSourceOption] {
        var comps = URLComponents(string: "https://www.youtube.com/results")
        comps?.queryItems = [
            URLQueryItem(name: "search_query", value: query),
            URLQueryItem(name: "hl", value: "en")
        ]
        guard let url = comps?.url else { return [] }

        var req = URLRequest(url: url)
        req.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        req.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        req.setValue(
            "SOCS=CAISNQgDEitib3FfaWRlbnRpdHlmcm9udGVuZHVpc2VydmVyXzIwMjMwODI5LjA3X3AxGgJlbiACGgYIgJnPpwY; CONSENT=YES+cb",
            forHTTPHeaderField: "Cookie"
        )

        let session = ProxyURLSessionManager.shared.session
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else {
            return []
        }

        let html = String(decoding: data, as: UTF8.self)
        return await Task.detached(priority: .userInitiated) {
            Self.extractScoredCandidates(
                fromHTML: html,
                cleanArtist: cleanArtist,
                cleanTitle: cleanTitle,
                originalSCTitleLower: originalSCTitleLower,
                targetDuration: targetDuration
            )
        }.value
    }

    private nonisolated static func extractScoredCandidates(
        fromHTML html: String,
        cleanArtist: String,
        cleanTitle: String,
        originalSCTitleLower: String,
        targetDuration: TimeInterval
    ) -> [AudioSourceOption] {
        guard let jsonString = sliceYTInitialDataJSON(from: html),
              let jsonData = jsonString.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: jsonData) else {
            return []
        }

        var renderers: [[String: Any]] = []
        collectVideoRenderers(in: root, into: &renderers)
        guard !renderers.isEmpty else { return [] }

        let artistLower = cleanArtist.lowercased()
        let titleLower = cleanTitle.lowercased()
        let clipMarkers = ["official video", "official music video", "music video", "клип"]

        var results: [AudioSourceOption] = []

        for vr in renderers.prefix(28) {
            guard let videoId = vr["videoId"] as? String, videoId.count == 11 else { continue }

            let lengthStr = extractText(from: vr["lengthText"]) ?? extractOverlayDurationText(from: vr)
            guard let lengthStr,
                  let dur = parseDurationText(lengthStr),
                  dur >= 35,
                  dur <= 1200 else {
                continue
            }

            // Строгая проверка длительности: приоритет <= 2.5 сек, максимальный допуск <= 4.5 сек (всё остальное отсеивается!)
            let durationDiff = targetDuration > 35 ? abs(dur - targetDuration) : 0
            if targetDuration > 35 && durationDiff > 4.5 {
                continue
            }

            let videoTitle = extractText(from: vr["title"]) ?? ""
            let channelName = extractText(from: vr["ownerText"])
                ?? extractText(from: vr["longBylineText"])
                ?? "YouTube"

            // Жёсткий фильтр по стоп-листу (remix, rmx, flip, edit, slowed, reverb, type beat, beat, cover, live, snippet и т.д.)
            if containsUnexpectedStopWord(
                candidateTitle: videoTitle,
                candidateChannel: channelName,
                originalSCTitleLower: originalSCTitleLower
            ) {
                continue
            }

            let vTitleLower = videoTitle.lowercased()
            let chanLower = channelName.lowercased()

            var score = 50

            // +50 баллов за канал "- Topic" или официальный канал артиста
            let isTopicChannel = chanLower.contains("- topic") || chanLower.hasSuffix("topic")
            let isOfficialArtist = isOfficialArtistChannel(channelLower: chanLower, artistLower: artistLower, vr: vr)
            if isTopicChannel || isOfficialArtist {
                score += 50
            }

            // +30 баллов за "Official Audio"
            if vTitleLower.contains("official audio") || vTitleLower.contains("(audio)") || vTitleLower.contains("[audio]") {
                score += 30
            }

            // -40 баллов за клипы ("Official Video" / "Клип")
            if !originalSCTitleLower.contains("video") && !originalSCTitleLower.contains("клип") {
                for clipKw in clipMarkers where vTitleLower.contains(clipKw) {
                    score -= 40
                    break
                }
            }

            // Бонус за совпадение названия и артиста
            if !titleLower.isEmpty && vTitleLower.contains(titleLower) {
                score += 22
            }
            if !artistLower.isEmpty && (artistsRoughlyMatch(chanLower, artistLower) || vTitleLower.contains(artistLower)) {
                score += 18
            }

            // Приоритет точности длительности <= 2.5 сек
            if targetDuration > 35 {
                if durationDiff <= 1.0 {
                    score += 28
                } else if durationDiff <= 2.5 {
                    score += 22
                } else {
                    score += 8
                }
            }

            results.append(
                AudioSourceOption(
                    id: "yt_\(videoId)",
                    title: videoTitle,
                    channelName: channelName,
                    sourceLabel: isTopicChannel ? "YouTube Topic" : "YouTube",
                    durationSeconds: dur,
                    score: score,
                    kind: .youTube(videoID: videoId)
                )
            )
        }

        return results.sorted { $0.score > $1.score }
    }

    private nonisolated static func isOfficialArtistChannel(
        channelLower: String,
        artistLower: String,
        vr: [String: Any]
    ) -> Bool {
        guard !artistLower.isEmpty else { return false }
        let strippedChannel = channelLower
            .replacingOccurrences(of: "official", with: "")
            .replacingOccurrences(of: "vevo", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Проверяем бейдж нотки / верификации YouTube Official Artist Channel в ownerBadges
        var hasArtistBadge = false
        if let badges = vr["ownerBadges"] as? [[String: Any]] {
            let rawBadges = String(describing: badges).lowercased()
            if rawBadges.contains("official_artist") || rawBadges.contains("music_note") || rawBadges.contains("verified") {
                hasArtistBadge = true
            }
        }

        if strippedChannel == artistLower {
            return true
        }
        if hasArtistBadge && artistsRoughlyMatch(strippedChannel, artistLower) {
            return true
        }
        return false
    }

    private nonisolated static func extractOverlayDurationText(from vr: [String: Any]) -> String? {
        guard let overlays = vr["thumbnailOverlays"] as? [[String: Any]] else { return nil }
        for ov in overlays {
            if let timeStatus = ov["thumbnailOverlayTimeStatusRenderer"] as? [String: Any],
               let txt = extractText(from: timeStatus["text"]) {
                return txt
            }
        }
        return nil
    }

    private nonisolated static func sliceYTInitialDataJSON(from html: String) -> String? {
        let markers = ["var ytInitialData = ", "window[\"ytInitialData\"] = "]
        var startIdx: String.Index?
        for m in markers {
            if let r = html.range(of: m) {
                startIdx = r.upperBound
                break
            }
        }
        guard let jsonStart = startIdx,
              let firstBrace = html[jsonStart...].firstIndex(of: "{") else {
            return nil
        }

        var depth = 0
        var inString = false
        var escaped = false
        var cursor = firstBrace

        while cursor < html.endIndex {
            let ch = html[cursor]
            if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
            } else {
                if ch == "\"" {
                    inString = true
                } else if ch == "{" {
                    depth += 1
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0 {
                        return String(html[firstBrace...cursor])
                    }
                }
            }
            cursor = html.index(after: cursor)
        }
        return nil
    }

    private nonisolated static func collectVideoRenderers(in node: Any, into output: inout [[String: Any]]) {
        if output.count >= 32 { return }
        if let dict = node as? [String: Any] {
            if let vr = dict["videoRenderer"] as? [String: Any] {
                output.append(vr)
                return
            }
            for (_, val) in dict {
                collectVideoRenderers(in: val, into: &output)
                if output.count >= 32 { return }
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                collectVideoRenderers(in: item, into: &output)
                if output.count >= 32 { return }
            }
        }
    }

    private nonisolated static func extractText(from field: Any?) -> String? {
        guard let dict = field as? [String: Any] else { return nil }
        if let simple = dict["simpleText"] as? String {
            return simple
        }
        if let runs = dict["runs"] as? [[String: Any]] {
            let joined = runs.compactMap { $0["text"] as? String }.joined()
            return joined.isEmpty ? nil : joined
        }
        return nil
    }

    private nonisolated static func parseDurationText(_ text: String) -> TimeInterval? {
        let parts = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ":")
            .compactMap { Double($0) }
        switch parts.count {
        case 2:
            return parts[0] * 60 + parts[1]
        case 3:
            return parts[0] * 3600 + parts[1] * 60 + parts[2]
        default:
            return nil
        }
    }

    // MARK: - Управление воспроизведением через официальный YouTube IFrame Player API

    func playCandidates(_ videoIDs: [String], startSeconds: TimeInterval = 0, playbackRate: Double = 1.0) {
        guard !videoIDs.isEmpty else {
            onUnplayableError?()
            return
        }

        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)

        isActiveSession = true
        candidateVideoIDs = videoIDs
        currentCandidateIndex = 0
        activeVideoID = videoIDs[0]
        pendingStartSeconds = max(0, startSeconds)
        desiredPlaybackRate = playbackRate
        desiredVolumePercent = 100

        let firstID = videoIDs[0]
        if isIFrameAPIReady {
            loadVideoViaJS(videoID: firstID, startSeconds: pendingStartSeconds)
        } else {
            bootstrapIFramePlayerHTML(initialVideoID: firstID, startSeconds: pendingStartSeconds)
        }
    }

    func play() {
        guard isActiveSession else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        evaluate("if (window.ytPlayer && window.ytPlayer.playVideo) { window.ytPlayer.playVideo(); }")
    }

    func pause() {
        guard isActiveSession else { return }
        evaluate("if (window.ytPlayer && window.ytPlayer.pauseVideo) { window.ytPlayer.pauseVideo(); }")
    }

    func seek(to seconds: TimeInterval) {
        guard isActiveSession else { return }
        let clamped = max(0, seconds)
        pendingStartSeconds = clamped
        evaluate("if (window.ytPlayer && window.ytPlayer.seekTo) { window.ytPlayer.seekTo(\(clamped), true); }")
    }

    func setVolume(normalized: Float) {
        let pct = min(100, max(0, Int((normalized * 100.0).rounded())))
        desiredVolumePercent = pct
        guard isActiveSession else { return }
        evaluate("if (window.ytPlayer && window.ytPlayer.setVolume) { window.ytPlayer.setVolume(\(pct)); }")
    }

    func setPlaybackRate(_ rate: Double) {
        desiredPlaybackRate = rate
        guard isActiveSession else { return }
        evaluate("if (window.ytPlayer && window.ytPlayer.setPlaybackRate) { window.ytPlayer.setPlaybackRate(\(rate)); }")
    }

    func stop() {
        guard isActiveSession || isBootstrapLoaded else { return }
        isActiveSession = false
        activeVideoID = nil
        candidateVideoIDs = []
        currentCandidateIndex = 0
        if isIFrameAPIReady {
            evaluate("if (window.ytPlayer && window.ytPlayer.stopVideo) { window.ytPlayer.stopVideo(); }")
        }
    }

    private func loadVideoViaJS(videoID: String, startSeconds: TimeInterval) {
        activeVideoID = videoID
        let escaped = videoID.replacingOccurrences(of: "'", with: "")
        let js = """
        if (window.ytPlayer && window.ytPlayer.loadVideoById) {
            window.ytPlayer.setVolume(\(desiredVolumePercent));
            window.ytPlayer.loadVideoById({'videoId': '\(escaped)', 'startSeconds': \(startSeconds)});
            if (window.ytPlayer.setPlaybackRate) {
                window.ytPlayer.setPlaybackRate(\(desiredPlaybackRate));
            }
        }
        """
        evaluate(js)
    }

    private func bootstrapIFramePlayerHTML(initialVideoID: String, startSeconds: TimeInterval) {
        isBootstrapLoaded = true
        isIFrameAPIReady = false
        let safeID = initialVideoID.replacingOccurrences(of: "'", with: "")
        let startInt = Int(max(0, startSeconds.rounded()))

        let html = """
        <!DOCTYPE html>
        <html>
        <head>
            <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no">
            <meta name="referrer" content="strict-origin-when-cross-origin">
            <style>
                html, body { margin: 0; padding: 0; width: 100%; height: 100%; background: transparent; overflow: hidden; }
                #player { width: 100%; height: 100%; }
            </style>
        </head>
        <body>
            <div id="player"></div>
            <script src="https://www.youtube.com/iframe_api"></script>
            <script>
                var pollTimer = null;
                function post(payload) {
                    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.ytBridge) {
                        window.webkit.messageHandlers.ytBridge.postMessage(payload);
                    }
                }
                function startPolling() {
                    if (pollTimer) clearInterval(pollTimer);
                    pollTimer = setInterval(function() {
                        if (window.ytPlayer && typeof window.ytPlayer.getCurrentTime === 'function') {
                            var t = window.ytPlayer.getCurrentTime() || 0;
                            var d = window.ytPlayer.getDuration() || 0;
                            post({ type: 'time', currentTime: t, duration: d });
                        }
                    }, 220);
                }
                function stopPolling() {
                    if (pollTimer) { clearInterval(pollTimer); pollTimer = null; }
                }
                function onYouTubeIframeAPIReady() {
                    window.ytPlayer = new YT.Player('player', {
                        height: '100%',
                        width: '100%',
                        videoId: '\(safeID)',
                        playerVars: {
                            'playsinline': 1,
                            'controls': 0,
                            'enablejsapi': 1,
                            'autoplay': 1,
                            'rel': 0,
                            'fs': 0,
                            'iv_load_policy': 3,
                            'start': \(startInt),
                            'origin': 'https://www.youtube.com'
                        },
                        events: {
                            'onReady': function(e) {
                                post({ type: 'ready' });
                                e.target.setVolume(\(desiredVolumePercent));
                                if (e.target.setPlaybackRate) {
                                    e.target.setPlaybackRate(\(desiredPlaybackRate));
                                }
                                e.target.playVideo();
                                startPolling();
                            },
                            'onStateChange': function(e) {
                                post({ type: 'state', state: e.data });
                                if (e.data === YT.PlayerState.PLAYING) {
                                    startPolling();
                                } else if (e.data === YT.PlayerState.PAUSED || e.data === YT.PlayerState.ENDED) {
                                    stopPolling();
                                }
                            },
                            'onError': function(e) {
                                stopPolling();
                                post({ type: 'error', code: e.data });
                            }
                        }
                    });
                }
            </script>
        </body>
        </html>
        """

        webView.loadHTMLString(html, baseURL: URL(string: "https://www.youtube.com"))
    }

    private func evaluate(_ script: String) {
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    // MARK: - WKScriptMessageHandler (приём событий от YouTube IFrame API)

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "ytBridge",
              let dict = message.body as? [String: Any],
              let type = dict["type"] as? String else { return }

        switch type {
        case "ready":
            isIFrameAPIReady = true
            guard isActiveSession else {
                stop()
                return
            }
            if pendingStartSeconds > 0.5 {
                seek(to: pendingStartSeconds)
            }
            play()

        case "state":
            guard isActiveSession, let stateCode = (dict["state"] as? NSNumber)?.intValue else { return }
            switch stateCode {
            case 1: // YT.PlayerState.PLAYING
                onStateChange?(true, false)
            case 2: // YT.PlayerState.PAUSED
                onStateChange?(false, false)
            case 3: // YT.PlayerState.BUFFERING
                onStateChange?(true, true)
            case 0: // YT.PlayerState.ENDED
                onEnded?()
            default:
                break
            }

        case "time":
            guard isActiveSession else { return }
            let current = (dict["currentTime"] as? NSNumber)?.doubleValue ?? 0
            let dur = (dict["duration"] as? NSNumber)?.doubleValue ?? 0
            onTimeUpdate?(current, dur)

        case "error":
            guard isActiveSession else { return }
            if currentCandidateIndex + 1 < candidateVideoIDs.count {
                currentCandidateIndex += 1
                let nextID = candidateVideoIDs[currentCandidateIndex]
                loadVideoViaJS(videoID: nextID, startSeconds: pendingStartSeconds)
            } else {
                isActiveSession = false
                activeVideoID = nil
                onUnplayableError?()
            }

        default:
            break
        }
    }
}

// MARK: - Невидимый хост WKWebView (>= 220x220 для соответствия YouTube IFrame API)

struct YouTubeEmbedHostView: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 220, height: 220))
        container.backgroundColor = .clear
        container.isUserInteractionEnabled = false

        let wv = YouTubeEmbedPlayer.shared.webView
        wv.frame = container.bounds
        wv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(wv)
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

// MARK: - Шторка ручного выбора источника звука («Выбрать источник звука» — Топ-5 вариантов)

struct AudioSourcePickerSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var theme = ThemeManager.shared

    let track: SCTrack

    @State private var options: [AudioSourceOption] = []
    @State private var isLoading: Bool = true

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        ArtworkImageView(
                            url: track.highResArtworkURL,
                            trackId: track.id,
                            cornerRadius: 7
                        )
                        .frame(width: 46, height: 46)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.displayTitle)
                                .font(.system(size: 16, weight: .semibold))
                                .lineLimit(1)
                            Text("\(track.artistName) • \(track.formattedDuration)")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.vertical, 2)
                }

                Section {
                    if isLoading {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Ищем оригинальные релизы без ремиксов…")
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 12)
                    } else if options.isEmpty {
                        Text("Альтернативные совместимые источники с совпадающей длительностью не найдены.")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    } else {
                        ForEach(options) { option in
                            let isSelected = player.isAudioSourceActive(option, for: track)
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                player.selectManualAudioSource(option, for: track)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: option.sourceLabel.contains("SoundCloud") ? "cloud.fill" : "play.rectangle.fill")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(option.isTopicOrOfficial ? theme.accentColor : .secondary)
                                        .frame(width: 26)

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(option.title)
                                            .font(.system(size: 15, weight: isSelected ? .semibold : .regular))
                                            .foregroundStyle(.primary)
                                            .lineLimit(2)

                                        HStack(spacing: 6) {
                                            Text(option.sourceLabel)
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundStyle(option.isTopicOrOfficial ? theme.accentColor : .secondary)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1.5)
                                                .background(
                                                    Capsule().fill(
                                                        option.isTopicOrOfficial
                                                            ? theme.accentColor.opacity(0.14)
                                                            : Color.secondary.opacity(0.12)
                                                    )
                                                )

                                            Text(option.channelName)
                                                .font(.system(size: 13))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }

                                    Spacer(minLength: 6)

                                    Text(option.formattedDuration)
                                        .font(.system(size: 13, weight: .regular))
                                        .monospacedDigit()
                                        .foregroundStyle(.tertiary)

                                    if isSelected {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.system(size: 17))
                                            .foregroundStyle(theme.accentColor)
                                    }
                                }
                                .padding(.vertical, 3)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } header: {
                    Text("Топ-5 совместимых источников")
                } footer: {
                    Text("Отфильтрованы ремиксы, slowed/sped up, тайп-биты и лайвы. Допуск длительности — до 4.5 сек от оригинала.")
                }
            }
            .navigationTitle("Источник звука")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Готово") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .task {
                options = await player.fetchTopAudioSources(for: track)
                isLoading = false
            }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(theme.themeMode.preferredColorScheme)
        .tint(theme.accentColor)
    }
}
