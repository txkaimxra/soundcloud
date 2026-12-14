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
        }
    }

    @Published var pitchShiftsWithSpeed: Bool {
        didSet {
            UserDefaults.standard.set(pitchShiftsWithSpeed, forKey: Keys.pitchShiftsWithSpeed)
            applySpeedAndPitchSettings()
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

    private var isCrossfading: Bool = false
    private var consecutiveSkippedTracks: Int = 0
    private var isScrubbing: Bool = false
    private var masterFadeMultiplier: Float = 1.0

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
        configureRemoteCommands()
        observeAudioNotifications()
        attachPeriodicTimeObservers()
        refreshOutputRouteName()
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
        configureDSPEngine()
        if !audioEngine.isRunning {
            do {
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
        if !isUsingDSPEngine && isPlaying {
            avPlayer.rate = rate
        }
    }

    /// Если пользователь включил EQ или Preamp во время потокового воспроизведения через AVPlayer,
    /// бесшовно переводим текущий трек на AVAudioEngine в той же секунде.
    private func promoteToDSPEngineIfNeeded() {
        guard !isUsingDSPEngine,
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
        if !activeStreamBadge.isEmpty {
            parts.append(activeStreamBadge)
        }
        if let speedBadge = speedPreset.playerBadge {
            parts.append(speedBadge)
        }
        if isEQEnabled || preampGainDB > 0.1 {
            parts.append("EQ")
        }
        return parts.joined(separator: " • ")
    }

    func showToast(_ message: String) {
        toastClearTask?.cancel()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
            statusToastMessage = message
        }
        toastClearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            if !Task.isCancelled {
                await MainActor.run {
                    withAnimation(.easeOut(duration: 0.25)) {
                        self?.statusToastMessage = nil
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
        cancelSleepFadeAndRestoreVolume()
        try? AVAudioSession.sharedInstance().setActive(true)
        applySpeedAndPitchSettings()

        if isUsingDSPEngine {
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
        if isUsingDSPEngine {
            deckA.pause()
            deckB.pause()
        } else {
            avPlayer.pause()
        }
        isPlaying = false
        updateNowPlayingInfo()
    }

    func playNextTrack(autoTriggered: Bool = false) {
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
    }

    func insertNextInQueue(_ track: SCTrack) {
        if queue.isEmpty {
            playTrack(track)
            return
        }
        let targetIndex = min(queue.count, currentIndex + 1)
        queue.insert(track, at: targetIndex)
        originalUnshuffledQueue.append(track)
        showToast("Будет играть следующим")
    }

    func appendToQueue(_ track: SCTrack) {
        if queue.isEmpty {
            playTrack(track)
            return
        }
        queue.append(track)
        originalUnshuffledQueue.append(track)
        showToast("Добавлено в очередь")
    }

    func removeFromQueue(at index: Int) {
        guard queue.indices.contains(index), index != currentIndex else { return }
        queue.remove(at: index)
        if index < currentIndex {
            currentIndex -= 1
        }
    }

    // MARK: - Перемотка, Шаффл, Повтор, Скорость, Таймер сна с плавным затуханием 5 сек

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

        if isUsingDSPEngine, let file = activeAudioFile {
            let wasPlaying = isPlaying
            startFileOnActiveDeck(file: file, fromSeconds: clamped, shouldPlay: wasPlaying)
            updateNowPlayingInfo()
        } else {
            let cmTime = CMTime(seconds: clamped, preferredTimescale: 600)
            avPlayer.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor in
                    self?.updateNowPlayingInfo()
                }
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
        if !isUsingDSPEngine {
            avPlayer.volume = level
        }
    }

    // MARK: - Загрузка трека (Офлайн-кэш -> DSP AVAudioEngine / Мгновенный AVPlayer + автокэш + автопропуск 0.3с)

    private func startLoadingCurrentTrack() {
        guard queue.indices.contains(currentIndex) else { return }
        let track = queue[currentIndex]

        loadTrackTask?.cancel()
        backgroundCacheTask?.cancel()
        cancelCrossfade()
        resourceLoaderDelegate.cancelAll()
        stopAllPlaybackEngines()

        currentTrack = track
        currentLocalAudioURL = nil
        playbackError = nil
        currentTime = 0
        duration = max(1, track.durationSeconds)
        isBuffering = true
        activeStreamBadge = ""

        loadArtworkAndPalette(for: track)
        updateNowPlayingInfo()

        // Быстрая проверка на geo-block / preview-only без лишнего сетевого ожидания (пропуск за 0.3с)
        if track.isBlockedInRegion || (track.isPreviewOnly && queue.count > 1) {
            let err: SoundCloudAPIError = track.isBlockedInRegion ? .trackBlockedInRegion : .previewOnlyTrack
            handleLoadFailure(error: err)
            return
        }

        loadTrackTask = Task { [weak self] in
            guard let self else { return }
            do {
                // 1. Проверяем локальный офлайн-кэш или временный кэш -> мгновенный запуск на AVAudioEngine!
                if let offlineURL = OfflineCacheManager.shared.localAudioURL(for: track.id) {
                    if Task.isCancelled { return }
                    self.currentLocalAudioURL = offlineURL
                    self.activeStreamBadge = "ОФЛАЙН"
                    self.consecutiveSkippedTracks = 0
                    self.startLocalFilePlayback(url: offlineURL, fallbackDuration: track.durationSeconds)
                    return
                }

                if let tempURL = OfflineCacheManager.shared.tempPlaybackURL(for: track.id) {
                    if Task.isCancelled { return }
                    self.currentLocalAudioURL = tempURL
                    self.activeStreamBadge = "AAC"
                    self.consecutiveSkippedTracks = 0
                    self.startLocalFilePlayback(url: tempURL, fallbackDuration: track.durationSeconds)
                    return
                }

                // 2. Резолвим лучший доступный поток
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
                        self.startLocalFilePlayback(url: localURL, fallbackDuration: track.durationSeconds)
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
                self.prepareAndPlayAVPlayer(asset: asset, fallbackDuration: track.durationSeconds)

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
                            if self.needsDSPEngineImmediately && !self.isUsingDSPEngine {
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
                self.handleLoadFailure(error: error)
            }
        }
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

    private func startLocalFilePlayback(url: URL, fallbackDuration: TimeInterval) {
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

                self.startFileOnActiveDeck(file: file, fromSeconds: 0, shouldPlay: true)
                self.isPlaying = true
                self.updateNowPlayingInfo()
            } else {
                // Если AVAudioFile не смог открыть (например, OGG Opus), запускаем через AVPlayer
                let asset = AVURLAsset(url: url)
                self.prepareAndPlayAVPlayer(asset: asset, fallbackDuration: fallbackDuration)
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

    private func prepareAndPlayAVPlayer(asset: AVURLAsset, fallbackDuration: TimeInterval) {
        isUsingDSPEngine = false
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
                    self.isBuffering = false
                    let itemSeconds = item.duration.seconds
                    if itemSeconds.isFinite && itemSeconds > 0 {
                        self.duration = itemSeconds
                    } else if fallbackDuration > 0 {
                        self.duration = fallbackDuration
                    }
                    self.updateNowPlayingInfo()
                case .failed:
                    self.handleLoadFailure(error: SoundCloudAPIError.streamNotFound404)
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

        try? AVAudioSession.sharedInstance().setActive(true)
        avPlayer.volume = masterFadeMultiplier
        avPlayer.automaticallyWaitsToMinimizeStalling = true
        avPlayer.replaceCurrentItem(with: item)
        avPlayer.playImmediately(atRate: Float(speedPreset.rawValue))
        isPlaying = true
        updateNowPlayingInfo()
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
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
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

    private func attachPeriodicTimeObservers() {
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        avPlayerTimeObserver = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor in
                guard let self, !self.isUsingDSPEngine, !self.isScrubbing else { return }
                let secs = time.seconds
                if secs.isFinite && secs >= 0 {
                    self.currentTime = secs
                    self.checkEndOfTrackSleepFade()
                    self.checkAndTriggerCrossfadeIfNeeded()
                }
            }
        }

        dspTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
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
                    self.currentTime = secs
                    self.checkEndOfTrackSleepFade()
                    self.checkAndTriggerCrossfadeIfNeeded()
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
            let reasonValue = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let reason = reasonValue.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))

            Task { @MainActor in
                self?.refreshOutputRouteName()
                if reason == .oldDeviceUnavailable {
                    self?.pause()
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
                if self.isUsingDSPEngine, let file = self.activeAudioFile {
                    let wasPlaying = self.isPlaying
                    let resumeAt = self.currentTime
                    self.startFileOnActiveDeck(file: file, fromSeconds: resumeAt, shouldPlay: wasPlaying)
                }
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
