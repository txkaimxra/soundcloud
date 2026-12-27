import AVFoundation
import Combine
import CryptoKit
import Darwin
import Foundation
import MediaPlayer
import SwiftUI
import UIKit

// MARK: - Модель удалённого ПК (SoundCloud+ Connect)

struct RemotePCDevice: Identifiable, Equatable {
    let id: String // roomKey или deviceID
    var roomKey: String
    var name: String
    var isOnline: Bool
    var lanIPs: [String]
    var lanPort: Int
    var isDirectLANConnected: Bool
    var currentTrack: SCTrack?
    var upcomingTracks: [SCTrack]
    var isPlaying: Bool
    var position: Double
    var duration: Double
    var volume: Double
    var speed: Double
    var pitchShift: Bool
    var shuffle: Bool
    var repeatMode: String
    var liked: Bool
    var qualityBadge: String
    var lastUpdated: Date

    var connectionTypeLabel: String {
        isDirectLANConnected ? "Wi-Fi • Мгновенно" : "Интернет • Облако"
    }
}

// MARK: - Лёгкий кодек MQTT v3.1.1 поверх WebSocket (0 внешних зависимостей)

private enum MQTTWire {
    static func encodeRemainingLength(_ value: Int) -> [UInt8] {
        var x = value
        var out: [UInt8] = []
        repeat {
            var byte = UInt8(x % 128)
            x /= 128
            if x > 0 { byte |= 0x80 }
            out.append(byte)
        } while x > 0
        return out
    }

    static func encodeString(_ str: String) -> [UInt8] {
        let utf8 = Array(str.utf8)
        let len = min(65535, utf8.count)
        return [UInt8((len >> 8) & 0xFF), UInt8(len & 0xFF)] + utf8.prefix(len)
    }

    static func connectPacket(clientID: String, keepAliveSec: UInt16 = 25) -> Data {
        var varHeader: [UInt8] = []
        varHeader += encodeString("MQTT")
        varHeader.append(4)    // Protocol Level 4 = MQTT 3.1.1
        varHeader.append(0x02) // Clean Session
        varHeader.append(UInt8((keepAliveSec >> 8) & 0xFF))
        varHeader.append(UInt8(keepAliveSec & 0xFF))

        let payload = encodeString(clientID)
        let rem = varHeader + payload
        var pkt: [UInt8] = [0x10]
        pkt += encodeRemainingLength(rem.count)
        pkt += rem
        return Data(pkt)
    }

    static func subscribePacket(packetID: UInt16, topics: [String]) -> Data {
        var rem: [UInt8] = [UInt8((packetID >> 8) & 0xFF), UInt8(packetID & 0xFF)]
        for t in topics {
            rem += encodeString(t)
            rem.append(0x00) // QoS 0
        }
        var pkt: [UInt8] = [0x82]
        pkt += encodeRemainingLength(rem.count)
        pkt += rem
        return Data(pkt)
    }

    static func publishPacket(topic: String, payload: Data, retain: Bool = false) -> Data {
        var rem: [UInt8] = []
        rem += encodeString(topic)
        rem += Array(payload)
        let header: UInt8 = retain ? 0x31 : 0x30
        var pkt: [UInt8] = [header]
        pkt += encodeRemainingLength(rem.count)
        pkt += rem
        return Data(pkt)
    }

    static func pingReqPacket() -> Data {
        Data([0xC0, 0x00])
    }

    struct IncomingPublish {
        let topic: String
        let payload: Data
    }

    /// Потоковый парсер MQTT: извлекает все полные пакеты из накопительного буфера, оставляя неполный хвост
    static func drainPackets(from buffer: inout [UInt8]) -> (isConnAck: Bool, publishes: [IncomingPublish]) {
        var offset = 0
        var gotConnAck = false
        var pubs: [IncomingPublish] = []

        while offset < buffer.count {
            let packetStart = offset
            let header = buffer[offset]
            let packetType = header >> 4
            let qos = (header >> 1) & 0x03
            offset += 1

            var multiplier = 1
            var remLen = 0
            var validLen = false
            while offset < buffer.count {
                let encoded = Int(buffer[offset])
                offset += 1
                remLen += (encoded & 127) * multiplier
                if (encoded & 128) == 0 {
                    validLen = true
                    break
                }
                multiplier *= 128
                if multiplier > 128 * 128 * 128 { break }
            }
            if !validLen || offset + remLen > buffer.count {
                // Неполный пакет — ждём следующий WS-фрейм
                offset = packetStart
                break
            }

            let bodyStart = offset
            let bodyEnd = offset + remLen
            offset = bodyEnd

            if packetType == 2 {
                gotConnAck = true
            } else if packetType == 3 {
                if bodyStart + 2 <= bodyEnd {
                    let topicLen = (Int(buffer[bodyStart]) << 8) | Int(buffer[bodyStart + 1])
                    var cursor = bodyStart + 2 + topicLen
                    if cursor <= bodyEnd,
                       let topic = String(bytes: buffer[(bodyStart + 2)..<cursor], encoding: .utf8) {
                        if qos > 0 { cursor += 2 }
                        if cursor <= bodyEnd {
                            let pl = Data(buffer[cursor..<bodyEnd])
                            pubs.append(IncomingPublish(topic: topic, payload: pl))
                        }
                    }
                }
            }
        }
        if offset > 0 {
            buffer.removeFirst(offset)
        }
        // Защита от переполнения буфера при мусоре
        if buffer.count > 262_144 {
            buffer.removeAll(keepingCapacity: false)
        }
        return (gotConnAck, pubs)
    }

    static func parsePackets(_ data: Data) -> (isConnAck: Bool, publishes: [IncomingPublish]) {
        var tmp = Array(data)
        return drainPackets(from: &tmp)
    }
}

// MARK: - Менеджер SoundCloud+ Connect (Wi-Fi LAN <3мс + Облачный Релей LTE/Интернет)

@MainActor
final class RemoteConnectManager: ObservableObject {
    static let shared = RemoteConnectManager()

    @Published private(set) var availableDevices: [RemotePCDevice] = []
    @Published private(set) var isControllingRemote: Bool = false
    @Published private(set) var activeDeviceID: String? = nil
    @Published private(set) var isCloudConnected: Bool = false
    @Published var remoteVolume: Double = 0.85
    @Published var isDraggingRemoteVolume: Bool = false

    @Published var manualPairingCode: String {
        didSet {
            let digits = manualPairingCode.filter(\.isNumber)
            UserDefaults.standard.set(digits, forKey: "sc.connect.pin")
        }
    }

    @Published var manualLANHost: String {
        didSet {
            UserDefaults.standard.set(manualLANHost.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "sc.connect.lanHost")
        }
    }

    private let cloudBrokers = [
        "wss://broker.emqx.io:8084/mqtt",
        "wss://broker-cn.emqx.io:8084/mqtt"
    ]
    private var brokerIndex: Int = 0
    private var cloudWSTask: URLSessionWebSocketTask?
    private var cloudLoopTask: Task<Void, Never>?
    private var cloudPingTask: Task<Void, Never>?

    // Прямой LAN WebSocket (всегда в обход SOCKS5-прокси!)
    private let directLANSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.connectionProxyDictionary = [:]
        cfg.timeoutIntervalForRequest = 4
        return URLSession(configuration: cfg)
    }()
    private var lanWSTask: URLSessionWebSocketTask?
    private var connectedLANKey: String? = nil
    private var lanReceiveTask: Task<Void, Never>?

    private var interpolationTimer: Timer?
    private var lastRemoteVolumeSentAt: Date = .distantPast
    private var volumeLockUntil: Date = .distantPast
    private var pendingRemoteVolume: Double? = nil
    private var playStateLockUntil: Date = .distantPast
    private var expectedRemotePlaying: Bool? = nil
    private var seekLockUntil: Date = .distantPast
    private var pendingRemoteSeek: Double? = nil
    private var cloudUseDirectFirst: Bool = true
    private var lastSubscribedAccountRoom: String? = nil
    private var cancellables = Set<AnyCancellable>()
    private var isStarted: Bool = false

    private init() {
        self.manualPairingCode = UserDefaults.standard.string(forKey: "sc.connect.pin") ?? ""
        self.manualLANHost = UserDefaults.standard.string(forKey: "sc.connect.lanHost") ?? ""

        interpolationTimer = Timer.scheduledTimer(withTimeInterval: 0.22, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tickRemoteProgressInterpolation()
            }
        }
    }

    var activeDevice: RemotePCDevice? {
        guard let id = activeDeviceID else { return nil }
        return availableDevices.first(where: { $0.id == id })
    }

    var hasOnlinePC: Bool {
        availableDevices.contains(where: \.isOnline)
    }

    var activeDeviceDisplayName: String? {
        guard isControllingRemote else { return nil }
        return activeDevice?.name ?? "ПК Windows"
    }

    // MARK: - Криптографические идентификаторы комнат (автоматически по аккаунту + по 6-значному коду)

    static func sha256Prefix(_ input: String, length: Int = 24) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return String(hex.prefix(length))
    }

    private var silentKeepAlivePlayer: AVAudioPlayer?
    private var hwVolumeCancellable: AnyCancellable?
    private var lastObservedSystemVolume: Float = 0.5
    private var recenterIgnoreUntil: Date = .distantPast
    private var hiddenRecenterVolumeView: MPVolumeView?
    private var lastEndPingAt: Date = .distantPast

    static func extractSCUserID(from token: String) -> String? {
        var cleaned = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.lowercased().hasPrefix("oauth ") {
            cleaned = String(cleaned.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        cleaned = cleaned
            .replacingOccurrences(of: "%2D", with: "-")
            .replacingOccurrences(of: "%2d", with: "-")
        let parts = cleaned.split(separator: "-")
        if parts.count >= 3, !parts[2].isEmpty, parts[2].allSatisfy(\.isNumber) {
            return String(parts[2])
        }
        return nil
    }

    var accountRoomKey: String? {
        if let uid = SoundCloudAPI.shared.currentUser?.id, uid > 0 {
            return "acct_" + Self.sha256Prefix("cloudx-uid-v2:\(uid)")
        }
        let tok = SoundCloudAPI.shared.oauthToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tok.isEmpty else { return nil }
        if let uid = Self.extractSCUserID(from: tok) {
            return "acct_" + Self.sha256Prefix("cloudx-uid-v2:\(uid)")
        }
        return "acct_" + Self.sha256Prefix("scplus-connect-v1:\(tok)")
    }

    var pinRoomKey: String? {
        let digits = manualPairingCode.filter(\.isNumber)
        guard digits.count >= 4 else { return nil }
        return "pin_" + Self.sha256Prefix("scplus-pin-v1:\(digits)")
    }

    var subscribedRoomKeys: [String] {
        var rooms: [String] = []
        if let a = accountRoomKey { rooms.append(a) }
        if let p = pinRoomKey, !rooms.contains(p) { rooms.append(p) }
        return rooms
    }

    // MARK: - Жизненный цикл и обнаружение

    func start() {
        if !isStarted {
            isStarted = true
            SoundCloudAPI.shared.$oauthToken
                .dropFirst()
                .removeDuplicates()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.handleAccountIdentityChanged()
                }
                .store(in: &cancellables)

            SoundCloudAPI.shared.$currentUser
                .map { $0?.id }
                .removeDuplicates()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.handleAccountIdentityChanged()
                }
                .store(in: &cancellables)
        }
        lastSubscribedAccountRoom = accountRoomKey
        ensureCloudConnected()
        triggerUDPDiscovery()
        if !manualLANHost.isEmpty {
            probeDirectLAN(ip: manualLANHost, port: 43821, fallbackRoom: pinRoomKey ?? accountRoomKey ?? "lan_direct")
        }
    }

    private func handleAccountIdentityChanged() {
        ListeningStatsManager.shared.switchAccount(userID: SoundCloudAPI.shared.currentUser?.id)
        let newRoom = accountRoomKey
        if newRoom != lastSubscribedAccountRoom {
            lastSubscribedAccountRoom = newRoom
            reconnectCloudRelay()
            triggerUDPDiscovery()
        }
    }

    func refreshDiscovery() {
        ensureCloudConnected()
        triggerUDPDiscovery()
        if isCloudConnected {
            let rooms = subscribedRoomKeys
            Task { @MainActor in
                for r in rooms {
                    await self.publishCloudCommand(room: r, dict: ["type": "cmd", "action": "ping", "phone_name": UIDevice.current.name])
                }
            }
        }
        for dev in availableDevices {
            for ip in dev.lanIPs {
                probeDirectLAN(ip: ip, port: dev.lanPort, fallbackRoom: dev.roomKey)
            }
        }
        if !manualLANHost.isEmpty {
            probeDirectLAN(ip: manualLANHost, port: 43821, fallbackRoom: pinRoomKey ?? accountRoomKey ?? "lan_direct")
        }
    }

    func publishLocalStatsToCloud() {
        guard let acctRoom = accountRoomKey, isCloudConnected, let ws = cloudWSTask,
              let payload = ListeningStatsManager.shared.exportCompactJSON() else { return }
        let topic = "scplus/v1/\(acctRoom)/stats_ios"
        Task {
            try? await ws.send(.data(MQTTWire.publishPacket(topic: topic, payload: payload, retain: true)))
        }
    }

    func applyManualPairing(code: String, lanHost: String) {
        let cleanCode = code.filter(\.isNumber)
        let cleanHost = lanHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let codeChanged = (cleanCode != manualPairingCode)
        manualPairingCode = cleanCode
        manualLANHost = cleanHost
        if codeChanged {
            reconnectCloudRelay()
        }
        if !cleanHost.isEmpty {
            let parts = cleanHost.split(separator: ":")
            let hostOnly = String(parts.first ?? "")
            let port = parts.count > 1 ? (Int(parts[1]) ?? 43821) : 43821
            probeDirectLAN(ip: hostOnly, port: port, fallbackRoom: pinRoomKey ?? accountRoomKey ?? "lan_direct")
        }
        triggerUDPDiscovery()
    }

    // MARK: - 1. Облачный релей (MQTT v3.1.1 over WSS — работает через LTE/5G/Wi-Fi/прокси)

    private func reconnectCloudRelay() {
        cloudPingTask?.cancel()
        cloudLoopTask?.cancel()
        cloudWSTask?.cancel(with: .goingAway, reason: nil)
        cloudWSTask = nil
        isCloudConnected = false
        ensureCloudConnected()
    }

    private func ensureCloudConnected() {
        guard cloudLoopTask == nil || cloudLoopTask?.isCancelled == true else { return }
        cloudLoopTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let rooms = self.subscribedRoomKeys
                if rooms.isEmpty {
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    continue
                }
                let urlStr = self.cloudBrokers[self.brokerIndex % self.cloudBrokers.count]
                guard let url = URL(string: urlStr) else { break }

                // Сначала пробуем напрямую (без лишнего пинга через прокси приложения), при ошибке — через прокси
                let session = self.cloudUseDirectFirst ? self.directLANSession : ProxyURLSessionManager.shared.session
                let ws = session.webSocketTask(with: url, protocols: ["mqtt"])
                self.cloudWSTask = ws
                ws.resume()

                let clientID = "scplus_ios_" + UUID().uuidString.prefix(10)
                do {
                    try await ws.send(.data(MQTTWire.connectPacket(clientID: String(clientID))))
                    let firstMsg = try await ws.receive()
                    guard case .data(let raw) = firstMsg, MQTTWire.parsePackets(raw).isConnAck else {
                        throw URLError(.badServerResponse)
                    }

                    self.isCloudConnected = true
                    var topics = rooms.map { "scplus/v1/\($0)/state" }
                    if let acct = self.accountRoomKey {
                        topics.append("scplus/v1/\(acct)/stats_pc")
                    }
                    try await ws.send(.data(MQTTWire.subscribePacket(packetID: 1, topics: topics)))

                    self.startCloudPingLoop(for: ws)

                    // Запрашиваем моментальный отклик ПК и публикуем свою статистику аккаунта
                    for r in rooms {
                        await self.publishCloudCommand(room: r, dict: ["type": "cmd", "action": "ping", "phone_name": UIDevice.current.name])
                    }
                    self.publishLocalStatsToCloud()

                    var recvBuffer: [UInt8] = []
                    while !Task.isCancelled {
                        let msg = try await ws.receive()
                        switch msg {
                        case .data(let d):
                            recvBuffer.append(contentsOf: d)
                        case .string(let s):
                            recvBuffer.append(contentsOf: s.utf8)
                        @unknown default:
                            break
                        }
                        let parsed = MQTTWire.drainPackets(from: &recvBuffer)
                        for pub in parsed.publishes {
                            if pub.topic.hasSuffix("/stats_pc") {
                                ListeningStatsManager.shared.applyRemoteStatsJSON(pub.payload)
                            } else {
                                self.handleIncomingStatePayload(pub.payload, topic: pub.topic, viaLAN: false)
                            }
                        }
                    }
                } catch {
                    self.isCloudConnected = false
                    self.cloudPingTask?.cancel()
                    ws.cancel(with: .goingAway, reason: nil)
                    if ProxyURLSessionManager.shared.isEnabled {
                        self.cloudUseDirectFirst.toggle()
                    }
                    if self.cloudUseDirectFirst {
                        self.brokerIndex = (self.brokerIndex + 1) % self.cloudBrokers.count
                    }
                    try? await Task.sleep(nanoseconds: 1_800_000_000)
                }
            }
        }
    }

    private func startCloudPingLoop(for ws: URLSessionWebSocketTask) {
        cloudPingTask?.cancel()
        cloudPingTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                if Task.isCancelled { return }
                try? await ws.send(.data(MQTTWire.pingReqPacket()))
            }
        }
    }

    private func publishCloudCommand(room: String, dict: [String: Any]) async {
        guard let ws = cloudWSTask, isCloudConnected,
              let json = try? JSONSerialization.data(withJSONObject: dict) else { return }
        let topic = "scplus/v1/\(room)/cmd"
        try? await ws.send(.data(MQTTWire.publishPacket(topic: topic, payload: json, retain: false)))
    }

    // MARK: - 2. Автообнаружение в домашней Wi-Fi сети (UDP 43820 + прямой LAN WebSocket <3мс)

    private func triggerUDPDiscovery() {
        Task.detached(priority: .utility) {
            let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard fd >= 0 else { return }
            defer { close(fd) }

            var broadcastOn: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &broadcastOn, socklen_t(MemoryLayout<Int32>.size))

            var tv = timeval(tv_sec: 0, tv_usec: 450_000)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = UInt16(43820).bigEndian
            addr.sin_addr.s_addr = INADDR_BROADCAST

            let probe = Array("SCPLUS_DISCOVER".utf8)
            _ = probe.withUnsafeBytes { ptr in
                withUnsafePointer(to: &addr) { aPtr in
                    aPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        sendto(fd, ptr.baseAddress, ptr.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }

            var buf = [UInt8](repeating: 0, count: 2048)
            for _ in 0..<3 {
                var sender = sockaddr_in()
                var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let n = withUnsafeMutablePointer(to: &sender) { sPtr in
                    sPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        recvfrom(fd, &buf, buf.count, 0, sa, &senderLen)
                    }
                }
                if n <= 0 { break }
                if let str = String(bytes: buf[0..<n], encoding: .utf8),
                   str.hasPrefix("SCPLUS_HERE|") {
                    let jsonPart = String(str.dropFirst("SCPLUS_HERE|".count))
                    var senderIPBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    var inAddr = sender.sin_addr
                    inet_ntop(AF_INET, &inAddr, &senderIPBuf, socklen_t(INET_ADDRSTRLEN))
                    let senderIP = String(cString: senderIPBuf)
                    await MainActor.run {
                        RemoteConnectManager.shared.handleUDPDiscoveryJSON(jsonPart, fallbackIP: senderIP)
                    }
                }
            }
        }
    }

    private func handleUDPDiscoveryJSON(_ jsonStr: String, fallbackIP: String) {
        guard let data = jsonStr.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let port = (obj["port"] as? Int) ?? 43821
        let name = (obj["device_name"] as? String) ?? "ПК Windows"
        let rooms = (obj["rooms"] as? [String]) ?? []
        let myRooms = Set(subscribedRoomKeys)
        // Подключаемся по LAN автоматически, если совпадает аккаунт/код или если найден ПК в домашней сети
        let matchedRoom = rooms.first(where: { myRooms.contains($0) }) ?? rooms.first ?? "lan_\(fallbackIP)"

        var ips = (obj["lan_ips"] as? [String]) ?? []
        if !fallbackIP.isEmpty && !ips.contains(fallbackIP) {
            ips.insert(fallbackIP, at: 0)
        }

        if !availableDevices.contains(where: { $0.roomKey == matchedRoom || $0.lanIPs.contains(fallbackIP) }) {
            let dev = RemotePCDevice(
                id: matchedRoom,
                roomKey: matchedRoom,
                name: name,
                isOnline: true,
                lanIPs: ips,
                lanPort: port,
                isDirectLANConnected: false,
                currentTrack: nil,
                upcomingTracks: [],
                isPlaying: false,
                position: 0,
                duration: 0,
                volume: 0.85,
                speed: 1.0,
                pitchShift: true,
                shuffle: false,
                repeatMode: "off",
                liked: false,
                qualityBadge: "",
                lastUpdated: Date()
            )
            availableDevices.append(dev)
        }

        if let ip = ips.first {
            probeDirectLAN(ip: ip, port: port, fallbackRoom: matchedRoom)
        }
    }

    private func probeDirectLAN(ip: String, port: Int, fallbackRoom: String) {
        let key = "\(ip):\(port)"
        if connectedLANKey == key, lanWSTask != nil { return }
        guard let wsURL = URL(string: "ws://\(ip):\(port)/ws") else { return }

        let task = directLANSession.webSocketTask(with: wsURL)
        task.resume()

        Task { [weak self] in
            guard let self else { return }
            do {
                let hello = try JSONSerialization.data(withJSONObject: [
                    "type": "cmd",
                    "action": "ping",
                    "phone_name": UIDevice.current.name
                ])
                if let str = String(data: hello, encoding: .utf8) {
                    try await task.send(.string(str))
                }
                let first = try await task.receive()
                // Успешный рукопожатный ответ по LAN (<3 мс)!
                self.lanReceiveTask?.cancel()
                self.lanWSTask?.cancel(with: .goingAway, reason: nil)
                self.lanWSTask = task
                self.connectedLANKey = key
                self.markLANConnected(key: key, fallbackRoom: fallbackRoom, connected: true)

                self.consumeLANMessage(first, fallbackRoom: fallbackRoom, ip: ip, port: port)

                self.lanReceiveTask = Task { [weak self] in
                    guard let self else { return }
                    while !Task.isCancelled {
                        do {
                            let nextMsg = try await task.receive()
                            self.consumeLANMessage(nextMsg, fallbackRoom: fallbackRoom, ip: ip, port: port)
                        } catch {
                            self.connectedLANKey = nil
                            self.lanWSTask = nil
                            self.markLANConnected(key: key, fallbackRoom: fallbackRoom, connected: false)
                            break
                        }
                    }
                }
            } catch {
                task.cancel(with: .goingAway, reason: nil)
            }
        }
    }

    private func consumeLANMessage(_ msg: URLSessionWebSocketTask.Message, fallbackRoom: String, ip: String, port: Int) {
        switch msg {
        case .string(let s):
            if let d = s.data(using: .utf8) {
                handleIncomingStatePayload(d, topic: "scplus/v1/\(fallbackRoom)/state", viaLAN: true, forcedIP: ip, forcedPort: port)
            }
        case .data(let d):
            handleIncomingStatePayload(d, topic: "scplus/v1/\(fallbackRoom)/state", viaLAN: true, forcedIP: ip, forcedPort: port)
        @unknown default:
            break
        }
    }

    private func markLANConnected(key: String, fallbackRoom: String, connected: Bool) {
        let ipOnly = String(key.split(separator: ":").first ?? "")
        for idx in availableDevices.indices {
            if availableDevices[idx].roomKey == fallbackRoom || availableDevices[idx].lanIPs.contains(ipOnly) {
                availableDevices[idx].isDirectLANConnected = connected
            }
        }
    }

    // MARK: - Разбор входящего состояния ПК и синхронизация с плеером iPhone

    private func handleIncomingStatePayload(
        _ data: Data,
        topic: String,
        viaLAN: Bool,
        forcedIP: String? = nil,
        forcedPort: Int? = nil
    ) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let parts = topic.split(separator: "/")
        let topicRoom = parts.count >= 3 ? String(parts[2]) : "pc_default"
        let roomKey = (obj["room"] as? String) ?? topicRoom

        let msgType = (obj["type"] as? String) ?? "state"
        if msgType == "offline" || (obj["online"] as? Bool) == false {
            if let idx = availableDevices.firstIndex(where: { $0.roomKey == roomKey || $0.id == roomKey }) {
                if !availableDevices[idx].isDirectLANConnected {
                    availableDevices[idx].isOnline = false
                }
            }
            return
        }

        let name = (obj["device_name"] as? String) ?? "ПК Windows"
        var lanIPs = (obj["lan_ips"] as? [String]) ?? []
        if let fIP = forcedIP, !lanIPs.contains(fIP) {
            lanIPs.insert(fIP, at: 0)
        }
        let lanPort = forcedPort ?? (obj["lan_port"] as? Int) ?? 43821

        var decodedTrack: SCTrack? = nil
        if let trackDict = obj["track"] as? [String: Any],
           let trackData = try? JSONSerialization.data(withJSONObject: trackDict) {
            decodedTrack = try? JSONDecoder().decode(SCTrack.self, from: trackData)
        }

        var decodedUpcoming: [SCTrack] = []
        if let upArr = obj["upcoming"] as? [[String: Any]],
           let upData = try? JSONSerialization.data(withJSONObject: upArr) {
            decodedUpcoming = (try? JSONDecoder().decode([SCTrack].self, from: upData)) ?? []
        }

        let isPlaying = (obj["is_playing"] as? Bool) ?? false
        let position = (obj["position"] as? Double) ?? 0
        let duration = (obj["duration"] as? Double) ?? (decodedTrack?.realTrackDurationSeconds ?? 0)
        let volume = (obj["volume"] as? Double) ?? 0.85
        let speed = (obj["speed"] as? Double) ?? 1.0
        let pitchShift = (obj["pitch_shift"] as? Bool) ?? true
        let shuffle = (obj["shuffle"] as? Bool) ?? false
        let repeatMode = (obj["repeat"] as? String) ?? "off"
        let liked = (obj["liked"] as? Bool) ?? false
        let badge = (obj["quality_badge"] as? String) ?? ""

        // Пытаемся объединить устройство, если оно пришло и по LAN, и по Облаку
        let existingIdx = availableDevices.firstIndex(where: {
            $0.roomKey == roomKey || (!lanIPs.isEmpty && !$0.lanIPs.filter { lanIPs.contains($0) }.isEmpty)
        })

        let isLANActive = viaLAN || (existingIdx.map { availableDevices[$0].isDirectLANConnected } ?? false)

        var effectivePlaying = isPlaying
        if let expected = expectedRemotePlaying {
            if isPlaying == expected || Date() >= playStateLockUntil {
                expectedRemotePlaying = nil
                playStateLockUntil = .distantPast
            } else {
                effectivePlaying = expected
            }
        }

        var effectivePos = position
        if let targetSeek = pendingRemoteSeek {
            if Date() < seekLockUntil {
                if abs(position - targetSeek) <= 1.5 {
                    pendingRemoteSeek = nil
                    seekLockUntil = .distantPast
                } else {
                    effectivePos = existingIdx.map { availableDevices[$0].position } ?? targetSeek
                }
            } else {
                pendingRemoteSeek = nil
                seekLockUntil = .distantPast
            }
        }

        let updated = RemotePCDevice(
            id: existingIdx.map { availableDevices[$0].id } ?? roomKey,
            roomKey: roomKey,
            name: name,
            isOnline: true,
            lanIPs: lanIPs,
            lanPort: lanPort,
            isDirectLANConnected: isLANActive,
            currentTrack: decodedTrack,
            upcomingTracks: decodedUpcoming,
            isPlaying: effectivePlaying,
            position: effectivePos,
            duration: duration,
            volume: volume,
            speed: speed,
            pitchShift: pitchShift,
            shuffle: shuffle,
            repeatMode: repeatMode,
            liked: liked,
            qualityBadge: badge,
            lastUpdated: Date()
        )

        if let idx = existingIdx {
            availableDevices[idx] = updated
        } else {
            availableDevices.append(updated)
        }

        // Автоматический апгрейд на локальный Wi-Fi (<3 мс), если телефон и ПК в одной подсети!
        if !viaLAN && lanWSTask == nil {
            for ip in lanIPs.prefix(4) {
                probeDirectLAN(ip: ip, port: lanPort, fallbackRoom: roomKey)
            }
        }

        if let singlesArr = obj["saved_singles"] as? [[String: Any]],
           !singlesArr.isEmpty,
           let singlesData = try? JSONSerialization.data(withJSONObject: singlesArr),
           let decodedSingles = try? JSONDecoder().decode([SCPlaylist].self, from: singlesData) {
            SoundCloudAPI.shared.mergeSyncedSavedSingles(decodedSingles)
        }

        let matchesActive = (activeDeviceID == updated.id || activeDeviceID == updated.roomKey || availableDevices.count == 1)
        if isControllingRemote && matchesActive {
            if activeDeviceID != updated.id {
                activeDeviceID = updated.id
            }
            if !isDraggingRemoteVolume {
                let isLocked = Date() < volumeLockUntil
                if isLocked {
                    if let target = pendingRemoteVolume, abs(volume - target) <= 0.025 {
                        pendingRemoteVolume = nil
                        volumeLockUntil = .distantPast
                    }
                } else {
                    pendingRemoteVolume = nil
                    if abs(remoteVolume - volume) > 0.008 {
                        withAnimation(.interactiveSpring(response: 0.24, dampingFraction: 0.82)) {
                            remoteVolume = volume
                        }
                    }
                }
            }
            AudioPlayerManager.shared.applyMirroredRemoteState(updated)
            syncSilentKeepAlive(isPlaying: updated.isPlaying)
        }
    }

    private func tickRemoteProgressInterpolation() {
        guard isControllingRemote,
              let idx = availableDevices.firstIndex(where: { $0.id == activeDeviceID }),
              availableDevices[idx].isPlaying,
              availableDevices[idx].duration > 0 else { return }

        let step = 0.22 * availableDevices[idx].speed
        let nextPos = min(availableDevices[idx].duration, availableDevices[idx].position + step)
        availableDevices[idx].position = nextPos
        AudioPlayerManager.shared.tickMirroredRemoteTime(nextPos, duration: availableDevices[idx].duration)

        if nextPos >= availableDevices[idx].duration - 0.5,
           Date().timeIntervalSince(lastEndPingAt) > 2.0 {
            lastEndPingAt = Date()
            sendAction("ping")
        }
    }

    // MARK: - Тихий аудио-keepalive (для Dynamic Island / Lock Screen) и перехват физических кнопок громкости iPhone

    private static func makeSilentWavData() -> Data {
        let sampleRate: UInt32 = 8000
        let numSamples: UInt32 = 8000 // 1 секунда идеальной тишины (0x00)
        let dataSize: UInt32 = numSamples * 2
        let chunkSize: UInt32 = 36 + dataSize
        var d = Data()
        d.append(contentsOf: "RIFF".utf8)
        var le = chunkSize.littleEndian
        d.append(Data(bytes: &le, count: 4))
        d.append(contentsOf: "WAVEfmt ".utf8)
        var sub1: UInt32 = 16
        d.append(Data(bytes: &sub1, count: 4))
        var fmt: UInt16 = 1
        d.append(Data(bytes: &fmt, count: 2))
        var ch: UInt16 = 1
        d.append(Data(bytes: &ch, count: 2))
        var sr = sampleRate.littleEndian
        d.append(Data(bytes: &sr, count: 4))
        var byteRate = (sampleRate * 2).littleEndian
        d.append(Data(bytes: &byteRate, count: 4))
        var blockAlign: UInt16 = 2
        d.append(Data(bytes: &blockAlign, count: 2))
        var bps: UInt16 = 16
        d.append(Data(bytes: &bps, count: 2))
        d.append(contentsOf: "data".utf8)
        var ds = dataSize.littleEndian
        d.append(Data(bytes: &ds, count: 4))
        d.append(Data(count: Int(dataSize)))
        return d
    }

    private func startRemoteAudioAndHardwareVolume() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
        try? session.setActive(true)

        if silentKeepAlivePlayer == nil {
            if let player = try? AVAudioPlayer(data: Self.makeSilentWavData()) {
                player.numberOfLoops = -1
                player.volume = 0.01
                player.prepareToPlay()
                silentKeepAlivePlayer = player
            }
        }
        silentKeepAlivePlayer?.play()

        if hiddenRecenterVolumeView == nil {
            let v = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 100, height: 40))
            v.alpha = 0.001
            if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
               let win = scene.windows.first {
                win.addSubview(v)
            }
            hiddenRecenterVolumeView = v
        }

        lastObservedSystemVolume = session.outputVolume
        if lastObservedSystemVolume <= 0.22 || lastObservedSystemVolume >= 0.78 {
            recenterSystemVolumeSlider(to: 0.5)
        }

        hwVolumeCancellable?.cancel()
        hwVolumeCancellable = session.publisher(for: \.outputVolume)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newVol in
                guard let self, self.isControllingRemote else { return }
                if Date() < self.recenterIgnoreUntil {
                    self.lastObservedSystemVolume = newVol
                    return
                }
                let delta = Double(newVol) - Double(self.lastObservedSystemVolume)
                self.lastObservedSystemVolume = newVol
                guard abs(delta) > 0.004 else { return }

                let step = delta > 0 ? max(0.065, delta * 1.15) : min(-0.065, delta * 1.15)
                var nextRemote = min(1.0, max(0.0, self.remoteVolume + step))
                // Гарантируем достижение чистого 0% и 100% физическими кнопками
                if delta < 0 && nextRemote <= 0.045 { nextRemote = 0.0 }
                if delta > 0 && nextRemote >= 0.955 { nextRemote = 1.0 }

                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                self.setRemoteVolume(nextRemote, live: false)

                if newVol <= 0.22 || newVol >= 0.78 {
                    self.recenterSystemVolumeSlider(to: 0.5)
                }
            }
    }

    private func findVolumeSlider(in view: UIView) -> UISlider? {
        if let s = view as? UISlider { return s }
        for sub in view.subviews {
            if let found = findVolumeSlider(in: sub) { return found }
        }
        return nil
    }

    private func recenterSystemVolumeSlider(to target: Float) {
        guard let v = hiddenRecenterVolumeView,
              let slider = findVolumeSlider(in: v) else { return }
        recenterIgnoreUntil = Date().addingTimeInterval(0.36)
        lastObservedSystemVolume = target
        DispatchQueue.main.async {
            slider.setValue(target, animated: false)
            slider.sendActions(for: .touchUpInside)
        }
    }

    private func syncSilentKeepAlive(isPlaying: Bool) {
        guard isControllingRemote else { return }
        if isPlaying {
            if silentKeepAlivePlayer?.isPlaying != true {
                try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
                try? AVAudioSession.sharedInstance().setActive(true)
                silentKeepAlivePlayer?.play()
            }
        } else {
            silentKeepAlivePlayer?.pause()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func stopRemoteAudioAndHardwareVolume() {
        hwVolumeCancellable?.cancel()
        hwVolumeCancellable = nil
        silentKeepAlivePlayer?.stop()
        silentKeepAlivePlayer = nil
        AudioPlayerManager.shared.deactivateAudioSessionIfIdle(immediate: true)
    }

    // MARK: - Переключение звука (Handoff iPhone ↔ ПК) и отправка команд

    func connectToDevice(_ device: RemotePCDevice, handoffCurrentTrack: Bool) {
        let player = AudioPlayerManager.shared
        let localTrack = player.currentTrack
        let localQueue = player.queue
        let localTime = player.currentTime
        let localWasPlaying = player.isPlaying

        activeDeviceID = device.id
        isControllingRemote = true
        remoteVolume = device.volume
        player.pauseLocalAudioForRemoteControl()
        startRemoteAudioAndHardwareVolume()

        if handoffCurrentTrack, let track = localTrack {
            sendPlayTracks(track, queue: localQueue, startPosition: localTime, autoPlay: localWasPlaying || true)
            player.showToast("Переключено на \(device.name)", icon: "laptopcomputer.and.iphone")
        } else if device.currentTrack != nil {
            player.applyMirroredRemoteState(device)
            player.showToast("Управление: \(device.name)", icon: "laptopcomputer.and.iphone")
        } else if let track = localTrack {
            // На ПК ничего не включено — сразу перекидываем текущий трек с iPhone на ПК!
            sendPlayTracks(track, queue: localQueue, startPosition: localTime, autoPlay: localWasPlaying)
            player.showToast("Переключено на \(device.name)", icon: "laptopcomputer.and.iphone")
        } else {
            player.showToast("Подключено к \(device.name)", icon: "laptopcomputer.and.iphone")
        }
        pushSavedSinglesToPC()
    }

    func pushSavedSinglesToPC() {
        let singles = SoundCloudAPI.shared.savedAlbums.filter { $0.id < 0 }.prefix(25)
        guard !singles.isEmpty else { return }
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(Array(singles)),
              let arr = try? JSONSerialization.jsonObject(with: data) else { return }
        let payload: [String: Any] = [
            "type": "cmd",
            "id": UUID().uuidString,
            "phone_name": UIDevice.current.name,
            "action": "sync_saved_singles",
            "singles": arr
        ]
        dispatchCommandDict(payload)
    }

    /// Перенос звука обратно с ПК на этот iPhone с сохранением точной секунды и очереди
    func transferPlaybackToIPhone() {
        guard let dev = activeDevice else {
            isControllingRemote = false
            activeDeviceID = nil
            return
        }
        let track = dev.currentTrack
        let upcoming = dev.upcomingTracks
        let pos = dev.position
        let shouldPlay = dev.isPlaying

        sendAction("pause")
        stopRemoteAudioAndHardwareVolume()
        isControllingRemote = false
        activeDeviceID = nil

        if let track {
            AudioPlayerManager.shared.handoffFromRemote(
                track: track,
                upcoming: upcoming,
                position: pos,
                shouldPlay: shouldPlay
            )
            AudioPlayerManager.shared.showToast("Звук перенесён на iPhone", icon: "iphone")
        } else {
            AudioPlayerManager.shared.showToast("Вывод звука: iPhone", icon: "iphone")
        }
    }

    func disconnectRemoteControl() {
        stopRemoteAudioAndHardwareVolume()
        isControllingRemote = false
        activeDeviceID = nil
        AudioPlayerManager.shared.refreshAfterRemoteDisconnect()
    }

    func lockOptimisticSeek(_ target: Double) {
        let clamped = max(0, target)
        pendingRemoteSeek = clamped
        seekLockUntil = Date().addingTimeInterval(3.2)
        if let idx = availableDevices.firstIndex(where: { $0.id == activeDeviceID }) {
            availableDevices[idx].position = clamped
        }
    }

    func lockOptimisticPlayState(_ playing: Bool) {
        expectedRemotePlaying = playing
        playStateLockUntil = Date().addingTimeInterval(1.5)
        if let idx = availableDevices.firstIndex(where: { $0.id == activeDeviceID }) {
            availableDevices[idx].isPlaying = playing
        }
        syncSilentKeepAlive(isPlaying: playing)
    }

    func setRemoteVolume(_ vol: Double, live: Bool) {
        let clamped = min(1.0, max(0.0, vol))
        remoteVolume = clamped
        pendingRemoteVolume = clamped
        volumeLockUntil = Date().addingTimeInterval(2.4)
        let now = Date()
        if live && now.timeIntervalSince(lastRemoteVolumeSentAt) < 0.06 {
            return
        }
        lastRemoteVolumeSentAt = now
        sendAction("volume", value: clamped)
    }

    func sendAction(
        _ action: String,
        value: Double? = nil,
        stringValue: String? = nil,
        boolValue: Bool? = nil
    ) {
        var payload: [String: Any] = [
            "type": "cmd",
            "id": UUID().uuidString,
            "phone_name": UIDevice.current.name,
            "action": action
        ]
        if let value { payload["value"] = value }
        if let stringValue { payload["str_value"] = stringValue }
        if let boolValue { payload["bool_value"] = boolValue }
        dispatchCommandDict(payload)
    }

    /// Передаёт текущий oauth_token SoundCloud на подключённый ПК Windows (удобный вход в 1 тап, если на ПК заблокирован вход через браузер)
    @discardableResult
    func sendAuthHandoffToActivePC() -> Bool {
        let tok = SoundCloudAPI.shared.oauthToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isControllingRemote, !tok.isEmpty else { return false }
        sendAction("auth_handoff", stringValue: tok)
        return true
    }

    func sendPlayTracks(
        _ track: SCTrack,
        queue: [SCTrack],
        startPosition: Double = 0,
        autoPlay: Bool = true
    ) {
        let encoder = JSONEncoder()
        guard let trackData = try? encoder.encode(compactTrack(track)),
              let trackObj = try? JSONSerialization.jsonObject(with: trackData) else { return }

        // Окно из 30 треков вокруг выбранного, чтобы пакет мгновенно проходил и по LAN, и через облако
        let baseList = queue.isEmpty ? [track] : queue
        let curIdx = baseList.firstIndex(where: { $0.id == track.id }) ?? 0
        let startIdx = max(0, curIdx - 3)
        let endIdx = min(baseList.count, startIdx + 30)
        let sliced = Array(baseList[startIdx..<endIdx]).map { compactTrack($0) }
        let queueObj = (try? encoder.encode(sliced)).flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? [trackObj]

        let payload: [String: Any] = [
            "type": "cmd",
            "id": UUID().uuidString,
            "phone_name": UIDevice.current.name,
            "action": "play_tracks",
            "track": trackObj,
            "queue": queueObj,
            "start_position": startPosition,
            "auto_play": autoPlay
        ]
        dispatchCommandDict(payload)
    }

    private func compactTrack(_ t: SCTrack) -> SCTrack {
        SCTrack(
            id: t.id,
            title: t.title,
            duration: t.duration,
            fullDuration: t.fullDuration,
            artworkURL: t.artworkURL,
            description: nil,
            genre: t.genre,
            createdAt: t.createdAt,
            releaseDate: t.releaseDate,
            displayDate: t.displayDate,
            playbackCount: t.playbackCount,
            likesCount: t.likesCount,
            permalinkURL: t.permalinkURL,
            waveformURL: t.waveformURL,
            streamable: t.streamable,
            policy: t.policy,
            trackAuthorization: t.trackAuthorization,
            user: t.user.map {
                SCUser(
                    id: $0.id,
                    username: $0.username,
                    fullName: $0.fullName,
                    avatarURL: $0.avatarURL,
                    description: nil,
                    permalinkURL: $0.permalinkURL,
                    followersCount: $0.followersCount,
                    trackCount: $0.trackCount
                )
            },
            media: nil
        )
    }

    private func dispatchCommandDict(_ dict: [String: Any]) {
        let targetRoom = activeDevice?.roomKey ?? accountRoomKey ?? pinRoomKey
        Task { @MainActor in
            // 1. Приоритет: прямой LAN WebSocket (<3 мс), если активен
            if let lanWS = self.lanWSTask,
               let json = try? JSONSerialization.data(withJSONObject: dict),
               let str = String(data: json, encoding: .utf8) {
                do {
                    try await lanWS.send(.string(str))
                    return
                } catch {
                    self.lanWSTask = nil
                    self.connectedLANKey = nil
                }
            }
            // 2. Бесшовный фоллбэк через облачный релей (мобильный интернет / разные подсети)
            if let room = targetRoom {
                await self.publishCloudCommand(room: room, dict: dict)
            }
        }
    }
}
