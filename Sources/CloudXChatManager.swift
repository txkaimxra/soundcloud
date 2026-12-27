import Combine
import Foundation
import SwiftUI
import UIKit

// MARK: - Модели кроссплатформенного чата Cloud X (iPhone ↔ Windows ПК, без капчи и стороннего бэкенда)

struct CloudXChatTrack: Codable, Hashable {
    let id: Int
    let title: String
    let artist: String
    let artistID: Int?
    let artistAvatar: String?
    let artworkURL: String?
    let duration: Int?
    let permalinkURL: String?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case artist
        case artistID = "artist_id"
        case artistAvatar = "artist_avatar"
        case artworkURL = "artwork_url"
        case duration
        case permalinkURL = "permalink_url"
    }

    init(from track: SCTrack) {
        self.id = track.id
        self.title = track.displayTitle
        self.artist = track.artistName
        self.artistID = track.user?.id
        self.artistAvatar = track.user?.avatarURL
        self.artworkURL = track.artworkURL ?? track.user?.avatarURL
        self.duration = track.fullDuration ?? track.duration
        self.permalinkURL = track.permalinkURL
    }

    func toSCTrack() -> SCTrack {
        SCTrack(
            id: id,
            title: title,
            duration: duration,
            fullDuration: duration,
            artworkURL: artworkURL,
            description: nil,
            genre: nil,
            createdAt: nil,
            releaseDate: nil,
            displayDate: nil,
            playbackCount: nil,
            likesCount: nil,
            permalinkURL: permalinkURL,
            waveformURL: nil,
            streamable: true,
            policy: "ALLOW",
            trackAuthorization: nil,
            user: SCUser(
                id: artistID ?? 0,
                username: artist,
                avatarURL: artistAvatar
            ),
            media: nil
        )
    }

    var highResArtworkURL: URL? {
        guard let raw = artworkURL, !raw.isEmpty else { return nil }
        let upgraded = raw
            .replacingOccurrences(of: "-large", with: "-t500x500")
            .replacingOccurrences(of: "-t300x300", with: "-t500x500")
        return URL(string: upgraded)
    }

    var formattedDuration: String {
        let secs = Double(duration ?? 0) / 1000.0
        return TimeFormatter.formatSeconds(secs)
    }
}

struct CloudXChatMessage: Codable, Identifiable, Hashable {
    let id: String
    let senderID: Int
    let senderName: String
    var text: String
    var replyTo: String?
    let sentAt: String
    var track: CloudXChatTrack?
    var reactions: [String: [Int]]?

    enum CodingKeys: String, CodingKey {
        case id
        case senderID = "sender_id"
        case senderName = "sender_name"
        case text
        case replyTo = "reply_to"
        case sentAt = "sent_at"
        case track
        case reactions
    }
}

struct CloudXChatConversation: Codable, Identifiable, Hashable {
    var id: Int { peerID }
    let peerID: Int
    var peerName: String
    var peerUsername: String
    var peerAvatar: String?
    var lastText: String
    var lastAt: String
    var senderID: Int

    enum CodingKeys: String, CodingKey {
        case peerID = "peer_id"
        case peerName = "peer_name"
        case peerUsername = "peer_username"
        case peerAvatar = "peer_avatar"
        case lastText = "last_text"
        case lastAt = "last_at"
        case senderID = "sender_id"
    }

    func toPeerUser() -> SCUser {
        SCUser(
            id: peerID,
            username: peerUsername.isEmpty ? peerName : peerUsername,
            fullName: peerName,
            avatarURL: peerAvatar
        )
    }
}

private struct CloudXRoomHistoryPayload: Codable {
    let roomID: String
    let messages: [CloudXChatMessage]

    enum CodingKeys: String, CodingKey {
        case roomID = "room_id"
        case messages
    }
}

private struct CloudXChatLocalCache: Codable {
    var conversations: [CloudXChatConversation]
    var messagesByRoom: [String: [CloudXChatMessage]]
    var lastReadAtByPeer: [Int: String]
}

// MARK: - Менеджер кроссплатформенного чата Cloud X (MQTT-over-WSS с retained-историей и офлайн-кэшем)

@MainActor
final class CloudXChatManager: ObservableObject {
    static let shared = CloudXChatManager()

    @Published private(set) var conversations: [CloudXChatConversation] = []
    @Published private(set) var messagesByRoom: [String: [CloudXChatMessage]] = [:]
    @Published private(set) var isConnected: Bool = false
    @Published private(set) var unreadPeerIDs: Set<Int> = []
    @Published private(set) var typingPeers: [Int: Date] = [:]

    private var lastReadAtByPeer: [Int: String] = [:]
    private var activeUserID: Int? = nil
    private var subscribedTopics: Set<String> = []
    private var activeOpenPeerID: Int? = nil
    private var pendingPublishes: [(topic: String, data: Data, retain: Bool)] = []
    private var lastTypingSentAt: [Int: Date] = [:]
    private var typingClearTasks: [Int: Task<Void, Never>] = [:]

    private let brokers: [String] = [
        "wss://broker.emqx.io:8084/mqtt",
        "wss://broker-cn.emqx.io:8084/mqtt"
    ]
    private var brokerIndex: Int = 0
    private var wsTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var mqttBuffer: [UInt8] = []
    private var packetCounter: UInt16 = 100
    private var cancellables = Set<AnyCancellable>()
    private var useDirectFirst: Bool = true

    private let directSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 60
        return URLSession(configuration: cfg)
    }()

    private init() {
        SoundCloudAPI.shared.$currentUser
            .receive(on: DispatchQueue.main)
            .sink { [weak self] user in
                self?.switchAccount(userID: user?.id)
            }
            .store(in: &cancellables)
    }

    static func roomID(between a: Int, and b: Int) -> String {
        "\(min(a, b))_\(max(a, b))"
    }

    var hasUnread: Bool {
        !unreadPeerIDs.isEmpty
    }

    func start() {
        switchAccount(userID: SoundCloudAPI.shared.currentUser?.id)
    }

    private func switchAccount(userID: Int?) {
        guard userID != activeUserID || (userID != nil && wsTask == nil) else { return }
        activeUserID = userID
        disconnect()
        if let uid = userID, uid > 0 {
            loadLocalCache(for: uid)
            recomputeUnread()
            connect()
        } else {
            conversations = []
            messagesByRoom = [:]
            unreadPeerIDs = []
            lastReadAtByPeer = [:]
        }
    }

    func messages(forPeerID peerID: Int) -> [CloudXChatMessage] {
        guard let myID = activeUserID ?? SoundCloudAPI.shared.currentUser?.id else { return [] }
        let room = Self.roomID(between: myID, and: peerID)
        return messagesByRoom[room] ?? []
    }

    func openThread(peerID: Int) {
        activeOpenPeerID = peerID
        guard let myID = activeUserID ?? SoundCloudAPI.shared.currentUser?.id else { return }
        let room = Self.roomID(between: myID, and: peerID)
        subscribeTopics([
            "cloudx/dm/v1/room/\(room)/history",
            "cloudx/dm/v1/room/\(room)/typing"
        ])
        markRead(peerID: peerID)
    }

    func isPeerTyping(_ peerID: Int) -> Bool {
        guard let ts = typingPeers[peerID] else { return false }
        return Date().timeIntervalSince(ts) < 5.0
    }

    func sendTyping(toPeerID peerID: Int) {
        guard let myID = activeUserID ?? SoundCloudAPI.shared.currentUser?.id, peerID != myID else { return }
        let now = Date()
        if let last = lastTypingSentAt[peerID], now.timeIntervalSince(last) < 2.2 { return }
        lastTypingSentAt[peerID] = now
        let room = Self.roomID(between: myID, and: peerID)
        let payload: [String: Any] = ["user_id": myID, "ts": Int(now.timeIntervalSince1970 * 1000)]
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return }
        publishRaw(topic: "cloudx/dm/v1/room/\(room)/typing", data: data, retain: false)
    }

    func deleteMessage(messageID: String, peerID: Int) {
        guard let myID = activeUserID ?? SoundCloudAPI.shared.currentUser?.id else { return }
        let room = Self.roomID(between: myID, and: peerID)
        guard var list = messagesByRoom[room] else { return }
        list.removeAll { $0.id == messageID }
        messagesByRoom[room] = list
        saveLocalCache()
        publishRoomHistory(roomID: room, messages: list)
    }

    func clearConversation(peerID: Int) {
        guard let myID = activeUserID ?? SoundCloudAPI.shared.currentUser?.id else { return }
        let room = Self.roomID(between: myID, and: peerID)
        messagesByRoom[room] = []
        if let idx = conversations.firstIndex(where: { $0.peerID == peerID }) {
            conversations[idx].lastText = "История очищена"
        }
        saveLocalCache()
        publishRoomHistory(roomID: room, messages: [])
    }

    func closeThread(peerID: Int) {
        if activeOpenPeerID == peerID {
            activeOpenPeerID = nil
        }
    }

    func markRead(peerID: Int) {
        unreadPeerIDs.remove(peerID)
        let nowIso = ISO8601DateFormatter().string(from: Date())
        if let conv = conversations.first(where: { $0.peerID == peerID }) {
            lastReadAtByPeer[peerID] = max(conv.lastAt, nowIso)
        } else {
            lastReadAtByPeer[peerID] = nowIso
        }
        saveLocalCache()
    }

    // MARK: - Отправка сообщений и реакций

    func sendMessage(
        to peer: SCUser,
        text: String,
        replyTo: String? = nil,
        track: SCTrack? = nil
    ) {
        guard let me = SoundCloudAPI.shared.currentUser else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || track != nil else { return }

        let nowIso = ISO8601DateFormatter().string(from: Date())
        let room = Self.roomID(between: me.id, and: peer.id)
        let msg = CloudXChatMessage(
            id: UUID().uuidString,
            senderID: me.id,
            senderName: me.displayName,
            text: trimmed,
            replyTo: replyTo,
            sentAt: nowIso,
            track: track.map { CloudXChatTrack(from: $0) },
            reactions: nil
        )

        var list = messagesByRoom[room] ?? []
        list.append(msg)
        if list.count > 60 {
            list = Array(list.suffix(60))
        }
        messagesByRoom[room] = list

        let preview: String
        if let tr = track {
            preview = trimmed.isEmpty ? "♪ \(tr.displayTitle) — \(tr.artistName)" : "♪ \(tr.displayTitle): \(trimmed)"
        } else {
            preview = trimmed
        }

        let myInboxConv = CloudXChatConversation(
            peerID: peer.id,
            peerName: peer.displayName,
            peerUsername: peer.username,
            peerAvatar: peer.avatarURL,
            lastText: preview,
            lastAt: nowIso,
            senderID: me.id
        )
        upsertConversation(myInboxConv)
        markRead(peerID: peer.id)
        saveLocalCache()

        // Подписываемся на комнату, если ещё не были подписаны
        subscribeIfNeeded("cloudx/dm/v1/room/\(room)/history")

        // Публикуем retained-историю комнаты + retained-инбоксы обоим участникам
        publishRoomHistory(roomID: room, messages: list)
        publishInboxSummary(ownerID: me.id, summary: myInboxConv)
        if peer.id != me.id {
            let peerInboxConv = CloudXChatConversation(
                peerID: me.id,
                peerName: me.displayName,
                peerUsername: me.username,
                peerAvatar: me.avatarURL,
                lastText: preview,
                lastAt: nowIso,
                senderID: me.id
            )
            publishInboxSummary(ownerID: peer.id, summary: peerInboxConv)
        }
    }

    func toggleReaction(_ emoji: String, messageID: String, peerID: Int) {
        guard let myID = activeUserID ?? SoundCloudAPI.shared.currentUser?.id else { return }
        let room = Self.roomID(between: myID, and: peerID)
        guard var list = messagesByRoom[room],
              let idx = list.firstIndex(where: { $0.id == messageID }) else { return }

        var rx = list[idx].reactions ?? [:]
        var uids = rx[emoji] ?? []
        if let pos = uids.firstIndex(of: myID) {
            uids.remove(at: pos)
        } else {
            uids.append(myID)
        }
        if uids.isEmpty {
            rx.removeValue(forKey: emoji)
        } else {
            rx[emoji] = uids
        }
        list[idx].reactions = rx.isEmpty ? nil : rx
        messagesByRoom[room] = list
        saveLocalCache()
        publishRoomHistory(roomID: room, messages: list)
    }

    // MARK: - MQTT-over-WSS транспорт

    func reconnectNow() {
        guard activeUserID != nil else { return }
        disconnect()
        connect()
    }

    private func disconnect() {
        reconnectTask?.cancel()
        reconnectTask = nil
        pingTask?.cancel()
        pingTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        wsTask?.cancel(with: .normalClosure, reason: nil)
        wsTask = nil
        subscribedTopics.removeAll()
        mqttBuffer.removeAll(keepingCapacity: false)
        isConnected = false
    }

    private func connect() {
        guard let myID = activeUserID, myID > 0 else { return }
        guard let url = URL(string: brokers[brokerIndex % brokers.count]) else { return }

        var req = URLRequest(url: url)
        req.setValue("mqtt", forHTTPHeaderField: "Sec-WebSocket-Protocol")

        let session = useDirectFirst ? directSession : ProxyURLSessionManager.shared.session
        let task = session.webSocketTask(with: req)
        wsTask = task
        mqttBuffer.removeAll(keepingCapacity: false)
        subscribedTopics.removeAll()
        task.resume()

        let clientID = "cxchat_ios_\(myID)_\(UUID().uuidString.prefix(6))"
        let connectPkt = MQTTWire.connectPacket(clientID: clientID, keepAliveSec: 25)
        self.startReceiveLoop(for: task, myID: myID)
        task.send(.data(connectPkt)) { [weak self] err in
            Task { @MainActor in
                guard let self, self.wsTask === task else { return }
                if err != nil {
                    self.scheduleReconnect()
                }
            }
        }
    }

    private func subscribeInitialTopics(myID: Int) {
        let selfRoom = Self.roomID(between: myID, and: myID)
        var topics: [String] = [
            "cloudx/dm/v1/inbox/\(myID)/+",
            "cloudx/dm/v1/room/\(selfRoom)/history"
        ]
        // Также подписываемся на комнаты всех известных диалогов + открытого чата
        for conv in conversations.prefix(25) {
            let room = Self.roomID(between: myID, and: conv.peerID)
            topics.append("cloudx/dm/v1/room/\(room)/history")
            if conv.peerID != myID {
                topics.append("cloudx/dm/v1/room/\(room)/typing")
            }
        }
        if let openPeer = activeOpenPeerID {
            let room = Self.roomID(between: myID, and: openPeer)
            topics.append("cloudx/dm/v1/room/\(room)/history")
            if openPeer != myID {
                topics.append("cloudx/dm/v1/room/\(room)/typing")
            }
        }
        let unique = Array(Set(topics))
        subscribeTopics(unique)
    }

    private func publishRaw(topic: String, data: Data, retain: Bool) {
        guard let task = wsTask, isConnected else {
            if retain {
                pendingPublishes.removeAll { $0.topic == topic }
                pendingPublishes.append((topic: topic, data: data, retain: retain))
                if pendingPublishes.count > 20 { pendingPublishes.removeFirst() }
            }
            return
        }
        let pkt = MQTTWire.publishPacket(topic: topic, payload: data, retain: retain)
        task.send(.data(pkt)) { _ in }
    }

    private func flushPendingPublishes() {
        guard let task = wsTask, isConnected, !pendingPublishes.isEmpty else { return }
        let items = pendingPublishes
        pendingPublishes.removeAll()
        for item in items {
            let pkt = MQTTWire.publishPacket(topic: item.topic, payload: item.data, retain: item.retain)
            task.send(.data(pkt)) { _ in }
        }
    }

    private func subscribeIfNeeded(_ topic: String) {
        guard !subscribedTopics.contains(topic) else { return }
        subscribeTopics([topic])
    }

    private func subscribeTopics(_ topics: [String]) {
        guard let task = wsTask, isConnected, !topics.isEmpty else { return }
        let fresh = topics.filter { !subscribedTopics.contains($0) }
        guard !fresh.isEmpty else { return }
        packetCounter = packetCounter &+ 1
        if packetCounter == 0 { packetCounter = 1 }
        let pkt = MQTTWire.subscribePacket(packetID: packetCounter, topics: fresh)
        for t in fresh { subscribedTopics.insert(t) }
        task.send(.data(pkt)) { _ in }
    }

    private func publishRoomHistory(roomID: String, messages: [CloudXChatMessage]) {
        let payload = CloudXRoomHistoryPayload(roomID: roomID, messages: Array(messages.suffix(60)))
        guard let data = try? JSONEncoder().encode(payload) else { return }
        publishRaw(topic: "cloudx/dm/v1/room/\(roomID)/history", data: data, retain: true)
    }

    private func publishInboxSummary(ownerID: Int, summary: CloudXChatConversation) {
        guard let data = try? JSONEncoder().encode(summary) else { return }
        let topic = "cloudx/dm/v1/inbox/\(ownerID)/\(summary.peerID)"
        publishRaw(topic: topic, data: data, retain: true)
    }

    private func startPingLoop(for task: URLSessionWebSocketTask) {
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard !Task.isCancelled, let self, self.wsTask === task else { break }
                task.send(.data(MQTTWire.pingReqPacket())) { [weak self] err in
                    if err != nil {
                        Task { @MainActor in self?.scheduleReconnect() }
                    }
                }
            }
        }
    }

    private func startReceiveLoop(for task: URLSessionWebSocketTask, myID: Int) {
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await task.receive()
                    guard let self, self.wsTask === task else { break }
                    let rawData: Data
                    switch message {
                    case .data(let d): rawData = d
                    case .string(let s): rawData = Data(s.utf8)
                    @unknown default: continue
                    }
                    self.mqttBuffer.append(contentsOf: rawData)
                    let drained = MQTTWire.drainPackets(from: &self.mqttBuffer)
                    if drained.isConnAck {
                        self.isConnected = true
                        self.subscribeInitialTopics(myID: myID)
                        self.flushPendingPublishes()
                        self.startPingLoop(for: task)
                    }
                    for pub in drained.publishes {
                        self.handleIncomingPublish(topic: pub.topic, payload: pub.payload)
                    }
                } catch {
                    guard let self, self.wsTask === task else { break }
                    self.scheduleReconnect()
                    break
                }
            }
        }
    }

    private func scheduleReconnect() {
        isConnected = false
        wsTask?.cancel(with: .goingAway, reason: nil)
        wsTask = nil
        subscribedTopics.removeAll()
        guard activeUserID != nil else { return }
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, let self else { return }
            if ProxyURLSessionManager.shared.isEnabled {
                self.useDirectFirst.toggle()
            }
            if self.useDirectFirst {
                self.brokerIndex = (self.brokerIndex + 1) % self.brokers.count
            }
            self.connect()
        }
    }

    private func handleIncomingPublish(topic: String, payload: Data) {
        guard let myID = activeUserID else { return }

        if topic.hasPrefix("cloudx/dm/v1/inbox/\(myID)/") {
            if let conv = try? JSONDecoder().decode(CloudXChatConversation.self, from: payload) {
                upsertConversation(conv)
                let room = Self.roomID(between: myID, and: conv.peerID)
                subscribeIfNeeded("cloudx/dm/v1/room/\(room)/history")
                if activeOpenPeerID == conv.peerID {
                    markRead(peerID: conv.peerID)
                } else {
                    recomputeUnread()
                }
                saveLocalCache()
            }
            return
        }

        if topic.hasPrefix("cloudx/dm/v1/room/"), topic.hasSuffix("/typing") {
            if let obj = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
               let uid = obj["user_id"] as? Int, uid != myID {
                typingPeers[uid] = Date()
                typingClearTasks[uid]?.cancel()
                typingClearTasks[uid] = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 4_800_000_000)
                    guard !Task.isCancelled, let self else { return }
                    if let ts = self.typingPeers[uid], Date().timeIntervalSince(ts) >= 4.5 {
                        self.typingPeers.removeValue(forKey: uid)
                    }
                }
            }
            return
        }

        if topic.hasPrefix("cloudx/dm/v1/room/"), topic.hasSuffix("/history") {
            if let hist = try? JSONDecoder().decode(CloudXRoomHistoryPayload.self, from: payload) {
                mergeRoomMessages(roomID: hist.roomID, incoming: hist.messages)
                // Если обновилась комната «Избранное (Заметки)», синхронизируем её превью
                let selfRoom = Self.roomID(between: myID, and: myID)
                if hist.roomID == selfRoom, let last = messagesByRoom[selfRoom]?.last,
                   let me = SoundCloudAPI.shared.currentUser {
                    let preview = last.track != nil
                        ? (last.text.isEmpty ? "♪ \(last.track!.title) — \(last.track!.artist)" : "♪ \(last.track!.title): \(last.text)")
                        : last.text
                    upsertConversation(CloudXChatConversation(
                        peerID: myID,
                        peerName: me.displayName,
                        peerUsername: me.username,
                        peerAvatar: me.avatarURL,
                        lastText: preview,
                        lastAt: last.sentAt,
                        senderID: last.senderID
                    ))
                }
                saveLocalCache()
            }
        }
    }

    private func upsertConversation(_ conv: CloudXChatConversation) {
        if let idx = conversations.firstIndex(where: { $0.peerID == conv.peerID }) {
            if conv.lastAt >= conversations[idx].lastAt {
                conversations[idx] = conv
            }
        } else {
            conversations.append(conv)
        }
        conversations.sort { $0.lastAt > $1.lastAt }
    }

    private func mergeRoomMessages(roomID: String, incoming: [CloudXChatMessage]) {
        // Если история пришла пустой или короче после удаления, синхронизируем удаление
        if incoming.isEmpty {
            messagesByRoom[roomID] = []
            return
        }
        let existing = messagesByRoom[roomID] ?? []
        let incomingIDs = Set(incoming.map(\.id))
        let newestIncomingAt = incoming.map(\.sentAt).max() ?? ""
        var byID: [String: CloudXChatMessage] = [:]
        for m in existing {
            // Сохраняем только сообщения, которые либо есть в облаке, либо новее облачного снапшота
            if incomingIDs.contains(m.id) || m.sentAt > newestIncomingAt {
                byID[m.id] = m
            }
        }
        for m in incoming {
            if var prev = byID[m.id] {
                prev.reactions = m.reactions
                byID[m.id] = prev
            } else {
                byID[m.id] = m
            }
        }
        let merged = byID.values.sorted { $0.sentAt < $1.sentAt }
        messagesByRoom[roomID] = Array(merged.suffix(60))
    }

    private func recomputeUnread() {
        guard let myID = activeUserID else {
            unreadPeerIDs = []
            return
        }
        var next = Set<Int>()
        for conv in conversations {
            if conv.senderID != myID {
                let lastRead = lastReadAtByPeer[conv.peerID] ?? ""
                if conv.lastAt > lastRead && activeOpenPeerID != conv.peerID {
                    next.insert(conv.peerID)
                }
            }
        }
        unreadPeerIDs = next
    }

    // MARK: - Локальный кэш

    private func cacheKey(for uid: Int) -> String {
        "cloudx.dm.cache.v1.\(uid)"
    }

    private func loadLocalCache(for uid: Int) {
        guard let data = UserDefaults.standard.data(forKey: cacheKey(for: uid)),
              let decoded = try? JSONDecoder().decode(CloudXChatLocalCache.self, from: data) else {
            conversations = []
            messagesByRoom = [:]
            lastReadAtByPeer = [:]
            return
        }
        conversations = decoded.conversations.sorted { $0.lastAt > $1.lastAt }
        messagesByRoom = decoded.messagesByRoom
        lastReadAtByPeer = decoded.lastReadAtByPeer
    }

    private func saveLocalCache() {
        guard let uid = activeUserID else { return }
        let snap = CloudXChatLocalCache(
            conversations: conversations,
            messagesByRoom: messagesByRoom,
            lastReadAtByPeer: lastReadAtByPeer
        )
        if let data = try? JSONEncoder().encode(snap) {
            UserDefaults.standard.set(data, forKey: cacheKey(for: uid))
        }
    }
}
