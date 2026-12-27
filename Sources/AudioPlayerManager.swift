import AVFoundation
import Combine
import Foundation
import MediaPlayer
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Режимы повтора, таймера сна и пресеты эквалайзера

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
        case .off: return "Выкл"
        case .minutes(let m): return "\(m) мин"
        case .endOfTrack: return "В конце трека"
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

enum EQPreset: String, CaseIterable, Identifiable {
    case flat = "flat"
    case bassBoost = "bassBoost"
    case phonkTrap = "phonkTrap"
    case rapVocal = "rapVocal"
    case club = "club"
    case crystalHighs = "crystalHighs"
    case custom = "custom"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .flat: return "Плоский"
        case .bassBoost: return "Bass Boost"
        case .phonkTrap: return "Phonk / Trap"
        case .rapVocal: return "Рэп и вокал"
        case .club: return "Клубный"
        case .crystalHighs: return "Кристальные высокие"
        case .custom: return "Свой"
        }
    }

    /// 6 полос: 60 Гц, 150 Гц, 400 Гц, 1 кГц, 4 кГц, 12 кГц (в дБ)
    var gains: [Float] {
        switch self {
        case .flat: return [0, 0, 0, 0, 0, 0]
        case .bassBoost: return [8.0, 5.5, 1.0, 0.0, 1.0, 2.0]
        case .phonkTrap: return [9.0, 6.0, -2.0, 1.0, 4.0, 6.5]
        case .rapVocal: return [3.0, 2.0, 1.5, 5.0, 4.0, 2.0]
        case .club: return [6.0, 4.0, 0.0, 2.0, 4.5, 5.5]
        case .crystalHighs: return [0.0, 0.0, 0.0, 2.0, 6.5, 9.5]
        case .custom: return [0, 0, 0, 0, 0, 0]
        }
    }

    static let selectablePresets: [EQPreset] = [
        .flat, .bassBoost, .phonkTrap, .rapVocal, .club, .crystalHighs
    ]
}

// MARK: - Проксирующий загрузчик медиапотоков (AVAssetResourceLoaderDelegate)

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

// MARK: - Изолированный легковесный тикер прогресса (не вызывает перерисовку списков на 120Hz)

@MainActor
final class PlaybackProgressTicker: ObservableObject {
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0

    var progressFraction: Double {
        guard duration > 0 else { return 0 }
        return min(1.0, max(0.0, currentTime / duration))
    }
}

// MARK: - Менеджер аудиоплеера с AVAudioEngine (6-band EQ, Preamp +12dB, TimePitch, Crossfade, без нормализации)

@MainActor
final class AudioPlayerManager: ObservableObject {
    static let shared = AudioPlayerManager()

    /// Отдельный ObservableObject тикер: на него подписаны ТОЛЬКО скраббер, тайминги и экран караоке
    let progressTicker = PlaybackProgressTicker()

    static let eqFrequencies: [Float] = [60, 150, 400, 1000, 4000, 12000]
    static let eqLabels: [String] = ["60 Гц", "150 Гц", "400 Гц", "1 кГц", "4 кГц", "12 кГц"]

    // MARK: Published State

    @Published private(set) var currentTrack: SCTrack?
    @Published private(set) var queue: [SCTrack] = []
    @Published private(set) var currentIndex: Int = 0

    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var isBuffering: Bool = false
    @Published private(set) var activeStreamBadge: String = ""
    @Published var playbackError: String?
    @Published var statusToastMessage: String?
    @Published var statusToastIcon: String?

    var currentTime: TimeInterval {
        get { progressTicker.currentTime }
        set { progressTicker.currentTime = newValue }
    }

    var duration: TimeInterval {
        get { progressTicker.duration }
        set { progressTicker.duration = newValue }
    }

    @Published private(set) var isShuffleEnabled: Bool = false
    @Published private(set) var repeatMode: RepeatMode = .off
    @Published private(set) var isInfiniteRadioEnabled: Bool = false
    @Published private(set) var currentOutputRouteName: String = "iPhone"

    @Published var speedPreset: PlaybackSpeedPreset {
        didSet {
            UserDefaults.standard.set(speedPreset.rawValue, forKey: Keys.speed)
            applySpeedAndPitchSettings()
            updateNowPlayingInfo()
            if !isApplyingRemoteMirror && RemoteConnectManager.shared.isControllingRemote {
                RemoteConnectManager.shared.sendAction("speed", value: speedPreset.rawValue, boolValue: pitchShiftsWithSpeed)
            }
        }
    }

    @Published var pitchShiftsWithSpeed: Bool {
        didSet {
            UserDefaults.standard.set(pitchShiftsWithSpeed, forKey: Keys.pitchShiftsWithSpeed)
            applySpeedAndPitchSettings()
            if !isApplyingRemoteMirror && RemoteConnectManager.shared.isControllingRemote {
                RemoteConnectManager.shared.sendAction("speed", value: speedPreset.rawValue, boolValue: pitchShiftsWithSpeed)
            }
        }
    }

    @Published var crossfadeDuration: CrossfadeDuration {
        didSet {
            UserDefaults.standard.set(crossfadeDuration.rawValue, forKey: Keys.crossfade)
        }
    }

    // MARK: Equalizer & Preamp (Без нормализации и компрессии!)

    @Published var isEQEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEQEnabled, forKey: Keys.eqEnabled)
            applyEQSettings()
            promoteToDSPEngineIfNeeded()
        }
    }

    @Published var preampGainDB: Float {
        didSet {
            let clamped = min(12.0, max(0.0, preampGainDB))
            if clamped != preampGainDB { preampGainDB = clamped; return }
            UserDefaults.standard.set(preampGainDB, forKey: Keys.preampGain)
            applyEQSettings()
            promoteToDSPEngineIfNeeded()
        }
    }

    @Published var bassBoostPercent: Float {
        didSet {
            let clamped = min(100.0, max(0.0, bassBoostPercent))
            if clamped != bassBoostPercent { bassBoostPercent = clamped; return }
            UserDefaults.standard.set(bassBoostPercent, forKey: Keys.bassBoost)
        }
    }

    @Published var eqBandGains: [Float] {
        didSet {
            UserDefaults.standard.set(eqBandGains, forKey: Keys.eqBands)
            applyEQSettings()
        }
    }

    @Published var selectedEQPreset: EQPreset {
        didSet {
            UserDefaults.standard.set(selectedEQPreset.rawValue, forKey: Keys.eqPreset)
        }
    }

    @Published private(set) var sleepTimerOption: SleepTimerOption = .off
    @Published private(set) var sleepTimerRemainingSeconds: Int?
    @Published var currentArtworkImage: UIImage?
    @Published var currentPalette: ExtractedPalette = .fallback

    private enum Keys {
        static let speed = "sc.player.speed"
        static let pitchShiftsWithSpeed = "sc.player.pitchShiftsWithSpeed"
        static let crossfade = "sc.player.crossfade"
        static let eqEnabled = "sc.eq.enabled"
        static let preampGain = "sc.eq.preampGain"
        static let bassBoost = "sc.eq.bassBoost"
        static let eqBands = "sc.eq.bands"
        static let eqPreset = "sc.eq.preset"
    }

    // MARK: - Dual Engine (AVAudioEngine DSP + AVPlayer Instant Stream Fallback)

    private let audioEngine = AVAudioEngine()
    private let deckA = AVAudioPlayerNode()
    private let deckB = AVAudioPlayerNode()
    private let pitchA = AVAudioUnitTimePitch()
    private let pitchB = AVAudioUnitTimePitch()
    private let crossfadeMixer = AVAudioMixerNode()
    private let eqUnit = AVAudioUnitEQ(numberOfBands: 6)

    private var activeDeckIndex: Int = 0 // 0 = A, 1 = B
    private var activeAudioFile: AVAudioFile?
    private var segmentStartFrame: AVAudioFramePosition = 0
    private var scheduleGeneration: Int = 0
    private var isUsingDSPEngine: Bool = false
    private var isUsingYouTubeEmbed: Bool = false
    private var activeSourceSelectionID: String? = nil
    private var isEngineConfigured: Bool = false

    private let avPlayer = AVPlayer()
    private let resourceLoaderDelegate = ProxiedAudioResourceLoader()
    private var currentLocalAudioURL: URL?

    private var originalUnshuffledQueue: [SCTrack] = []
    private var avPlayerTimeObserver: Any?
    private var dspTimer: Timer?
    private var itemEndObserver: NSObjectProtocol?
    private var itemStatusCancellable: AnyCancellable?

    private var sleepTimerTask: Task<Void, Never>?
    private var sleepFadeTask: Task<Void, Never>?
    private var crossfadeTask: Task<Void, Never>?
    private var loadTrackTask: Task<Void, Never>?
    private var backgroundCacheTask: Task<Void, Never>?
    private var radioFetchTask: Task<Void, Never>?
    private var toastClearTask: Task<Void, Never>?
    private var bufferingWatchdogTask: Task<Void, Never>?
    private var idleAudioDeactivateTask: Task<Void, Never>?

    private var isCrossfading: Bool = false
    private var consecutiveSkippedTracks: Int = 0
    private var isScrubbing: Bool = false
    private var masterFadeMultiplier: Float = 1.0

    // Блокировка отскока перемотки (Snap-Back Lock)
    private var pendingSeekTime: Double? = nil
    private var seekLockUntil: Date = .distantPast
    private var isApplyingRemoteMirror: Bool = false

    // Устойчивость AVAudioEngine и восстановление сессии
    private var wasPlayingBeforeInterruption: Bool = false
    private var restoredSeekOffset: TimeInterval? = nil
    private var hasLoadedCurrentTrackStream: Bool = false

    private struct SavedPlaybackState: Codable {
        let queue: [SCTrack]
        let currentIndex: Int
        let currentTime: TimeInterval
        let duration: TimeInterval
        let isShuffleEnabled: Bool
        let repeatModeRaw: String
    }

    private var activeDeck: AVAudioPlayerNode { activeDeckIndex == 0 ? deckA : deckB }
    private var inactiveDeck: AVAudioPlayerNode { activeDeckIndex == 0 ? deckB : deckA }
    private var activePitchNode: AVAudioUnitTimePitch { activeDeckIndex == 0 ? pitchA : pitchB }

    private var needsDSPEngineImmediately: Bool {
        isEQEnabled || preampGainDB > 0.05 || crossfadeDuration != .off || speedPreset != .normal
    }

    private init() {
        let defaults = UserDefaults.standard

        let savedSpeed = defaults.double(forKey: Keys.speed)
        self.speedPreset = PlaybackSpeedPreset(rawValue: savedSpeed) ?? .normal

        if defaults.object(forKey: Keys.pitchShiftsWithSpeed) == nil {
            self.pitchShiftsWithSpeed = true
        } else {
            self.pitchShiftsWithSpeed = defaults.bool(forKey: Keys.pitchShiftsWithSpeed)
        }

        let savedCrossfade = defaults.double(forKey: Keys.crossfade)
        self.crossfadeDuration = CrossfadeDuration(rawValue: savedCrossfade) ?? .off

        self.isEQEnabled = defaults.bool(forKey: Keys.eqEnabled)
        self.preampGainDB = defaults.float(forKey: Keys.preampGain)
        self.bassBoostPercent = defaults.float(forKey: Keys.bassBoost)

        if let savedBands = defaults.array(forKey: Keys.eqBands) as? [Float], savedBands.count == 6 {
            self.eqBandGains = savedBands
        } else if let savedDoubles = defaults.array(forKey: Keys.eqBands) as? [Double], savedDoubles.count == 6 {
            self.eqBandGains = savedDoubles.map { Float($0) }
        } else {
            self.eqBandGains = [0, 0, 0, 0, 0, 0]
        }

        let rawPreset = defaults.string(forKey: Keys.eqPreset) ?? EQPreset.flat.rawValue
        self.selectedEQPreset = EQPreset(rawValue: rawPreset) ?? .flat

        configureAudioSession()
        configureDSPEngine()
        configureYouTubeEmbedBridge()
        configureRemoteCommands()
        observeAudioNotifications()
        attachPeriodicTimeObservers()
        refreshOutputRouteName()
        restorePlaybackState()
    }

    // MARK: - Двусторонний мост с резервным плеером YouTube IFrame API (WKWebView)

    private func configureYouTubeEmbedBridge() {
        let yt = YouTubeEmbedPlayer.shared

        yt.onTimeUpdate = { [weak self] current, dur in
            guard let self, self.isUsingYouTubeEmbed, !self.isScrubbing else { return }
            if dur > 1 && abs(self.duration - dur) > 0.5 {
                self.duration = dur
                self.updateNowPlayingInfo()
            }
            self.applyObservedPlaybackTime(current)
        }

        yt.onStateChange = { [weak self] playing, buffering in
            guard let self, self.isUsingYouTubeEmbed else { return }
            self.isPlaying = playing
            self.isBuffering = buffering
            self.updateNowPlayingInfo()
        }

        yt.onEnded = { [weak self] in
            guard let self, self.isUsingYouTubeEmbed else { return }
            self.playNextTrack(autoTriggered: true)
        }

        yt.onUnplayableError = { [weak self] in
            guard let self, self.isUsingYouTubeEmbed else { return }
            self.isUsingYouTubeEmbed = false
            self.handleLoadFailure(error: SoundCloudAPIError.drmProtectedTrack)
        }
    }

    // MARK: - Настройка AVAudioEngine (без нормализации и компрессии!)

    private func configureDSPEngine() {
        guard !isEngineConfigured else { return }

        audioEngine.attach(deckA)
        audioEngine.attach(deckB)
        audioEngine.attach(pitchA)
        audioEngine.attach(pitchB)
        audioEngine.attach(crossfadeMixer)
        audioEngine.attach(eqUnit)

        // Настройка 6 параметрических/шельфовых полос EQ
        for i in 0..<6 {
            let band = eqUnit.bands[i]
            if i == 0 {
                band.filterType = .lowShelf
            } else if i == 5 {
                band.filterType = .highShelf
            } else {
                band.filterType = .parametric
                band.bandwidth = 1.0
            }
            band.frequency = Self.eqFrequencies[i]
            band.gain = eqBandGains[i]
            band.bypass = !isEQEnabled
        }
        eqUnit.globalGain = preampGainDB
        eqUnit.bypass = false

        // Чистая цепь без лимитеров и нормализации:
        // Deck A -> Pitch A -> CrossfadeMixer -> 6-Band EQ (+Preamp) -> MainMixer -> Output
        // Deck B -> Pitch B -> CrossfadeMixer
        audioEngine.connect(deckA, to: pitchA, format: nil)
        audioEngine.connect(pitchA, to: crossfadeMixer, format: nil)
        audioEngine.connect(deckB, to: pitchB, format: nil)
        audioEngine.connect(pitchB, to: crossfadeMixer, format: nil)
        audioEngine.connect(crossfadeMixer, to: eqUnit, format: nil)
        audioEngine.connect(eqUnit, to: audioEngine.mainMixerNode, format: nil)

        audioEngine.mainMixerNode.outputVolume = 1.0
        audioEngine.prepare()
        isEngineConfigured = true

        applyEQSettings()
        applySpeedAndPitchSettings()
    }

    private func ensureEngineRunning() -> Bool {
        idleAudioDeactivateTask?.cancel()
        idleAudioDeactivateTask = nil
        configureDSPEngine()
        if !audioEngine.isRunning {
            do {
                try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
                try AVAudioSession.sharedInstance().setActive(true)
                try audioEngine.start()
            } catch {
                return false
            }
        }
        return true
    }

    // MARK: - Управление эквалайзером и Bass Boost

    func applyEQPreset(_ preset: EQPreset) {
        selectedEQPreset = preset
        if preset != .custom {
            eqBandGains = preset.gains
            // Синхронизируем отображение ползунка Bass Boost с 60 Гц
            bassBoostPercent = min(100, max(0, (preset.gains[0] / 12.0) * 100.0))
            if !isEQEnabled && preset != .flat {
                isEQEnabled = true
            }
        }
    }

    func setBandGain(index: Int, gain: Float) {
        guard eqBandGains.indices.contains(index) else { return }
        let clamped = min(12.0, max(-12.0, gain))
        eqBandGains[index] = clamped
        selectedEQPreset = .custom
        if index == 0 {
            bassBoostPercent = min(100, max(0, (clamped / 12.0) * 100.0))
        }
        if !isEQEnabled {
            isEQEnabled = true
        }
    }

    func setBassBoost(percent: Float) {
        let clamped = min(100.0, max(0.0, percent))
        bassBoostPercent = clamped
        let boost60 = (clamped / 100.0) * 11.0
        let boost150 = (clamped / 100.0) * 7.5
        var updated = eqBandGains
        updated[0] = boost60
        updated[1] = boost150
        eqBandGains = updated
        selectedEQPreset = clamped > 0.5 ? .custom : selectedEQPreset
        if clamped > 0.5 && !isEQEnabled {
            isEQEnabled = true
        }
    }

    func resetEqualizer() {
        isEQEnabled = false
        preampGainDB = 0
        bassBoostPercent = 0
        eqBandGains = [0, 0, 0, 0, 0, 0]
        selectedEQPreset = .flat
        speedPreset = .normal
        pitchShiftsWithSpeed = true
    }

    private func applyEQSettings() {
        guard isEngineConfigured else { return }
        for i in 0..<min(6, eqUnit.bands.count) {
            eqUnit.bands[i].gain = eqBandGains[i]
            eqUnit.bands[i].bypass = !isEQEnabled
        }
        // globalGain (Preamp) работает с полным динамическим диапазоном от 0 до +12 дБ
        eqUnit.globalGain = preampGainDB
    }

    private func applySpeedAndPitchSettings() {
        let rate = Float(speedPreset.rawValue)
        // Если включено «Изменять тон при смене скорости», рассчитываем точный сдвиг в центах: 1200 * log2(rate)
        let pitchCents: Float = pitchShiftsWithSpeed ? Float(1200.0 * log2(speedPreset.rawValue)) : 0.0

        pitchA.rate = rate
        pitchA.pitch = pitchCents
        pitchB.rate = rate
        pitchB.pitch = pitchCents

        // Для AVPlayer fallback также синхронизируем алгоритм pitch
        avPlayer.currentItem?.audioTimePitchAlgorithm = pitchShiftsWithSpeed ? .varispeed : .timeDomain
        if isUsingYouTubeEmbed {
            YouTubeEmbedPlayer.shared.setPlaybackRate(speedPreset.rawValue)
        } else if !isUsingDSPEngine && isPlaying {
            avPlayer.rate = rate
        }
    }

    /// Если пользователь включил EQ или Preamp во время потокового воспроизведения через AVPlayer,
    /// бесшовно переводим текущий трек на AVAudioEngine в той же секунде.
    private func promoteToDSPEngineIfNeeded() {
        guard !isUsingDSPEngine,
              !isUsingYouTubeEmbed,
              needsDSPEngineImmediately,
              let track = currentTrack else { return }

        if let localURL = currentLocalAudioURL ?? OfflineCacheManager.shared.localAudioURL(for: track.id) ?? OfflineCacheManager.shared.tempPlaybackURL(for: track.id) {
            handoffAVPlayerToDSPEngine(localURL: localURL, atSeconds: currentTime, shouldPlay: isPlaying)
        }
    }

    private func handoffAVPlayerToDSPEngine(localURL: URL, atSeconds: TimeInterval, shouldPlay: Bool) {
        let trackID = currentTrack?.id
        Task { [weak self] in
            let openedFile: AVAudioFile? = await Task.detached(priority: .userInitiated) {
                try? AVAudioFile(forReading: localURL)
            }.value
            guard let self, let file = openedFile, self.currentTrack?.id == trackID else { return }
            self.avPlayer.pause()
            self.avPlayer.replaceCurrentItem(with: nil)

            self.isUsingDSPEngine = true
            self.startFileOnActiveDeck(file: file, fromSeconds: atSeconds, shouldPlay: shouldPlay)
        }
    }

    // MARK: - Computed Properties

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
        if RemoteConnectManager.shared.isControllingRemote {
            parts.append("ПК")
        }
        if !activeStreamBadge.isEmpty {
            parts.append(activeStreamBadge)
        }
        if let speedBadge = speedPreset.playerBadge {
            parts.append(speedBadge)
        }
        if !RemoteConnectManager.shared.isControllingRemote && !isUsingYouTubeEmbed && (isEQEnabled || preampGainDB > 0.1) {
            parts.append("EQ")
        }
        return parts.joined(separator: " • ")
    }

    func showToast(_ message: String, icon: String? = nil) {
        toastClearTask?.cancel()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
            statusToastIcon = icon
            statusToastMessage = message
        }
        toastClearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if !Task.isCancelled {
                await MainActor.run {
                    withAnimation(.easeOut(duration: 0.25)) {
                        self?.statusToastMessage = nil
                        self?.statusToastIcon = nil
                    }
                }
            }
        }
    }

    // MARK: - Запуск очереди и управление треками

    func playTrack(_ track: SCTrack, in contextQueue: [SCTrack]? = nil, startShuffled: Bool = false) {
        let baseList = (contextQueue?.isEmpty == false) ? contextQueue! : [track]
        originalUnshuffledQueue = baseList
        isShuffleEnabled = startShuffled

        if startShuffled {
            var rest = baseList.filter { $0.id != track.id }
            rest.shuffle()
            queue = [track] + rest
            currentIndex = 0
        } else {
            queue = baseList
            currentIndex = baseList.firstIndex(where: { $0.id == track.id }) ?? 0
        }

        consecutiveSkippedTracks = 0

        if RemoteConnectManager.shared.isControllingRemote {
            prepareOptimisticRemoteTrack(track)
            RemoteConnectManager.shared.sendPlayTracks(track, queue: queue, startPosition: 0, autoPlay: true)
            return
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
        consecutiveSkippedTracks = 0

        if RemoteConnectManager.shared.isControllingRemote, let first = shuffled.first {
            prepareOptimisticRemoteTrack(first)
            RemoteConnectManager.shared.sendPlayTracks(first, queue: shuffled, startPosition: 0, autoPlay: true)
            return
        }
        startLoadingCurrentTrack()
    }

    /// Запуск радиостанции по треку (`/tracks/{id}/related`)
    func startTrackRadio(from track: SCTrack) {
        isInfiniteRadioEnabled = true
        showToast("Запускаем радио по треку…")

        Task { [weak self] in
            guard let self else { return }
            do {
                let related = try await SoundCloudAPI.shared.fetchRelatedTracks(trackID: track.id, limit: 25)
                let playable = related.filter { !$0.isBlockedInRegion && !$0.isPreviewOnly && $0.id != track.id }
                if playable.isEmpty {
                    self.showToast("Похожие треки не найдены")
                    return
                }
                if self.currentTrack?.id == track.id {
                    // Оставляем текущий трек играть и обновляем всё, что «Далее»
                    let prefix = Array(self.queue.prefix(self.currentIndex + 1))
                    self.queue = prefix + playable
                    self.originalUnshuffledQueue = self.queue
                    self.showToast("Радио: добавлено \(TimeFormatter.russianTrackCount(playable.count))")
                } else {
                    self.playTrack(track, in: [track] + playable)
                    self.showToast("Радио по треку запущено")
                }
            } catch {
                self.showToast("Не удалось загрузить радио")
            }
        }
    }

    func toggleInfiniteRadio() {
        isInfiniteRadioEnabled.toggle()
        if isInfiniteRadioEnabled {
            replenishInfiniteRadioIfNeeded(force: true)
            showToast("Бесконечное радио включено")
        } else {
            showToast("Бесконечное радио выключено")
        }
    }

    private func replenishInfiniteRadioIfNeeded(force: Bool = false) {
        guard isInfiniteRadioEnabled, let seedTrack = currentTrack ?? queue.last else { return }
        let remainingCount = max(0, queue.count - 1 - currentIndex)
        guard force || remainingCount <= 2 else { return }

        radioFetchTask?.cancel()
        radioFetchTask = Task { [weak self] in
            guard let self else { return }
            guard let related = try? await SoundCloudAPI.shared.fetchRelatedTracks(trackID: seedTrack.id, limit: 18) else { return }
            if Task.isCancelled { return }
            let existingIDs = Set(self.queue.map(\.id))
            let fresh = related.filter { !$0.isBlockedInRegion && !$0.isPreviewOnly && !existingIDs.contains($0.id) }
            if !fresh.isEmpty {
                self.queue.append(contentsOf: fresh)
                self.originalUnshuffledQueue.append(contentsOf: fresh)
            }
        }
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
        if RemoteConnectManager.shared.isControllingRemote {
            isPlaying = true
            RemoteConnectManager.shared.lockOptimisticPlayState(true)
            RemoteConnectManager.shared.sendAction("play")
            updateNowPlayingInfo()
            return
        }
        cancelSleepFadeAndRestoreVolume()
        idleAudioDeactivateTask?.cancel()
        idleAudioDeactivateTask = nil
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)
        applySpeedAndPitchSettings()

        // Если трек был восстановлен после перезапуска приложения — загружаем поток с сохранённого таймкода
        if !hasLoadedCurrentTrackStream {
            let startOffset = restoredSeekOffset ?? currentTime
            restoredSeekOffset = nil
            startLoadingCurrentTrack(initialSeekSeconds: startOffset)
            return
        }

        if isUsingYouTubeEmbed {
            YouTubeEmbedPlayer.shared.play()
            isPlaying = true
            updateNowPlayingInfo()
            return
        }

        if isUsingDSPEngine {
            if !audioEngine.isRunning, let file = activeAudioFile {
                reconfigureAndRestartDSPEngine(resumeAt: pendingSeekTime ?? currentTime, shouldPlay: true)
                isPlaying = true
                updateNowPlayingInfo()
                return
            }
            guard ensureEngineRunning() else { return }
            if !activeDeck.isPlaying {
                if activeAudioFile != nil && currentTime >= max(0.5, duration - 0.1) {
                    seek(to: 0)
                }
                activeDeck.play()
            }
        } else {
            avPlayer.playImmediately(atRate: Float(speedPreset.rawValue))
        }

        isPlaying = true
        updateNowPlayingInfo()
    }

    func pause() {
        if RemoteConnectManager.shared.isControllingRemote {
            isPlaying = false
            RemoteConnectManager.shared.lockOptimisticPlayState(false)
            RemoteConnectManager.shared.sendAction("pause")
            updateNowPlayingInfo()
            return
        }
        if isUsingYouTubeEmbed {
            YouTubeEmbedPlayer.shared.pause()
        } else if isUsingDSPEngine {
            deckA.pause()
            deckB.pause()
            if audioEngine.isRunning {
                audioEngine.pause()
            }
        } else {
            avPlayer.pause()
        }
        isPlaying = false
        updateNowPlayingInfo()
        savePlaybackState()
        scheduleIdleAudioSessionDeactivation()
    }

    /// Освобождает AVAudioSession в простое, чтобы Telegram (голосовые/кружки), Камера и звонки не конфликтовали с фоновым Cloud X.
    func deactivateAudioSessionIfIdle(immediate: Bool = false) {
        idleAudioDeactivateTask?.cancel()
        idleAudioDeactivateTask = nil

        let performDeactivate = { [weak self] in
            guard let self else { return }
            guard !self.isPlaying, !RemoteConnectManager.shared.isControllingRemote else { return }
            if self.audioEngine.isRunning {
                self.deckA.pause()
                self.deckB.pause()
                self.audioEngine.stop()
            }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }

        if immediate {
            performDeactivate()
        } else {
            scheduleIdleAudioSessionDeactivation()
        }
    }

    private func scheduleIdleAudioSessionDeactivation() {
        idleAudioDeactivateTask?.cancel()
        idleAudioDeactivateTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.deactivateAudioSessionIfIdle(immediate: true)
        }
    }

    func playNextTrack(autoTriggered: Bool = false) {
        if RemoteConnectManager.shared.isControllingRemote {
            if !autoTriggered {
                RemoteConnectManager.shared.sendAction("next")
            }
            return
        }
        guard !queue.isEmpty else { return }
        cancelCrossfade()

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
            replenishInfiniteRadioIfNeeded()
        } else if repeatMode == .all {
            currentIndex = 0
            startLoadingCurrentTrack()
        } else if isInfiniteRadioEnabled, let seed = currentTrack {
            Task { [weak self] in
                guard let self else { return }
                if let related = try? await SoundCloudAPI.shared.fetchRelatedTracks(trackID: seed.id, limit: 15) {
                    let existing = Set(self.queue.map(\.id))
                    let fresh = related.filter { !$0.isBlockedInRegion && !$0.isPreviewOnly && !existing.contains($0.id) }
                    if !fresh.isEmpty {
                        self.queue.append(contentsOf: fresh)
                        self.originalUnshuffledQueue.append(contentsOf: fresh)
                        self.currentIndex += 1
                        self.startLoadingCurrentTrack()
                        return
                    }
                }
                self.pause()
                self.seek(to: 0)
            }
        } else {
            pause()
            seek(to: 0)
        }
    }

    func playPreviousTrack() {
        if RemoteConnectManager.shared.isControllingRemote {
            RemoteConnectManager.shared.sendAction("prev")
            return
        }
        guard !queue.isEmpty else { return }
        cancelCrossfade()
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
        if RemoteConnectManager.shared.isControllingRemote {
            let targetTrack = queue[index]
            currentIndex = index
            prepareOptimisticRemoteTrack(targetTrack)
            RemoteConnectManager.shared.sendPlayTracks(targetTrack, queue: queue, startPosition: 0, autoPlay: true)
            return
        }
        cancelCrossfade()
        currentIndex = index
        consecutiveSkippedTracks = 0
        startLoadingCurrentTrack()
        replenishInfiniteRadioIfNeeded()
    }

    func moveQueueItems(from source: IndexSet, to destination: Int) {
        let baseOffset = currentIndex + 1
        guard baseOffset < queue.count else { return }
        var upcoming = Array(queue[baseOffset...])
        upcoming.move(fromOffsets: source, toOffset: destination)
        queue.replaceSubrange(baseOffset..<queue.count, with: upcoming)
        savePlaybackState()
    }

    func insertNextInQueue(_ track: SCTrack) {
        if queue.isEmpty {
            playTrack(track)
            return
        }
        let targetIndex = min(queue.count, currentIndex + 1)
        queue.insert(track, at: targetIndex)
        originalUnshuffledQueue.append(track)
        savePlaybackState()
        showToast("Будет играть следующим", icon: "text.line.first.and.arrowtriangle.forward")
    }

    func appendToQueue(_ track: SCTrack) {
        if queue.isEmpty {
            playTrack(track)
            return
        }
        queue.append(track)
        originalUnshuffledQueue.append(track)
        savePlaybackState()
        showToast("Добавлено в очередь", icon: "text.append")
    }

    func removeFromQueue(at index: Int) {
        guard queue.indices.contains(index), index != currentIndex else { return }
        queue.remove(at: index)
        if index < currentIndex {
            currentIndex -= 1
        }
        savePlaybackState()
    }

    // MARK: - Перемотка (с защитой от двойного отскока), Шаффл, Повтор, Скорость, Таймер сна

    func beginScrubbing() {
        isScrubbing = true
    }

    func updateScrubPreview(fraction: Double) {
        guard duration > 0 else { return }
        let target = min(duration, max(0, duration * fraction))
        currentTime = target
    }

    func endScrubbing(atFraction fraction: Double) {
        let target = max(0, min(duration, duration * min(1.0, max(0.0, fraction))))
        // Жёстко фиксируем целевое время ДО снятия isScrubbing — полностью убирает snap-back!
        pendingSeekTime = target
        seekLockUntil = Date().addingTimeInterval(0.9)
        currentTime = target
        isScrubbing = false
        seek(to: target)
    }

    func seek(to seconds: TimeInterval) {
        let upper = duration > 0 ? duration : max(0, seconds)
        let clamped = max(0, min(seconds, upper))

        // Ставим блокировку тиков старого буфера до фактического завершения перемотки
        pendingSeekTime = clamped
        seekLockUntil = Date().addingTimeInterval(0.9)
        currentTime = clamped

        if RemoteConnectManager.shared.isControllingRemote {
            pendingSeekTime = clamped
            seekLockUntil = Date().addingTimeInterval(3.2)
            RemoteConnectManager.shared.lockOptimisticSeek(clamped)
            RemoteConnectManager.shared.sendAction("seek", value: clamped)
            updateNowPlayingInfo()
            return
        }

        // Если трек ещё не подгружен после холодного восстановления — запоминаем позицию
        if !hasLoadedCurrentTrackStream {
            restoredSeekOffset = clamped
            updateNowPlayingInfo()
            savePlaybackState()
            return
        }

        if isUsingYouTubeEmbed {
            YouTubeEmbedPlayer.shared.seek(to: clamped)
            updateNowPlayingInfo()
        } else if isUsingDSPEngine, let file = activeAudioFile {
            let wasPlaying = isPlaying
            startFileOnActiveDeck(file: file, fromSeconds: clamped, shouldPlay: wasPlaying)
            updateNowPlayingInfo()
        } else {
            let cmTime = CMTime(seconds: clamped, preferredTimescale: 600)
            avPlayer.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
                Task { @MainActor in
                    guard let self else { return }
                    if finished, let pending = self.pendingSeekTime, abs(pending - clamped) < 0.05 {
                        self.currentTime = clamped
                    }
                    self.updateNowPlayingInfo()
                }
            }
        }
        savePlaybackState()
    }

    func toggleShuffle() {
        if RemoteConnectManager.shared.isControllingRemote {
            isShuffleEnabled.toggle()
            RemoteConnectManager.shared.sendAction("shuffle", boolValue: isShuffleEnabled)
            return
        }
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
        if RemoteConnectManager.shared.isControllingRemote {
            RemoteConnectManager.shared.sendAction("repeat", stringValue: repeatMode.rawValue)
        }
    }

    // MARK: - Синхронизация SoundCloud+ Connect (зеркалирование ПК и бесшовный Handoff)

    private func prepareOptimisticRemoteTrack(_ track: SCTrack) {
        let prevID = currentTrack?.id
        currentTrack = track
        playbackError = nil
        isBuffering = false
        isPlaying = true
        currentTime = 0
        pendingSeekTime = 0
        seekLockUntil = Date().addingTimeInterval(1.1)
        let dur = max(1, track.realTrackDurationSeconds > 0 ? track.realTrackDurationSeconds : track.durationSeconds)
        duration = dur
        if prevID != track.id {
            loadArtworkAndPalette(for: track)
        }
        updateNowPlayingInfo()
    }

    func pauseLocalAudioForRemoteControl() {
        loadTrackTask?.cancel()
        backgroundCacheTask?.cancel()
        cancelCrossfade()
        resourceLoaderDelegate.cancelAll()
        stopAllPlaybackEngines()
        hasLoadedCurrentTrackStream = false
    }

    func applyMirroredRemoteState(_ dev: RemotePCDevice) {
        isApplyingRemoteMirror = true
        defer { isApplyingRemoteMirror = false }

        let prevID = currentTrack?.id
        if let remoteTrack = dev.currentTrack {
            currentTrack = remoteTrack
            let rebuiltQueue = [remoteTrack] + dev.upcomingTracks
            queue = rebuiltQueue
            originalUnshuffledQueue = rebuiltQueue
            currentIndex = 0
            if prevID != remoteTrack.id {
                pendingSeekTime = nil
                seekLockUntil = .distantPast
                loadArtworkAndPalette(for: remoteTrack)
            }
        }

        isBuffering = false
        isPlaying = dev.isPlaying
        activeStreamBadge = dev.qualityBadge
        isShuffleEnabled = dev.shuffle
        if let rep = RepeatMode(rawValue: dev.repeatMode) {
            repeatMode = rep
        }
        if abs(dev.speed - 0.8) < 0.06 {
            speedPreset = .slowed
        } else if abs(dev.speed - 1.25) < 0.08 {
            speedPreset = .nightcore
        } else {
            speedPreset = .normal
        }
        if pitchShiftsWithSpeed != dev.pitchShift {
            pitchShiftsWithSpeed = dev.pitchShift
        }

        if dev.duration > 0 {
            duration = dev.duration
        }
        if !isScrubbing {
            if let pending = pendingSeekTime, Date() < seekLockUntil {
                if abs(dev.position - pending) <= 1.2 {
                    pendingSeekTime = nil
                    seekLockUntil = .distantPast
                    currentTime = dev.position
                }
            } else {
                pendingSeekTime = nil
                currentTime = dev.position
            }
        }
        updateNowPlayingInfo()
    }

    func tickMirroredRemoteTime(_ pos: Double, duration dur: Double) {
        guard !isScrubbing else { return }
        if let pending = pendingSeekTime, Date() < seekLockUntil {
            currentTime = pending
            return
        }
        if dur > 0 { duration = dur }
        currentTime = min(max(0, pos), max(1, duration))
    }

    func handoffFromRemote(track: SCTrack, upcoming: [SCTrack], position: Double, shouldPlay: Bool) {
        let fullQueue = [track] + upcoming
        originalUnshuffledQueue = fullQueue
        queue = fullQueue
        currentIndex = 0
        consecutiveSkippedTracks = 0
        if shouldPlay {
            startLoadingCurrentTrack(initialSeekSeconds: position)
        } else {
            pauseLocalAudioForRemoteControl()
            currentTrack = track
            duration = max(1, track.realTrackDurationSeconds > 0 ? track.realTrackDurationSeconds : track.durationSeconds)
            currentTime = position
            restoredSeekOffset = position
            hasLoadedCurrentTrackStream = false
            isPlaying = false
            loadArtworkAndPalette(for: track)
            updateNowPlayingInfo()
            savePlaybackState()
        }
    }

    func refreshAfterRemoteDisconnect() {
        isPlaying = false
        hasLoadedCurrentTrackStream = false
        restoredSeekOffset = currentTime
        updateNowPlayingInfo()
    }

    func cycleSpeedPreset() {
        speedPreset = speedPreset.nextPreset
    }

    func setSleepTimer(_ option: SleepTimerOption) {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        cancelSleepFadeAndRestoreVolume()
        sleepTimerOption = option

        switch option {
        case .off:
            sleepTimerRemainingSeconds = nil
        case .endOfTrack:
            sleepTimerRemainingSeconds = nil
            showToast("Пауза в конце трека")
        case .minutes(let mins):
            let totalSeconds = mins * 60
            sleepTimerRemainingSeconds = totalSeconds
            showToast("Таймер сна: \(mins) мин")
            sleepTimerTask = Task { [weak self] in
                var left = totalSeconds
                var startedFade = false
                while left > 0 && !Task.isCancelled {
                    if left <= 5 && !startedFade {
                        startedFade = true
                        await MainActor.run {
                            self?.beginSleepFadeOut(durationSeconds: Double(left))
                        }
                    }
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    if Task.isCancelled { return }
                    left -= 1
                    await MainActor.run {
                        self?.sleepTimerRemainingSeconds = left
                    }
                }
                if !Task.isCancelled {
                    await MainActor.run {
                        self?.pause()
                        self?.sleepTimerOption = .off
                        self?.sleepTimerRemainingSeconds = nil
                        self?.cancelSleepFadeAndRestoreVolume()
                    }
                }
            }
        }
    }

    private func beginSleepFadeOut(durationSeconds: Double) {
        sleepFadeTask?.cancel()
        let steps = max(10, Int(durationSeconds * 10))
        sleepFadeTask = Task { [weak self] in
            for step in 1...steps {
                if Task.isCancelled { return }
                let level = Float(max(0.0, 1.0 - Double(step) / Double(steps)))
                await MainActor.run {
                    self?.setMasterFadeVolume(level)
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
    }

    private func cancelSleepFadeAndRestoreVolume() {
        sleepFadeTask?.cancel()
        sleepFadeTask = nil
        setMasterFadeVolume(1.0)
    }

    private func setMasterFadeVolume(_ level: Float) {
        masterFadeMultiplier = level
        audioEngine.mainMixerNode.outputVolume = level
        if isUsingYouTubeEmbed {
            YouTubeEmbedPlayer.shared.setVolume(normalized: level)
        } else if !isUsingDSPEngine {
            avPlayer.volume = level
        }
    }

    // MARK: - Загрузка трека (Офлайн-кэш -> DSP AVAudioEngine / Мгновенный AVPlayer + автокэш + автопропуск 0.3с)

    private func startLoadingCurrentTrack(initialSeekSeconds: TimeInterval = 0) {
        guard queue.indices.contains(currentIndex) else { return }
        let track = queue[currentIndex]

        loadTrackTask?.cancel()
        backgroundCacheTask?.cancel()
        cancelCrossfade()
        resourceLoaderDelegate.cancelAll()
        stopAllPlaybackEngines()

        currentTrack = track
        currentLocalAudioURL = nil
        activeSourceSelectionID = nil
        playbackError = nil
        hasLoadedCurrentTrackStream = true
        restoredSeekOffset = nil
        if initialSeekSeconds > 0.5 {
            pendingSeekTime = initialSeekSeconds
            seekLockUntil = Date().addingTimeInterval(1.5)
            currentTime = initialSeekSeconds
        } else {
            pendingSeekTime = nil
            seekLockUntil = .distantPast
            currentTime = 0
        }
        let resolvedTrackDuration = max(1, track.realTrackDurationSeconds > 0 ? track.realTrackDurationSeconds : track.durationSeconds)
        duration = resolvedTrackDuration
        isBuffering = true
        activeStreamBadge = ""

        loadArtworkAndPalette(for: track)
        updateNowPlayingInfo()
        savePlaybackState()

        loadTrackTask = Task { [weak self] in
            guard let self else { return }
            do {
                // 1. Проверяем локальный офлайн-кэш или временный кэш -> мгновенный запуск на AVAudioEngine!
                if let offlineURL = OfflineCacheManager.shared.localAudioURL(for: track.id) {
                    if Task.isCancelled { return }
                    self.currentLocalAudioURL = offlineURL
                    self.activeStreamBadge = "ОФЛАЙН"
                    self.consecutiveSkippedTracks = 0
                    self.startLocalFilePlayback(url: offlineURL, fallbackDuration: resolvedTrackDuration, initialSeekSeconds: initialSeekSeconds)
                    return
                }

                if let tempURL = OfflineCacheManager.shared.tempPlaybackURL(for: track.id) {
                    if Task.isCancelled { return }
                    self.currentLocalAudioURL = tempURL
                    self.activeStreamBadge = "AAC"
                    self.consecutiveSkippedTracks = 0
                    self.startLocalFilePlayback(url: tempURL, fallbackDuration: resolvedTrackDuration, initialSeekSeconds: initialSeekSeconds)
                    return
                }

                // 2. Резолвим лучший совместимый поток (включая поиск открытой hls/progressive версии на SoundCloud)
                let resolved = try await SoundCloudAPI.shared.resolveBestStream(
                    for: track,
                    quality: ThemeManager.shared.qualityPreference
                )
                if Task.isCancelled { return }
                self.activeStreamBadge = resolved.qualityBadge
                self.consecutiveSkippedTracks = 0

                // 3. Если включён EQ / Preamp / Crossfade / кастомная скорость — быстро скачиваем параллельно и запускаем на AVAudioEngine
                if self.needsDSPEngineImmediately {
                    do {
                        let localURL = try await OfflineCacheManager.shared.prepareLocalFileForPlayback(
                            track: track,
                            resolved: resolved
                        )
                        if Task.isCancelled { return }
                        self.currentLocalAudioURL = localURL
                        self.startLocalFilePlayback(url: localURL, fallbackDuration: resolvedTrackDuration, initialSeekSeconds: initialSeekSeconds)
                        return
                    } catch {
                        if Task.isCancelled { return }
                        // Fallback на AVPlayer если локальная буферизация не удалась
                    }
                }

                // 4. Мгновенный стрим через AVPlayer (с прокси если активен) + фоновая подгрузка для автокэша и мгновенного включения EQ
                let asset: AVURLAsset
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

                if Task.isCancelled { return }
                self.prepareAndPlayAVPlayer(asset: asset, fallbackDuration: resolvedTrackDuration, initialSeekSeconds: initialSeekSeconds)

                // Фоновая буферизация для автокэша и бесшовного переключения на EQ
                self.backgroundCacheTask = Task { [weak self] in
                    guard let self else { return }
                    if let localURL = try? await OfflineCacheManager.shared.prepareLocalFileForPlayback(
                        track: track,
                        resolved: resolved
                    ) {
                        if Task.isCancelled { return }
                        await MainActor.run {
                            guard self.currentTrack?.id == track.id else { return }
                            self.currentLocalAudioURL = localURL
                            if self.needsDSPEngineImmediately && !self.isUsingDSPEngine && !self.isUsingYouTubeEmbed {
                                self.handoffAVPlayerToDSPEngine(
                                    localURL: localURL,
                                    atSeconds: self.currentTime,
                                    shouldPlay: self.isPlaying
                                )
                            }
                        }
                    }
                }
            } catch {
                if Task.isCancelled { return }

                // 5. Автоматический запуск резервного плеера YouTube IFrame API (WKWebView) для официальных релизов / Topic
                if let scErr = error as? SoundCloudAPIError, scErr.isSkippableTrackError {
                    let started = await self.attemptYouTubeEmbedFallback(for: track, initialSeekSeconds: initialSeekSeconds)
                    if started || Task.isCancelled || self.currentTrack?.id != track.id {
                        return
                    }
                }

                self.handleLoadFailure(error: error)
            }
        }
    }

    private func attemptYouTubeEmbedFallback(for track: SCTrack, initialSeekSeconds: TimeInterval) async -> Bool {
        let ytVideoIDs = await YouTubeEmbedPlayer.shared.searchOfficialAudioVideoIDs(for: track)
        guard !Task.isCancelled, currentTrack?.id == track.id, !ytVideoIDs.isEmpty else {
            return false
        }
        avPlayer.pause()
        avPlayer.replaceCurrentItem(with: nil)
        deckA.stop()
        deckB.stop()

        isUsingYouTubeEmbed = true
        isUsingDSPEngine = false
        activeSourceSelectionID = "yt_\(ytVideoIDs[0])"
        activeStreamBadge = "YT Official"
        playbackError = nil
        isBuffering = true
        isPlaying = true
        consecutiveSkippedTracks = 0
        showToast("Источник: YT Official", icon: "play.rectangle.fill")
        YouTubeEmbedPlayer.shared.playCandidates(
            ytVideoIDs,
            startSeconds: initialSeekSeconds,
            playbackRate: speedPreset.rawValue
        )
        updateNowPlayingInfo()
        return true
    }

    // MARK: - Поиск Топ-5 источников звука и ручное переключение («Выбрать источник звука»)

    func fetchTopAudioSources(for track: SCTrack) async -> [AudioSourceOption] {
        async let scTracksTask = SoundCloudAPI.shared.findCompatibleSoundCloudCandidates(for: track)
        async let ytOptionsTask = YouTubeEmbedPlayer.shared.searchRankedAudioOptions(for: track)

        let scTracks = await scTracksTask
        let ytOptions = await ytOptionsTask

        var combined: [AudioSourceOption] = []
        for sc in scTracks {
            combined.append(
                AudioSourceOption(
                    id: "sc_\(sc.id)",
                    title: sc.displayTitle,
                    channelName: sc.artistName,
                    sourceLabel: "SoundCloud",
                    durationSeconds: sc.realTrackDurationSeconds > 0 ? sc.realTrackDurationSeconds : sc.durationSeconds,
                    score: sc.id == track.id ? 140 : 110,
                    kind: .soundCloud(sc)
                )
            )
        }
        combined.append(contentsOf: ytOptions)

        return Array(
            combined
                .sorted { $0.score > $1.score }
                .prefix(5)
        )
    }

    func isAudioSourceActive(_ option: AudioSourceOption, for track: SCTrack) -> Bool {
        guard currentTrack?.id == track.id else { return false }
        if let activeID = activeSourceSelectionID {
            return activeID == option.id
        }
        switch option.kind {
        case .youTube(let vid):
            return isUsingYouTubeEmbed && YouTubeEmbedPlayer.shared.activeVideoID == vid
        case .soundCloud(let sc):
            return !isUsingYouTubeEmbed && sc.id == track.id
        }
    }

    func selectManualAudioSource(_ option: AudioSourceOption, for track: SCTrack) {
        if currentTrack?.id != track.id {
            if let idx = queue.firstIndex(where: { $0.id == track.id }) {
                currentIndex = idx
            } else {
                queue = [track]
                originalUnshuffledQueue = [track]
                currentIndex = 0
            }
            currentTrack = track
            loadArtworkAndPalette(for: track)
        }

        loadTrackTask?.cancel()
        backgroundCacheTask?.cancel()
        cancelCrossfade()
        resourceLoaderDelegate.cancelAll()
        stopAllPlaybackEngines()

        activeSourceSelectionID = option.id
        playbackError = nil
        hasLoadedCurrentTrackStream = true
        currentTime = 0
        pendingSeekTime = nil
        seekLockUntil = .distantPast
        if option.durationSeconds > 1 {
            duration = option.durationSeconds
        }

        switch option.kind {
        case .youTube(let videoID):
            isUsingYouTubeEmbed = true
            isUsingDSPEngine = false
            activeStreamBadge = "YT Official"
            isBuffering = true
            isPlaying = true
            showToast("Источник: \(option.channelName)", icon: "play.rectangle.fill")
            YouTubeEmbedPlayer.shared.playCandidates([videoID], startSeconds: 0, playbackRate: speedPreset.rawValue)
            updateNowPlayingInfo()

        case .soundCloud(let scCandidate):
            isUsingYouTubeEmbed = false
            isBuffering = true
            let expectedTrackID = track.id
            let fallbackDur = duration
            loadTrackTask = Task { [weak self] in
                guard let self else { return }
                do {
                    let resolved = try await SoundCloudAPI.shared.resolveBestStream(
                        for: scCandidate,
                        quality: ThemeManager.shared.qualityPreference,
                        allowAlternateSearch: false
                    )
                    guard !Task.isCancelled, self.currentTrack?.id == expectedTrackID else { return }
                    self.activeStreamBadge = scCandidate.id == track.id ? resolved.qualityBadge : "SC HLS"
                    self.showToast("Источник: SoundCloud (\(scCandidate.artistName))", icon: "cloud.fill")
                    if self.needsDSPEngineImmediately,
                       let localURL = try? await OfflineCacheManager.shared.prepareLocalFileForPlayback(track: scCandidate, resolved: resolved) {
                        guard !Task.isCancelled, self.currentTrack?.id == expectedTrackID else { return }
                        self.currentLocalAudioURL = localURL
                        self.startLocalFilePlayback(url: localURL, fallbackDuration: fallbackDur, initialSeekSeconds: 0)
                    } else {
                        let asset = AVURLAsset(url: resolved.url)
                        self.prepareAndPlayAVPlayer(asset: asset, fallbackDuration: fallbackDur, initialSeekSeconds: 0)
                    }
                } catch {
                    if !Task.isCancelled {
                        self.handleLoadFailure(error: error)
                    }
                }
            }
        }
    }

    // MARK: - Демо-наполнение состояния для автоматического снятия скриншотов в iOS Simulator

    func applyDemoScreenshotState(tracks: [SCTrack], activeTrack: SCTrack, artwork: UIImage?, palette: ExtractedPalette) {
        stopAllPlaybackEngines()
        queue = tracks
        originalUnshuffledQueue = tracks
        currentIndex = tracks.firstIndex(where: { $0.id == activeTrack.id }) ?? 0
        currentTrack = activeTrack
        currentArtworkImage = artwork
        currentPalette = palette
        duration = activeTrack.realTrackDurationSeconds > 0 ? activeTrack.realTrackDurationSeconds : 196
        currentTime = 52
        isBuffering = false
        isPlaying = true
        activeStreamBadge = "AAC 256 Go+"
        playbackError = nil
        hasLoadedCurrentTrackStream = false
        restoredSeekOffset = 52
    }

    private func handleLoadFailure(error: Error) {
        isBuffering = false
        isPlaying = false
        playbackError = error.localizedDescription

        let isSkippable: Bool
        if let scErr = error as? SoundCloudAPIError {
            isSkippable = scErr.isSkippableTrackError
        } else {
            isSkippable = false
        }

        if isSkippable,
           queue.count > 1,
           consecutiveSkippedTracks < min(queue.count - 1, 12),
           (currentIndex + 1 < queue.count || repeatMode == .all) {
            consecutiveSkippedTracks += 1
            showToast("Трек недоступен — пропуск…")
            loadTrackTask = Task { [weak self] in
                // Быстрый автопропуск за 0.3 секунды без зависаний
                try? await Task.sleep(nanoseconds: 300_000_000)
                if !Task.isCancelled {
                    await MainActor.run {
                        self?.playNextTrack(autoTriggered: false)
                    }
                }
            }
        } else {
            consecutiveSkippedTracks = 0
        }
    }

    private func stopAllPlaybackEngines() {
        scheduleGeneration += 1
        if isUsingYouTubeEmbed {
            isUsingYouTubeEmbed = false
            YouTubeEmbedPlayer.shared.stop()
        } else {
            YouTubeEmbedPlayer.shared.stop()
        }
        deckA.stop()
        deckB.stop()
        activeAudioFile = nil
        avPlayer.pause()
        avPlayer.replaceCurrentItem(with: nil)
        itemStatusCancellable = nil
        if let token = itemEndObserver {
            NotificationCenter.default.removeObserver(token)
            itemEndObserver = nil
        }
    }

    // MARK: - Воспроизведение через AVAudioEngine (6-band EQ, Preamp +12dB, TimePitch, Crossfade)

    private func startLocalFilePlayback(url: URL, fallbackDuration: TimeInterval, initialSeekSeconds: TimeInterval = 0) {
        let expectedTrackID = currentTrack?.id
        Task { [weak self] in
            // Открываем AVAudioFile строго вне MainActor, чтобы не блокировать 120Hz анимацию открытия плеера
            let openedFile: AVAudioFile? = await Task.detached(priority: .userInitiated) {
                try? AVAudioFile(forReading: url)
            }.value

            guard let self, self.currentTrack?.id == expectedTrackID else { return }

            if let file = openedFile {
                self.isUsingDSPEngine = true
                let fileDuration = Double(file.length) / max(1.0, file.processingFormat.sampleRate)
                self.duration = (fileDuration.isFinite && fileDuration > 0) ? fileDuration : max(1, fallbackDuration)
                self.isBuffering = false

                let startAt = min(max(0, initialSeekSeconds), max(0, self.duration - 0.5))
                self.startFileOnActiveDeck(file: file, fromSeconds: startAt, shouldPlay: true)
                self.isPlaying = true
                self.updateNowPlayingInfo()
            } else {
                // Если AVAudioFile не смог открыть (например, OGG Opus), запускаем через AVPlayer
                let asset = AVURLAsset(url: url)
                self.prepareAndPlayAVPlayer(asset: asset, fallbackDuration: fallbackDuration, initialSeekSeconds: initialSeekSeconds)
            }
        }
    }

    private func startFileOnActiveDeck(file: AVAudioFile, fromSeconds: TimeInterval, shouldPlay: Bool) {
        guard ensureEngineRunning() else { return }

        scheduleGeneration += 1
        let expectedGen = scheduleGeneration

        let deck = activeDeck
        let other = inactiveDeck
        other.stop()
        deck.stop()

        // Сброс громкости дек (без нормализации — 1.0)
        deck.volume = 1.0
        other.volume = 0.0
        activeAudioFile = file

        let sampleRate = max(1.0, file.processingFormat.sampleRate)
        let rawStart = AVAudioFramePosition(max(0, fromSeconds) * sampleRate)
        let startFrame = min(max(0, rawStart), max(0, file.length - 1))
        let remainingFrames = AVAudioFrameCount(max(0, file.length - startFrame))
        segmentStartFrame = startFrame

        guard remainingFrames > 0 else {
            playNextTrack(autoTriggered: true)
            return
        }

        // Переподключаем формат деки только если формат файла отличается, и гарантируем запуск engine после переподключения
        let pitchNode = activePitchNode
        if deck.outputFormat(forBus: 0) != file.processingFormat {
            audioEngine.disconnectNodeInput(pitchNode)
            audioEngine.connect(deck, to: pitchNode, format: file.processingFormat)
        }
        guard ensureEngineRunning() else { return }
        applySpeedAndPitchSettings()
        applyEQSettings()

        deck.scheduleSegment(
            file,
            startingFrame: startFrame,
            frameCount: remainingFrames,
            at: nil,
            completionCallbackType: .dataPlayedBack
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self,
                      self.isUsingDSPEngine,
                      self.scheduleGeneration == expectedGen,
                      !self.isCrossfading else { return }
                self.playNextTrack(autoTriggered: true)
            }
        }

        if shouldPlay {
            deck.play()
        }
    }

    // MARK: - Кроссфейд между треками (2 / 4 / 6 сек)

    private func checkAndTriggerCrossfadeIfNeeded() {
        let fadeSec = crossfadeDuration.rawValue
        guard fadeSec > 0,
              !isUsingYouTubeEmbed,
              isPlaying,
              !isCrossfading,
              !isScrubbing,
              sleepTimerOption != .endOfTrack,
              repeatMode != .one,
              duration > fadeSec + 3 else { return }

        let remaining = duration - currentTime
        guard remaining > 0.2, remaining <= fadeSec else { return }

        // Определяем индекс следующего трека
        let nextIdx: Int?
        if currentIndex + 1 < queue.count {
            nextIdx = currentIndex + 1
        } else if repeatMode == .all && !queue.isEmpty {
            nextIdx = 0
        } else {
            nextIdx = nil
        }

        guard let nextIndex = nextIdx else { return }
        let nextTrack = queue[nextIndex]
        guard !nextTrack.isBlockedInRegion, !nextTrack.isPreviewOnly else { return }

        isCrossfading = true

        crossfadeTask = Task { [weak self] in
            guard let self else { return }

            // Получаем локальный файл следующего трека для настоящего двухдекового кроссфейда
            var nextLocalURL = OfflineCacheManager.shared.localAudioURL(for: nextTrack.id)
                ?? OfflineCacheManager.shared.tempPlaybackURL(for: nextTrack.id)

            if nextLocalURL == nil,
               let resolved = try? await SoundCloudAPI.shared.resolveBestStream(
                for: nextTrack,
                quality: ThemeManager.shared.qualityPreference
               ) {
                nextLocalURL = try? await OfflineCacheManager.shared.prepareLocalFileForPlayback(
                    track: nextTrack,
                    resolved: resolved
                )
            }

            if Task.isCancelled {
                await MainActor.run { self.isCrossfading = false }
                return
            }

            guard self.isUsingDSPEngine,
                  let localURL = nextLocalURL,
                  let nextFile = try? AVAudioFile(forReading: localURL) else {
                // Фолбэк: плавный fade-out на AVPlayer
                await self.performSimpleFadeOutAndAdvance(seconds: min(fadeSec, max(0.5, self.duration - self.currentTime)))
                return
            }

            await self.performDualDeckCrossfade(
                nextIndex: nextIndex,
                nextTrack: nextTrack,
                nextFile: nextFile,
                nextLocalURL: localURL,
                fadeDuration: min(fadeSec, max(0.8, self.duration - self.currentTime))
            )
        }
    }

    private func performDualDeckCrossfade(
        nextIndex: Int,
        nextTrack: SCTrack,
        nextFile: AVAudioFile,
        nextLocalURL: URL,
        fadeDuration: Double
    ) async {
        guard ensureEngineRunning() else {
            isCrossfading = false
            return
        }

        let outgoingDeck = activeDeck
        let incomingDeckIndex = (activeDeckIndex == 0) ? 1 : 0
        let incomingDeck = (incomingDeckIndex == 0) ? deckA : deckB
        let incomingPitch = (incomingDeckIndex == 0) ? pitchA : pitchB

        scheduleGeneration += 1
        let expectedGen = scheduleGeneration

        incomingDeck.stop()
        incomingDeck.volume = 0.0
        if incomingDeck.outputFormat(forBus: 0) != nextFile.processingFormat {
            audioEngine.disconnectNodeInput(incomingPitch)
            audioEngine.connect(incomingDeck, to: incomingPitch, format: nextFile.processingFormat)
        }
        guard ensureEngineRunning() else {
            isCrossfading = false
            return
        }
        applySpeedAndPitchSettings()

        let frameCount = AVAudioFrameCount(max(0, nextFile.length))
        incomingDeck.scheduleSegment(
            nextFile,
            startingFrame: 0,
            frameCount: frameCount,
            at: nil,
            completionCallbackType: .dataPlayedBack
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self,
                      self.isUsingDSPEngine,
                      self.scheduleGeneration == expectedGen,
                      !self.isCrossfading else { return }
                self.playNextTrack(autoTriggered: true)
            }
        }
        incomingDeck.play()

        // Переключаем UI и метаданные на входящий трек
        activeDeckIndex = incomingDeckIndex
        activeAudioFile = nextFile
        segmentStartFrame = 0
        currentIndex = nextIndex
        currentTrack = nextTrack
        currentLocalAudioURL = nextLocalURL
        currentTime = 0
        let fileDur = Double(nextFile.length) / max(1.0, nextFile.processingFormat.sampleRate)
        duration = fileDur > 0 ? fileDur : max(1, nextTrack.durationSeconds)
        loadArtworkAndPalette(for: nextTrack)
        updateNowPlayingInfo()
        replenishInfiniteRadioIfNeeded()

        let steps = max(12, Int(fadeDuration * 20))
        let stepNs = UInt64((fadeDuration / Double(steps)) * 1_000_000_000)

        for step in 1...steps {
            if Task.isCancelled { break }
            let progress = Float(step) / Float(steps)
            // Equal-power crossfade кривая (без провала громкости посередине!)
            outgoingDeck.volume = cos(progress * .pi * 0.5)
            incomingDeck.volume = sin(progress * .pi * 0.5)
            try? await Task.sleep(nanoseconds: stepNs)
        }

        outgoingDeck.stop()
        outgoingDeck.volume = 0.0
        incomingDeck.volume = 1.0
        isCrossfading = false
    }

    private func performSimpleFadeOutAndAdvance(seconds: Double) async {
        let steps = max(8, Int(seconds * 15))
        let stepNs = UInt64((seconds / Double(steps)) * 1_000_000_000)
        for step in 1...steps {
            if Task.isCancelled {
                avPlayer.volume = masterFadeMultiplier
                isCrossfading = false
                return
            }
            let level = Float(max(0, 1.0 - Double(step) / Double(steps))) * masterFadeMultiplier
            avPlayer.volume = level
            try? await Task.sleep(nanoseconds: stepNs)
        }
        avPlayer.volume = masterFadeMultiplier
        isCrossfading = false
        playNextTrack(autoTriggered: true)
    }

    private func cancelCrossfade() {
        crossfadeTask?.cancel()
        crossfadeTask = nil
        isCrossfading = false
        deckA.volume = activeDeckIndex == 0 ? 1.0 : 0.0
        deckB.volume = activeDeckIndex == 1 ? 1.0 : 0.0
        avPlayer.volume = masterFadeMultiplier
    }

    // MARK: - Fallback AVPlayer

    private func prepareAndPlayAVPlayer(asset: AVURLAsset, fallbackDuration: TimeInterval, initialSeekSeconds: TimeInterval = 0) {
        isUsingDSPEngine = false
        bufferingWatchdogTask?.cancel()
        bufferingWatchdogTask = nil
        if let token = itemEndObserver {
            NotificationCenter.default.removeObserver(token)
            itemEndObserver = nil
        }

        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 12
        item.audioTimePitchAlgorithm = pitchShiftsWithSpeed ? .varispeed : .timeDomain

        itemStatusCancellable = item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self, !self.isUsingDSPEngine else { return }
                switch status {
                case .readyToPlay:
                    self.bufferingWatchdogTask?.cancel()
                    self.bufferingWatchdogTask = nil
                    self.isBuffering = false
                    let itemSeconds = item.duration.seconds
                    if itemSeconds.isFinite && itemSeconds > 0 {
                        self.duration = itemSeconds
                    } else if fallbackDuration > 0 {
                        self.duration = fallbackDuration
                    }
                    if initialSeekSeconds > 0.5 && initialSeekSeconds < self.duration - 0.5 {
                        let cmTime = CMTime(seconds: initialSeekSeconds, preferredTimescale: 600)
                        self.avPlayer.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                            Task { @MainActor in self?.updateNowPlayingInfo() }
                        }
                    }
                    self.updateNowPlayingInfo()
                case .failed:
                    self.bufferingWatchdogTask?.cancel()
                    self.bufferingWatchdogTask = nil
                    if let failedTrack = self.currentTrack {
                        Task { [weak self] in
                            guard let self else { return }
                            let started = await self.attemptYouTubeEmbedFallback(for: failedTrack, initialSeekSeconds: initialSeekSeconds)
                            if !started && self.currentTrack?.id == failedTrack.id {
                                self.handleLoadFailure(error: SoundCloudAPIError.streamNotFound404)
                            }
                        }
                    } else {
                        self.handleLoadFailure(error: SoundCloudAPIError.streamNotFound404)
                    }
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
                guard let self, !self.isUsingDSPEngine else { return }
                self.playNextTrack(autoTriggered: true)
            }
        }

        idleAudioDeactivateTask?.cancel()
        idleAudioDeactivateTask = nil
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)
        avPlayer.volume = masterFadeMultiplier
        avPlayer.automaticallyWaitsToMinimizeStalling = true
        avPlayer.replaceCurrentItem(with: item)
        avPlayer.playImmediately(atRate: Float(speedPreset.rawValue))
        isPlaying = true
        updateNowPlayingInfo()

        // Watchdog буферизации: если поток завис на 10с и не перешёл в readyToPlay — плавный fallback на YT Official
        let expectedTrack = currentTrack
        bufferingWatchdogTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled, let self else { return }
            guard !self.isUsingDSPEngine,
                  !self.isUsingYouTubeEmbed,
                  self.isBuffering,
                  item.status != .readyToPlay,
                  let track = expectedTrack,
                  self.currentTrack?.id == track.id else { return }
            self.showToast("Поток завис — переключаю на резерв…", icon: "arrow.triangle.2.circlepath")
            let started = await self.attemptYouTubeEmbedFallback(for: track, initialSeekSeconds: initialSeekSeconds)
            if !started && self.currentTrack?.id == track.id {
                self.handleLoadFailure(error: SoundCloudAPIError.streamNotFound404)
            }
        }
    }

    // MARK: - Обложка и динамическая палитра

    private func loadArtworkAndPalette(for track: SCTrack) {
        let cacheKey = track.highResArtworkURL?.absoluteString ?? "track_\(track.id)"

        // Мгновенный RAM-хит без ожидания и без фриза на кадре 0
        if let syncImg = ArtworkMemoryCache.shared.cachedImageSync(url: track.highResArtworkURL) {
            self.currentArtworkImage = syncImg
        }
        if let cachedPalette = ColorExtractor.cachedPalette(for: cacheKey) {
            withAnimation(.easeInOut(duration: 0.45)) {
                self.currentPalette = cachedPalette
            }
        }

        Task { [weak self] in
            guard let self else { return }
            let img = await ArtworkMemoryCache.shared.loadImage(url: track.highResArtworkURL, trackId: track.id)
            guard self.currentTrack?.id == track.id else { return }
            self.currentArtworkImage = img
            if let img {
                // Расчёт доминантных цветов строго в фоне (Task.detached)
                let extracted = await ColorExtractor.extractPaletteAsync(from: img, cacheKey: cacheKey)
                guard self.currentTrack?.id == track.id else { return }
                withAnimation(.easeInOut(duration: 0.45)) {
                    self.currentPalette = extracted
                }
            } else {
                withAnimation(.easeInOut(duration: 0.45)) {
                    self.currentPalette = .fallback
                }
            }
            self.updateNowPlayingInfo()
        }
    }

    // MARK: - AVAudioSession, Output Route, Lock Screen

    private func configureAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            // Регистрируем политику .longFormAudio (правильная привязка Dynamic Island / Now Playing) и НЕ активируем сессию до реального старта звука
            try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
        } catch {
            // Игнорируем на симуляторе без аудиоустройства
        }
    }

    func refreshOutputRouteName() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        guard let primary = outputs.first else {
            currentOutputRouteName = "iPhone"
            return
        }
        switch primary.portType {
        case .builtInSpeaker, .builtInReceiver:
            currentOutputRouteName = "iPhone"
        default:
            let name = primary.portName.trimmingCharacters(in: .whitespacesAndNewlines)
            currentOutputRouteName = name.isEmpty ? "iPhone" : name
        }
    }

    private var lastStatsTrackedTrackID: Int? = nil
    private var lastStatsObservedTime: Double = 0

    private func applyObservedPlaybackTime(_ secs: Double) {
        guard secs.isFinite && secs >= 0 else { return }

        // Защита от отскока (Snap-Back): игнорируем старые тики буфера, пока позиция не сойдётся в ±0.6с от цели или не выйдет таймаут
        if let pending = pendingSeekTime {
            if abs(secs - pending) <= 0.6 {
                pendingSeekTime = nil
                seekLockUntil = .distantPast
                currentTime = secs
                lastStatsObservedTime = secs
            } else if Date() >= seekLockUntil {
                pendingSeekTime = nil
                seekLockUntil = .distantPast
                currentTime = secs
                lastStatsObservedTime = secs
            } else {
                // Держим целевое время жёстко в UI
                currentTime = pending
                return
            }
        } else {
            if isPlaying, !RemoteConnectManager.shared.isControllingRemote, let track = currentTrack {
                if lastStatsTrackedTrackID != track.id {
                    lastStatsTrackedTrackID = track.id
                    lastStatsObservedTime = secs
                } else {
                    let delta = secs - lastStatsObservedTime
                    lastStatsObservedTime = secs
                    if delta > 0.05 && delta < 3.0 {
                        ListeningStatsManager.shared.recordPlaybackDelta(track: track, deltaSeconds: delta)
                    }
                }
            }
            currentTime = secs
        }

        checkEndOfTrackSleepFade()
        checkAndTriggerCrossfadeIfNeeded()
    }

    private func attachPeriodicTimeObservers() {
        let interval = CMTime(seconds: 0.2, preferredTimescale: 600)
        avPlayerTimeObserver = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor in
                guard let self, !self.isUsingDSPEngine, !self.isScrubbing else { return }
                self.applyObservedPlaybackTime(time.seconds)
            }
        }

        dspTimer = Timer.scheduledTimer(withTimeInterval: 0.18, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self,
                      self.isUsingDSPEngine,
                      self.isPlaying,
                      !self.isScrubbing,
                      let file = self.activeAudioFile else { return }

                if let nodeTime = self.activeDeck.lastRenderTime,
                   let playerTime = self.activeDeck.playerTime(forNodeTime: nodeTime) {
                    let sampleRate = max(1.0, file.processingFormat.sampleRate)
                    let currentFrame = self.segmentStartFrame + playerTime.sampleTime
                    let secs = max(0, min(self.duration, Double(currentFrame) / sampleRate))
                    self.applyObservedPlaybackTime(secs)
                }
            }
        }
    }

    private func checkEndOfTrackSleepFade() {
        guard sleepTimerOption == .endOfTrack,
              sleepFadeTask == nil,
              duration > 6 else { return }
        let remaining = duration - currentTime
        if remaining > 0 && remaining <= 5.0 {
            beginSleepFadeOut(durationSeconds: remaining)
        }
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }

        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }

        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }

        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.playNextTrack() }
            return .success
        }

        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.playPreviousTrack() }
            return .success
        }

        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let targetTime = posEvent.positionTime
            Task { @MainActor in self?.seek(to: targetTime) }
            return .success
        }
    }

    // MARK: - Безопасная переконфигурация AVAudioEngine (AirPlay / uxplay-windows / Bluetooth / Interruptions)

    private func reconfigureAndRestartDSPEngine(resumeAt seconds: TimeInterval, shouldPlay: Bool) {
        guard isEngineConfigured else { return }

        scheduleGeneration += 1
        deckA.stop()
        deckB.stop()
        if audioEngine.isRunning {
            audioEngine.stop()
        }

        // Пересобираем граф подключений под новый аппаратный формат/частоту дискретизации (44.1 / 48 кГц)
        audioEngine.disconnectNodeInput(pitchA)
        audioEngine.disconnectNodeInput(pitchB)
        audioEngine.disconnectNodeInput(crossfadeMixer)
        audioEngine.disconnectNodeInput(eqUnit)
        audioEngine.disconnectNodeInput(audioEngine.mainMixerNode)

        let activeFormat = activeAudioFile?.processingFormat
        let formatA = (activeDeckIndex == 0) ? activeFormat : nil
        let formatB = (activeDeckIndex == 1) ? activeFormat : nil

        audioEngine.connect(deckA, to: pitchA, format: formatA)
        audioEngine.connect(pitchA, to: crossfadeMixer, format: nil)
        audioEngine.connect(deckB, to: pitchB, format: formatB)
        audioEngine.connect(pitchB, to: crossfadeMixer, format: nil)
        audioEngine.connect(crossfadeMixer, to: eqUnit, format: nil)
        audioEngine.connect(eqUnit, to: audioEngine.mainMixerNode, format: nil)

        audioEngine.mainMixerNode.outputVolume = masterFadeMultiplier
        applyEQSettings()
        applySpeedAndPitchSettings()

        do {
            try AVAudioSession.sharedInstance().setActive(true)
            audioEngine.prepare()
            try audioEngine.start()
        } catch {
            // Если аппаратный выход ещё перестраивается — повторная попытка через 0.35 сек
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard let self, self.isUsingDSPEngine, let file = self.activeAudioFile else { return }
                if !self.audioEngine.isRunning {
                    try? AVAudioSession.sharedInstance().setActive(true)
                    self.audioEngine.prepare()
                    try? self.audioEngine.start()
                }
                if self.audioEngine.isRunning {
                    self.startFileOnActiveDeck(file: file, fromSeconds: seconds, shouldPlay: shouldPlay)
                    self.updateNowPlayingInfo()
                }
            }
            return
        }

        if let file = activeAudioFile {
            pendingSeekTime = seconds
            seekLockUntil = Date().addingTimeInterval(0.9)
            currentTime = seconds
            startFileOnActiveDeck(file: file, fromSeconds: seconds, shouldPlay: shouldPlay)
        }
        updateNowPlayingInfo()
    }

    // MARK: - State Restoration (сохранение и восстановление трека, очереди и таймкода)

    private var playbackStateFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("SCMusicState", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("playback_state.json")
    }

    func savePlaybackState() {
        guard !queue.isEmpty, queue.indices.contains(currentIndex) else { return }

        // Сохраняем окно до 80 треков вокруг текущего, чтобы JSON был лёгким и быстрым
        let maxWindow = 80
        let startIdx = max(0, currentIndex - 15)
        let endIdx = min(queue.count, startIdx + maxWindow)
        let slicedQueue = Array(queue[startIdx..<endIdx])
        let adjustedIndex = currentIndex - startIdx

        let state = SavedPlaybackState(
            queue: slicedQueue,
            currentIndex: adjustedIndex,
            currentTime: pendingSeekTime ?? currentTime,
            duration: duration,
            isShuffleEnabled: isShuffleEnabled,
            repeatModeRaw: repeatMode.rawValue
        )
        let targetURL = playbackStateFileURL
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(state) {
                try? data.write(to: targetURL, options: .atomic)
            }
        }
    }

    private func restorePlaybackState() {
        let targetURL = playbackStateFileURL
        guard let data = try? Data(contentsOf: targetURL),
              let state = try? JSONDecoder().decode(SavedPlaybackState.self, from: data),
              !state.queue.isEmpty,
              state.queue.indices.contains(state.currentIndex) else { return }

        queue = state.queue
        originalUnshuffledQueue = state.queue
        currentIndex = state.currentIndex
        currentTrack = state.queue[state.currentIndex]
        isShuffleEnabled = state.isShuffleEnabled
        repeatMode = RepeatMode(rawValue: state.repeatModeRaw) ?? .off

        let restoredDur = state.duration > 0 ? state.duration : max(1, state.queue[state.currentIndex].durationSeconds)
        duration = restoredDur
        let clampedTime = max(0, min(state.currentTime, max(0, restoredDur - 0.5)))
        currentTime = clampedTime
        restoredSeekOffset = clampedTime
        hasLoadedCurrentTrackStream = false
        isPlaying = false

        if let track = currentTrack {
            loadArtworkAndPalette(for: track)
        }
        updateNowPlayingInfo()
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
                guard let self else { return }
                switch type {
                case .began:
                    self.wasPlayingBeforeInterruption = self.isPlaying
                    self.pause()
                    self.deactivateAudioSessionIfIdle(immediate: true)
                case .ended:
                    let shouldResume: Bool
                    if let optValue = info[AVAudioSessionInterruptionOptionKey] as? UInt {
                        let options = AVAudioSession.InterruptionOptions(rawValue: optValue)
                        shouldResume = options.contains(.shouldResume)
                    } else {
                        shouldResume = false
                    }
                    if shouldResume && self.wasPlayingBeforeInterruption {
                        self.wasPlayingBeforeInterruption = false
                        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
                        try? AVAudioSession.sharedInstance().setActive(true)
                        if self.isUsingDSPEngine && !self.audioEngine.isRunning {
                            self.reconfigureAndRestartDSPEngine(
                                resumeAt: self.pendingSeekTime ?? self.currentTime,
                                shouldPlay: true
                            )
                            self.isPlaying = true
                            self.updateNowPlayingInfo()
                        } else {
                            self.resume()
                        }
                    } else {
                        self.wasPlayingBeforeInterruption = false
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
            let reasonValue = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let reason = reasonValue.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))

            Task { @MainActor in
                guard let self else { return }
                self.refreshOutputRouteName()
                if reason == .oldDeviceUnavailable {
                    self.pause()
                } else if self.isPlaying && self.isUsingDSPEngine && self.activeAudioFile != nil {
                    // Перезапускаем DSP-движок ТОЛЬКО если музыка реально играет — в паузе не перехватываем аудио у Telegram/Камеры!
                    let resumeAt = self.pendingSeekTime ?? self.currentTime
                    if !self.audioEngine.isRunning || reason == .newDeviceAvailable || reason == .routeConfigurationChange || reason == .override {
                        self.reconfigureAndRestartDSPEngine(resumeAt: resumeAt, shouldPlay: true)
                    }
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: audioEngine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.refreshOutputRouteName()
                if self.isPlaying && self.isUsingDSPEngine, self.activeAudioFile != nil {
                    let resumeAt = self.pendingSeekTime ?? self.currentTime
                    self.reconfigureAndRestartDSPEngine(resumeAt: resumeAt, shouldPlay: true)
                }
            }
        }

        // Сохраняем состояние воспроизведения при сворачивании или закрытии приложения
        for name in [
            UIApplication.willResignActiveNotification,
            UIApplication.didEnterBackgroundNotification,
            UIApplication.willTerminateNotification
        ] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.savePlaybackState()
                }
            }
        }
    }

    private func updateNowPlayingInfo() {
        let center = MPNowPlayingInfoCenter.default()
        guard let track = currentTrack else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }

        let effectiveElapsed = pendingSeekTime ?? currentTime
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.displayTitle,
            MPMediaItemPropertyArtist: track.artistName,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: effectiveElapsed,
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

        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
    }
}
