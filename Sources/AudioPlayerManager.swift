import AVFoundation
import Combine
import Foundation
import MediaPlayer
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum RepeatMode: String, CaseIterable {
    case off
    case all
    case one

    var title: String {
        switch self {
        case .off: return "Повтор выкл."
        case .all: return "Повтор всех"
        case .one: return "Повтор трека"
        }
    }

    var iconName: String {
        switch self {
        case .off, .all: return "repeat"
        case .one: return "repeat.1"
        }
    }

    var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }
}

enum SleepTimerOption: Identifiable, Equatable {
    case off
    case minutes(Int)
    case endOfTrack

    var id: String {
        switch self {
        case .off: return "off"
        case .minutes(let m): return "m_\(m)"
        case .endOfTrack: return "eot"
        }
    }

    var title: String {
        switch self {
        case .off: return "Выключен"
        case .minutes(let m): return "Через \(m) мин"
        case .endOfTrack: return "До конца текущего трека"
        }
    }

    static let allPresets: [SleepTimerOption] = [
        .off,
        .minutes(15),
        .minutes(30),
        .minutes(45),
        .minutes(60),
        .endOfTrack
    ]
}

// MARK: - Проксирующий загрузчик медиапотоков (AVAssetResourceLoaderDelegate)

/// Перехватывает запросы AVPlayer при включённом встроенном прокси (`scproxy-https://` / `scproxy-http://`),
/// прогоняя как плейлисты `.m3u8` (с переписыванием сегментов и `#EXT-X-MAP`), так и аудиосегменты/MP3
/// через `ProxyURLSessionManager.shared.session`.
final class ProxiedAudioResourceLoader: NSObject, AVAssetResourceLoaderDelegate {
    static let httpsCustomScheme = "scproxy-https"
    static let httpCustomScheme = "scproxy-http"

    private let loaderQueue = DispatchQueue(label: "com.scmusic.resourceloader", qos: .userInitiated)
    private var activeTasks: [ObjectIdentifier: Task<Void, Never>] = [:]

    static func proxiedURL(from original: URL) -> URL {
        guard var components = URLComponents(url: original, resolvingAgainstBaseURL: false) else {
            return original
        }
        if components.scheme?.lowercased() == "https" {
            components.scheme = httpsCustomScheme
        } else if components.scheme?.lowercased() == "http" {
            components.scheme = httpCustomScheme
        }
        return components.url ?? original
    }

    static func originalURL(from customURL: URL) -> URL? {
        guard var components = URLComponents(url: customURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        if components.scheme == httpsCustomScheme {
            components.scheme = "https"
        } else if components.scheme == httpCustomScheme {
            components.scheme = "http"
        } else {
            return nil
        }
        return components.url
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        guard let customURL = loadingRequest.request.url,
              let realURL = Self.originalURL(from: customURL) else {
            return false
        }

        let requestKey = ObjectIdentifier(loadingRequest)
        let task = Task {
            await handleLoadingRequest(loadingRequest, realURL: realURL)
            loaderQueue.async { [weak self] in
                self?.activeTasks.removeValue(forKey: requestKey)
            }
        }
        loaderQueue.async { [weak self] in
            self?.activeTasks[requestKey] = task
        }
        return true
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        let requestKey = ObjectIdentifier(loadingRequest)
        loaderQueue.async { [weak self] in
            self?.activeTasks[requestKey]?.cancel()
            self?.activeTasks.removeValue(forKey: requestKey)
        }
    }

    func cancelAll() {
        loaderQueue.async { [weak self] in
            guard let self else { return }
            for (_, task) in self.activeTasks {
                task.cancel()
            }
            self.activeTasks.removeAll()
        }
    }

    private func handleLoadingRequest(_ loadingRequest: AVAssetResourceLoadingRequest, realURL: URL) async {
        var urlRequest = URLRequest(url: realURL)
        urlRequest.httpMethod = "GET"

        let pathLower = realURL.path.lowercased()
        let isM3U8 = pathLower.hasSuffix(".m3u8")

        if !isM3U8, let dataReq = loadingRequest.dataRequest {
            let startOffset = dataReq.requestedOffset
            if dataReq.requestsAllDataToEndOfResource {
                if startOffset > 0 {
                    urlRequest.setValue("bytes=\(startOffset)-", forHTTPHeaderField: "Range")
                }
            } else if dataReq.requestedLength > 0 {
                let endOffset = startOffset + Int64(dataReq.requestedLength) - 1
                urlRequest.setValue("bytes=\(startOffset)-\(endOffset)", forHTTPHeaderField: "Range")
            }
        }

        do {
            let (rawData, response) = try await ProxyURLSessionManager.shared.session.data(for: urlRequest)
            if Task.isCancelled || loadingRequest.isCancelled { return }

            let httpResponse = response as? HTTPURLResponse
            let payloadData: Data

            if isM3U8, let playlistText = String(data: rawData, encoding: .utf8) {
                let rewritten = Self.rewriteM3U8(playlistText, baseURL: realURL)
                payloadData = Data(rewritten.utf8)
            } else {
                payloadData = rawData
            }

            if let infoRequest = loadingRequest.contentInformationRequest {
                if isM3U8 {
                    infoRequest.contentType = "com.apple.mpegurl"
                    infoRequest.isByteRangeAccessSupported = false
                    infoRequest.contentLength = Int64(payloadData.count)
                } else {
                    infoRequest.contentType = Self.detectUTI(url: realURL, mimeType: httpResponse?.mimeType)
                    infoRequest.isByteRangeAccessSupported = true
                    infoRequest.contentLength = Self.extractTotalLength(from: httpResponse, fallback: Int64(payloadData.count))
                }
            }

            if let dataReq = loadingRequest.dataRequest {
                if isM3U8 {
                    let offset = Int(max(0, dataReq.requestedOffset))
                    if offset < payloadData.count {
                        let length = dataReq.requestsAllDataToEndOfResource
                            ? (payloadData.count - offset)
                            : min(dataReq.requestedLength, payloadData.count - offset)
                        let slice = payloadData.subdata(in: offset..<(offset + length))
                        dataReq.respond(with: slice)
                    }
                } else {
                    dataReq.respond(with: payloadData)
                }
            }

            loadingRequest.finishLoading()
        } catch {
            if !loadingRequest.isCancelled {
                loadingRequest.finishLoading(with: error)
            }
        }
    }

    private static func rewriteM3U8(_ text: String, baseURL: URL) -> String {
        let lines = text.components(separatedBy: .newlines)
        var output: [String] = []
        output.reserveCapacity(lines.count)

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                output.append(rawLine)
                continue
            }

            if trimmed.hasPrefix("#") {
                // Переписываем URI="..." в #EXT-X-MAP и #EXT-X-KEY
                if let uriStart = trimmed.range(of: "URI=\"") {
                    let tail = trimmed[uriStart.upperBound...]
                    if let endQuote = tail.firstIndex(of: "\"") {
                        let rawURI = String(tail[..<endQuote])
                        if let absURL = URL(string: rawURI, relativeTo: baseURL)?.absoluteURL {
                            let proxied = proxiedURL(from: absURL).absoluteString
                            let prefix = String(trimmed[..<uriStart.upperBound])
                            let suffix = String(tail[endQuote...])
                            output.append(prefix + proxied + suffix)
                            continue
                        }
                    }
                }
                output.append(trimmed)
            } else if let absSegURL = URL(string: trimmed, relativeTo: baseURL)?.absoluteURL {
                output.append(proxiedURL(from: absSegURL).absoluteString)
            } else {
                output.append(trimmed)
            }
        }
        return output.joined(separator: "\n")
    }

    private static func detectUTI(url: URL, mimeType: String?) -> String {
        let ext = url.pathExtension.lowercased()
        if ext == "m3u8" { return "com.apple.mpegurl" }
        if ext == "mp3" { return UTType.mp3.identifier }
        if ext == "mp4" || ext == "m4s" || ext == "m4a" { return UTType.mpeg4Audio.identifier }
        if let mime = mimeType, let ut = UTType(mimeType: mime) {
            return ut.identifier
        }
        return UTType.audio.identifier
    }

    private static func extractTotalLength(from response: HTTPURLResponse?, fallback: Int64) -> Int64 {
        if let rangeHeader = response?.value(forHTTPHeaderField: "Content-Range"),
           let slashIndex = rangeHeader.lastIndex(of: "/") {
            let totalPart = rangeHeader[rangeHeader.index(after: slashIndex)...].trimmingCharacters(in: .whitespaces)
            if let total = Int64(totalPart), total > 0 {
                return total
            }
        }
        if let expected = response?.expectedContentLength, expected > 0 {
            return expected
        }
        return fallback
    }

    var dispatchQueue: DispatchQueue { loaderQueue }
}

// MARK: - Менеджер аудиоплеера (Фоновое аудио, Lock Screen, Шаффл, Повтор, Скорость/Тон, Таймер сна)

@MainActor
final class AudioPlayerManager: ObservableObject {
    static let shared = AudioPlayerManager()

    @Published private(set) var currentTrack: SCTrack?
    @Published private(set) var queue: [SCTrack] = []
    @Published private(set) var currentIndex: Int = 0

    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var isBuffering: Bool = false
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var activeStreamBadge: String = ""
    @Published var playbackError: String?

    @Published private(set) var isShuffleEnabled: Bool = false
    @Published private(set) var repeatMode: RepeatMode = .off
    @Published var speedPreset: PlaybackSpeedPreset {
        didSet {
            UserDefaults.standard.set(speedPreset.rawValue, forKey: "sc.player.speed")
            applySpeedAndPitchAlgorithm()
            updateNowPlayingInfo()
        }
    }

    @Published private(set) var sleepTimerOption: SleepTimerOption = .off
    @Published private(set) var sleepTimerRemainingSeconds: Int?
    @Published var currentArtworkImage: UIImage?
    @Published var currentPalette: ExtractedPalette = .fallback

    private let player = AVPlayer()
    private let resourceLoaderDelegate = ProxiedAudioResourceLoader()
    private var originalUnshuffledQueue: [SCTrack] = []

    private var timeObserverToken: Any?
    private var itemEndObserver: NSObjectProtocol?
    private var itemStatusCancellable: AnyCancellable?
    private var sleepTimerTask: Task<Void, Never>?
    private var loadTrackTask: Task<Void, Never>?
    private var consecutiveSkippedTracks: Int = 0
    private var isScrubbing: Bool = false

    private init() {
        let savedSpeed = UserDefaults.standard.double(forKey: "sc.player.speed")
        self.speedPreset = PlaybackSpeedPreset(rawValue: savedSpeed) ?? .normal

        configureAudioSession()
        configureRemoteCommands()
        observeAudioNotifications()
        attachPeriodicTimeObserver()
    }

    var upcomingTracks: [SCTrack] {
        guard !queue.isEmpty, currentIndex + 1 < queue.count else { return [] }
        return Array(queue[(currentIndex + 1)...])
    }

    var progressFraction: Double {
        guard duration > 0 else { return 0 }
        return min(1.0, max(0.0, currentTime / duration))
    }

    var combinedQualityBadge: String {
        var parts: [String] = []
        if !activeStreamBadge.isEmpty {
            parts.append(activeStreamBadge)
        }
        if let speedBadge = speedPreset.playerBadge {
            parts.append(speedBadge)
        }
        return parts.joined(separator: " • ")
    }

    // MARK: - Запуск очереди и управление треками

    func playTrack(_ track: SCTrack, in contextQueue: [SCTrack]? = nil, startShuffled: Bool = false) {
        let baseList = (contextQueue?.isEmpty == false) ? contextQueue! : [track]
        originalUnshuffledQueue = baseList
        isShuffleEnabled = startShuffled

        if startShuffled {
            var rest = baseList.filter { $0.id != track.id }
            rest.shuffle() // Честный алгоритм Фишера — Йетса из Swift Standard Library
            queue = [track] + rest
            currentIndex = 0
        } else {
            queue = baseList
            currentIndex = baseList.firstIndex(where: { $0.id == track.id }) ?? 0
        }

        startLoadingCurrentTrack()
    }

    func playShuffled(tracks: [SCTrack]) {
        guard !tracks.isEmpty else { return }
        originalUnshuffledQueue = tracks
        var shuffled = tracks
        shuffled.shuffle()
        isShuffleEnabled = true
        queue = shuffled
        currentIndex = 0
        startLoadingCurrentTrack()
    }

    func togglePlayPause() {
        guard currentTrack != nil else { return }
        if isPlaying {
            pause()
        } else {
            resume()
        }
    }

    func resume() {
        guard currentTrack != nil else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        applySpeedAndPitchAlgorithm()
        player.playImmediately(atRate: Float(speedPreset.rawValue))
        isPlaying = true
        updateNowPlayingInfo()
    }

    func pause() {
        player.pause()
        isPlaying = false
        updateNowPlayingInfo()
    }

    func playNextTrack(autoTriggered: Bool = false) {
        guard !queue.isEmpty else { return }

        if autoTriggered && sleepTimerOption == .endOfTrack {
            setSleepTimer(.off)
            pause()
            seek(to: 0)
            return
        }

        if autoTriggered && repeatMode == .one {
            seek(to: 0)
            resume()
            return
        }

        if currentIndex + 1 < queue.count {
            currentIndex += 1
            startLoadingCurrentTrack()
        } else if repeatMode == .all {
            currentIndex = 0
            startLoadingCurrentTrack()
        } else {
            pause()
            seek(to: 0)
        }
    }

    func playPreviousTrack() {
        guard !queue.isEmpty else { return }
        if currentTime > 3.5 {
            seek(to: 0)
            return
        }
        if currentIndex > 0 {
            currentIndex -= 1
            startLoadingCurrentTrack()
        } else if repeatMode == .all {
            currentIndex = queue.count - 1
            startLoadingCurrentTrack()
        } else {
            seek(to: 0)
        }
    }

    func jumpToQueueIndex(_ index: Int) {
        guard queue.indices.contains(index) else { return }
        currentIndex = index
        startLoadingCurrentTrack()
    }

    func insertNextInQueue(_ track: SCTrack) {
        if queue.isEmpty {
            playTrack(track)
            return
        }
        let targetIndex = min(queue.count, currentIndex + 1)
        queue.insert(track, at: targetIndex)
        originalUnshuffledQueue.append(track)
    }

    func appendToQueue(_ track: SCTrack) {
        if queue.isEmpty {
            playTrack(track)
            return
        }
        queue.append(track)
        originalUnshuffledQueue.append(track)
    }

    func removeFromQueue(at index: Int) {
        guard queue.indices.contains(index), index != currentIndex else { return }
        queue.remove(at: index)
        if index < currentIndex {
            currentIndex -= 1
        }
    }

    // MARK: - Перемотка, Шаффл, Повтор, Скорость, Таймер сна

    func beginScrubbing() {
        isScrubbing = true
    }

    func updateScrubPreview(fraction: Double) {
        guard duration > 0 else { return }
        currentTime = min(duration, max(0, duration * fraction))
    }

    func endScrubbing(atFraction fraction: Double) {
        let target = duration * min(1.0, max(0.0, fraction))
        isScrubbing = false
        seek(to: target)
    }

    func seek(to seconds: TimeInterval) {
        let clamped = max(0, min(seconds, max(duration, seconds)))
        currentTime = clamped
        let cmTime = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                self?.updateNowPlayingInfo()
            }
        }
    }

    func toggleShuffle() {
        guard !queue.isEmpty, let active = currentTrack else {
            isShuffleEnabled.toggle()
            return
        }

        isShuffleEnabled.toggle()
        if isShuffleEnabled {
            var remaining = originalUnshuffledQueue.filter { $0.id != active.id }
            remaining.shuffle()
            queue = [active] + remaining
            currentIndex = 0
        } else {
            queue = originalUnshuffledQueue
            currentIndex = queue.firstIndex(where: { $0.id == active.id }) ?? 0
        }
    }

    func cycleRepeatMode() {
        repeatMode = repeatMode.next
    }

    func cycleSpeedPreset() {
        speedPreset = speedPreset.nextPreset
    }

    func setSleepTimer(_ option: SleepTimerOption) {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepTimerOption = option

        switch option {
        case .off:
            sleepTimerRemainingSeconds = nil
        case .endOfTrack:
            sleepTimerRemainingSeconds = nil
        case .minutes(let mins):
            let totalSeconds = mins * 60
            sleepTimerRemainingSeconds = totalSeconds
            sleepTimerTask = Task { [weak self] in
                var left = totalSeconds
                while left > 0 && !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    if Task.isCancelled { return }
                    left -= 1
                    self?.sleepTimerRemainingSeconds = left
                }
                if !Task.isCancelled {
                    self?.pause()
                    self?.sleepTimerOption = .off
                    self?.sleepTimerRemainingSeconds = nil
                }
            }
        }
    }

    // MARK: - Внутренняя загрузка трека (Офлайн-кэш -> Сеть / Прокси)

    private func startLoadingCurrentTrack() {
        guard queue.indices.contains(currentIndex) else { return }
        let track = queue[currentIndex]

        loadTrackTask?.cancel()
        resourceLoaderDelegate.cancelAll()
        player.pause()

        currentTrack = track
        playbackError = nil
        currentTime = 0
        duration = max(1, track.durationSeconds)
        isBuffering = true
        activeStreamBadge = ""

        loadArtworkAndPalette(for: track)
        updateNowPlayingInfo()

        loadTrackTask = Task { [weak self] in
            guard let self else { return }
            do {
                let asset: AVURLAsset
                if let offlineURL = OfflineCacheManager.shared.localAudioURL(for: track.id) {
                    // 1. Офлайн-воспроизведение из Documents/OfflineCache без сети и без прокси
                    asset = AVURLAsset(url: offlineURL)
                    self.activeStreamBadge = "ОФЛАЙН"
                } else {
                    // 2. Потоковое воспроизведение с резолвом максимального качества
                    let resolved = try await SoundCloudAPI.shared.resolveBestStream(
                        for: track,
                        quality: ThemeManager.shared.qualityPreference
                    )
                    if Task.isCancelled { return }
                    self.activeStreamBadge = resolved.qualityBadge

                    if ProxyURLSessionManager.shared.hasActiveProxy {
                        let proxiedURL = ProxiedAudioResourceLoader.proxiedURL(from: resolved.url)
                        asset = AVURLAsset(url: proxiedURL)
                        asset.resourceLoader.setDelegate(
                            self.resourceLoaderDelegate,
                            queue: self.resourceLoaderDelegate.dispatchQueue
                        )
                    } else {
                        asset = AVURLAsset(url: resolved.url)
                    }
                }

                if Task.isCancelled { return }
                self.consecutiveSkippedTracks = 0
                self.prepareAndPlay(asset: asset, fallbackDuration: track.durationSeconds)
            } catch {
                if Task.isCancelled { return }
                self.isBuffering = false
                self.isPlaying = false
                self.playbackError = error.localizedDescription

                // Если трек в очереди вернул 404 / блокировку региона / DRM — мягко пропускаем к следующему доступному треку
                if let scErr = error as? SoundCloudAPIError,
                   scErr.isSkippableTrackError,
                   self.queue.count > 1,
                   self.consecutiveSkippedTracks < min(self.queue.count - 1, 8),
                   (self.currentIndex + 1 < self.queue.count || self.repeatMode == .all) {
                    self.consecutiveSkippedTracks += 1
                    try? await Task.sleep(nanoseconds: 1_100_000_000)
                    if !Task.isCancelled {
                        self.playNextTrack(autoTriggered: false)
                    }
                } else {
                    self.consecutiveSkippedTracks = 0
                }
            }
        }
    }

    private func prepareAndPlay(asset: AVURLAsset, fallbackDuration: TimeInterval) {
        if let token = itemEndObserver {
            NotificationCenter.default.removeObserver(token)
            itemEndObserver = nil
        }

        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 12
        item.audioTimePitchAlgorithm = (speedPreset == .normal) ? .timeDomain : .varispeed

        itemStatusCancellable = item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self else { return }
                switch status {
                case .readyToPlay:
                    self.isBuffering = false
                    let itemSeconds = item.duration.seconds
                    if itemSeconds.isFinite && itemSeconds > 0 {
                        self.duration = itemSeconds
                    } else if fallbackDuration > 0 {
                        self.duration = fallbackDuration
                    }
                    self.updateNowPlayingInfo()
                case .failed:
                    self.isBuffering = false
                    self.isPlaying = false
                    self.playbackError = item.error?.localizedDescription ?? "Не удалось воспроизвести аудиопоток."
                case .unknown:
                    break
                @unknown default:
                    break
                }
            }

        itemEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.playNextTrack(autoTriggered: true)
            }
        }

        try? AVAudioSession.sharedInstance().setActive(true)
        player.automaticallyWaitsToMinimizeStalling = true
        player.replaceCurrentItem(with: item)
        player.playImmediately(atRate: Float(speedPreset.rawValue))
        isPlaying = true
        updateNowPlayingInfo()
    }

    private func applySpeedAndPitchAlgorithm() {
        // Для Slowed (0.8x) и Nightcore (1.25x) используем .varispeed (сдвиг темпа вместе с высотой тона)
        player.currentItem?.audioTimePitchAlgorithm = (speedPreset == .normal) ? .timeDomain : .varispeed
        if isPlaying {
            player.rate = Float(speedPreset.rawValue)
        }
    }

    private func loadArtworkAndPalette(for track: SCTrack) {
        let cacheKey = track.highResArtworkURL?.absoluteString ?? "track_\(track.id)"
        if let cachedPalette = ColorExtractor.cachedPalette(for: cacheKey) {
            withAnimation(.easeInOut(duration: 0.65)) {
                self.currentPalette = cachedPalette
            }
        }

        Task {
            let img = await ArtworkMemoryCache.shared.loadImage(url: track.highResArtworkURL, trackId: track.id)
            guard self.currentTrack?.id == track.id else { return }
            self.currentArtworkImage = img
            if let img {
                let extracted = ColorExtractor.extractPalette(from: img, cacheKey: cacheKey)
                withAnimation(.easeInOut(duration: 0.7)) {
                    self.currentPalette = extracted
                }
            } else {
                withAnimation(.easeInOut(duration: 0.5)) {
                    self.currentPalette = .fallback
                }
            }
            self.updateNowPlayingInfo()
        }
    }

    // MARK: - AVAudioSession, Lock Screen (MPNowPlayingInfoCenter & MPRemoteCommandCenter)

    private func configureAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
        } catch {
            // В симуляторе без аудиоустройства игнорируем некритичную ошибку активации
        }
    }

    private func attachPeriodicTimeObserver() {
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor in
                guard let self, !self.isScrubbing else { return }
                let secs = time.seconds
                if secs.isFinite && secs >= 0 {
                    self.currentTime = secs
                }
            }
        }
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.resume()
            }
            return .success
        }

        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.pause()
            }
            return .success
        }

        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.togglePlayPause()
            }
            return .success
        }

        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.playNextTrack()
            }
            return .success
        }

        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.playPreviousTrack()
            }
            return .success
        }

        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let targetTime = posEvent.positionTime
            Task { @MainActor in
                self?.seek(to: targetTime)
            }
            return .success
        }
    }

    private func observeAudioNotifications() {
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let info = note.userInfo,
                  let typeValue = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }

            Task { @MainActor in
                switch type {
                case .began:
                    self?.pause()
                case .ended:
                    if let optValue = info[AVAudioSessionInterruptionOptionKey] as? UInt {
                        let options = AVAudioSession.InterruptionOptions(rawValue: optValue)
                        if options.contains(.shouldResume) {
                            self?.resume()
                        }
                    }
                @unknown default:
                    break
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let info = note.userInfo,
                  let reasonValue = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue),
                  reason == .oldDeviceUnavailable else { return }

            Task { @MainActor in
                self?.pause()
            }
        }
    }

    private func updateNowPlayingInfo() {
        guard let track = currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.displayTitle,
            MPMediaItemPropertyArtist: track.artistName,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? speedPreset.rawValue : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: speedPreset.rawValue
        ]

        if let genre = track.genre, !genre.isEmpty {
            info[MPMediaItemPropertyGenre] = genre
        }

        if let image = currentArtworkImage {
            let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            info[MPMediaItemPropertyArtwork] = artwork
        }

        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
