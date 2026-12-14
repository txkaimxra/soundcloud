import AVFoundation
import Foundation
import SwiftUI
import UIKit
import WebKit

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

    private var isIFrameAPIReady: Bool = false
    private var isBootstrapLoaded: Bool = false
    private var candidateVideoIDs: [String] = []
    private var currentCandidateIndex: Int = 0
    private var pendingStartSeconds: TimeInterval = 0
    private var desiredPlaybackRate: Double = 1.0
    private var desiredVolumePercent: Int = 100
    private var isActiveSession: Bool = false

    private var videoIDCache: [Int: [String]] = [:]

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

    // MARK: - Поиск официального аудио / канала Topic на YouTube (±8 сек, исключая клипы и лайвы)

    func searchOfficialAudioVideoIDs(for track: SCTrack) async -> [String] {
        if let cached = videoIDCache[track.id], !cached.isEmpty {
            return cached
        }

        let cleaned = LyricsService.cleanTrackQuery(rawTitle: track.displayTitle, rawArtist: track.artistName)
        let baseTitle = cleaned.title.isEmpty ? track.displayTitle : cleaned.title
        let baseArtist = cleaned.artist.isEmpty ? track.artistName : cleaned.artist
        let rawTargetDuration = track.realTrackDurationSeconds
        let targetDuration = (rawTargetDuration > 45.0 && (!track.isPreviewOnly || (track.fullDuration ?? 0) > 45_000)) ? rawTargetDuration : 0

        let queries = [
            "\(baseArtist) - \(baseTitle) Topic",
            "\(baseArtist) - \(baseTitle) Official Audio",
            "\(baseArtist) \(baseTitle)"
        ]

        var collected: [String] = []
        var seen = Set<String>()

        for (index, q) in queries.enumerated() {
            // Третий широкий запрос используем только если Topic и Official Audio ничего не нашли
            if index == 2 && !collected.isEmpty { break }
            let found = await performPublicYouTubeSearch(
                query: q,
                artist: baseArtist,
                title: baseTitle,
                targetDuration: targetDuration
            )
            for id in found where seen.insert(id).inserted {
                collected.append(id)
            }
            if collected.count >= 4 { break }
        }

        if !collected.isEmpty {
            videoIDCache[track.id] = collected
        }
        return collected
    }

    private struct YTSearchCandidate {
        let videoId: String
        let title: String
        let channel: String
        let durationSeconds: TimeInterval
        let score: Int
    }

    private func performPublicYouTubeSearch(
        query: String,
        artist: String,
        title: String,
        targetDuration: TimeInterval
    ) async -> [String] {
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
        // Обходим EU-заглушку consent.youtube.com на европейских прокси
        req.setValue("SOCS=CAISNQgDEitib3FfaWRlbnRpdHlmcm9udGVuZHVpc2VydmVyXzIwMjMwODI5LjA3X3AxGgJlbiACGgYIgJnPpwY; CONSENT=YES+cb", forHTTPHeaderField: "Cookie")

        let session = ProxyURLSessionManager.shared.session
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else {
            return []
        }

        let html = String(decoding: data, as: UTF8.self)
        let parsed: [String] = await Task.detached(priority: .userInitiated) {
            Self.extractRankedVideoIDs(
                fromHTML: html,
                artist: artist,
                title: title,
                targetDuration: targetDuration
            )
        }.value

        return parsed
    }

    private nonisolated static func extractRankedVideoIDs(
        fromHTML html: String,
        artist: String,
        title: String,
        targetDuration: TimeInterval
    ) -> [String] {
        guard let jsonString = sliceYTInitialDataJSON(from: html),
              let jsonData = jsonString.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: jsonData) else {
            return []
        }

        var renderers: [[String: Any]] = []
        collectVideoRenderers(in: root, into: &renderers)
        guard !renderers.isEmpty else { return [] }

        let artistLower = artist.lowercased()
        let titleLower = title.lowercased()
        let excludedKeywords = [
            "live", "concert", "festival", "karaoke", "reaction",
            "tutorial", "1 hour", "10 hours", "shorts", "#shorts"
        ]
        let clipKeywords = ["official video", "official music video", "music video"]

        var strictCandidates: [YTSearchCandidate] = []
        var relaxedCandidates: [YTSearchCandidate] = []

        for vr in renderers.prefix(25) {
            guard let videoId = vr["videoId"] as? String, videoId.count == 11 else { continue }

            // Извлекаем длительность из lengthText или thumbnailOverlays
            let lengthStr = extractText(from: vr["lengthText"]) ?? extractOverlayDurationText(from: vr)
            guard let lengthStr,
                  let dur = parseDurationText(lengthStr),
                  dur >= 35,
                  dur <= 1200 else {
                continue
            }

            let durationDiff = targetDuration > 45 ? abs(dur - targetDuration) : 0
            if targetDuration > 45 && durationDiff > 16.0 {
                continue
            }

            let videoTitle = extractText(from: vr["title"]) ?? ""
            let channelName = extractText(from: vr["ownerText"])
                ?? extractText(from: vr["longBylineText"])
                ?? ""

            let vTitleLower = videoTitle.lowercased()
            let chanLower = channelName.lowercased()

            // Отсекаем лайвы, ремиксы-часовики и шортсы (если этих слов не было в оригинальном названии)
            var hasExcluded = false
            for kw in excludedKeywords where !titleLower.contains(kw) {
                if vTitleLower.contains(kw) {
                    hasExcluded = true
                    break
                }
            }
            if hasExcluded { continue }

            var score = 50
            if chanLower.contains("- topic") || chanLower.hasSuffix("topic") {
                score += 45
            }
            if !artistLower.isEmpty && (chanLower.contains(artistLower) || vTitleLower.contains(artistLower)) {
                score += 25
            }
            if !titleLower.isEmpty && vTitleLower.contains(titleLower) {
                score += 25
            }
            if vTitleLower.contains("official audio") || vTitleLower.contains("(audio)") || vTitleLower.contains("[audio]") {
                score += 20
            }
            for clipKw in clipKeywords where !titleLower.contains("video") {
                if vTitleLower.contains(clipKw) {
                    score -= 35
                }
            }
            if targetDuration > 45 {
                score += max(0, 16 - Int(durationDiff * 2))
            }

            let candidate = YTSearchCandidate(
                videoId: videoId,
                title: videoTitle,
                channel: channelName,
                durationSeconds: dur,
                score: score
            )
            if targetDuration <= 45 || durationDiff <= 8.0 {
                strictCandidates.append(candidate)
            } else {
                relaxedCandidates.append(candidate)
            }
        }

        let pool = strictCandidates.isEmpty ? relaxedCandidates : strictCandidates
        return pool
            .sorted { $0.score > $1.score }
            .map(\.videoId)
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
        if output.count >= 30 { return }
        if let dict = node as? [String: Any] {
            if let vr = dict["videoRenderer"] as? [String: Any] {
                output.append(vr)
                return
            }
            for (_, val) in dict {
                collectVideoRenderers(in: val, into: &output)
                if output.count >= 30 { return }
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                collectVideoRenderers(in: item, into: &output)
                if output.count >= 30 { return }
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

        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)

        isActiveSession = true
        candidateVideoIDs = videoIDs
        currentCandidateIndex = 0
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
        candidateVideoIDs = []
        currentCandidateIndex = 0
        if isIFrameAPIReady {
            evaluate("if (window.ytPlayer && window.ytPlayer.stopVideo) { window.ytPlayer.stopVideo(); }")
        }
    }

    private func loadVideoViaJS(videoID: String, startSeconds: TimeInterval) {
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
            // Если первый ролик запретил встраивание (101/150) или недоступен (100), пробуем следующего кандидата из поиска
            if currentCandidateIndex + 1 < candidateVideoIDs.count {
                currentCandidateIndex += 1
                let nextID = candidateVideoIDs[currentCandidateIndex]
                loadVideoViaJS(videoID: nextID, startSeconds: pendingStartSeconds)
            } else {
                isActiveSession = false
                onUnplayableError?()
            }

        default:
            break
        }
    }
}

// MARK: - Невидимый хост WKWebView в иерархии окна (чтобы iOS не замораживал таймеры и аудиопоток WKWebView)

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
