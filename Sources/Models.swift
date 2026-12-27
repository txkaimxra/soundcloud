import Foundation

// MARK: - Пользователь SoundCloud

struct SCUser: Codable, Identifiable, Hashable {
    let id: Int
    let username: String
    let fullName: String?
    let avatarURL: String?
    let description: String?
    let permalinkURL: String?
    let followersCount: Int?
    let trackCount: Int?
    let city: String?
    let countryCode: String?
    let consumerSubscriptions: [SCConsumerSubscription]?

    enum CodingKeys: String, CodingKey {
        case id
        case username
        case fullName = "full_name"
        case avatarURL = "avatar_url"
        case description
        case permalinkURL = "permalink_url"
        case followersCount = "followers_count"
        case trackCount = "track_count"
        case city
        case countryCode = "country_code"
        case consumerSubscriptions = "consumer_subscriptions"
    }

    init(
        id: Int,
        username: String,
        fullName: String? = nil,
        avatarURL: String? = nil,
        description: String? = nil,
        permalinkURL: String? = nil,
        followersCount: Int? = nil,
        trackCount: Int? = nil,
        city: String? = nil,
        countryCode: String? = nil,
        consumerSubscriptions: [SCConsumerSubscription]? = nil
    ) {
        self.id = id
        self.username = username
        self.fullName = fullName
        self.avatarURL = avatarURL
        self.description = description
        self.permalinkURL = permalinkURL
        self.followersCount = followersCount
        self.trackCount = trackCount
        self.city = city
        self.countryCode = countryCode
        self.consumerSubscriptions = consumerSubscriptions
    }

    var displayName: String {
        if let full = fullName?.trimmingCharacters(in: .whitespacesAndNewlines), !full.isEmpty {
            return full
        }
        return username
    }

    var highResAvatarURL: URL? {
        guard let raw = avatarURL, !raw.isEmpty else { return nil }
        let upgraded = raw
            .replacingOccurrences(of: "-large", with: "-t500x500")
            .replacingOccurrences(of: "-badge", with: "-t500x500")
            .replacingOccurrences(of: "-t300x300", with: "-t500x500")
        return URL(string: upgraded)
    }

    var isGoPlusSubscriber: Bool {
        guard let subs = consumerSubscriptions else { return false }
        return subs.contains { sub in
            let pid = (sub.product?.id ?? "").lowercased()
            return pid.contains("go") || pid.contains("high_tier")
        }
    }

    var subscriptionDisplayTitle: String {
        isGoPlusSubscriber ? "SoundCloud Go+" : "Бесплатный (Free)"
    }
}

struct SCConsumerSubscription: Codable, Hashable {
    let product: SCSubscriptionProduct?
}

struct SCSubscriptionProduct: Codable, Hashable {
    let id: String?
}

// MARK: - Трек SoundCloud

struct SCTrack: Codable, Identifiable, Hashable {
    let id: Int
    let title: String?
    let duration: Int?
    let fullDuration: Int?
    let artworkURL: String?
    let description: String?
    let genre: String?
    let createdAt: String?
    let releaseDate: String?
    let displayDate: String?
    let playbackCount: Int?
    let likesCount: Int?
    let permalinkURL: String?
    let waveformURL: String?
    let streamable: Bool?
    let policy: String?
    let trackAuthorization: String?
    let user: SCUser?
    let media: SCMedia?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case duration
        case fullDuration = "full_duration"
        case artworkURL = "artwork_url"
        case description
        case genre
        case createdAt = "created_at"
        case releaseDate = "release_date"
        case displayDate = "display_date"
        case playbackCount = "playback_count"
        case likesCount = "likes_count"
        case permalinkURL = "permalink_url"
        case waveformURL = "waveform_url"
        case streamable
        case policy
        case trackAuthorization = "track_authorization"
        case user
        case media
    }

    init(
        id: Int,
        title: String? = nil,
        duration: Int? = nil,
        fullDuration: Int? = nil,
        artworkURL: String? = nil,
        description: String? = nil,
        genre: String? = nil,
        createdAt: String? = nil,
        releaseDate: String? = nil,
        displayDate: String? = nil,
        playbackCount: Int? = nil,
        likesCount: Int? = nil,
        permalinkURL: String? = nil,
        waveformURL: String? = nil,
        streamable: Bool? = nil,
        policy: String? = nil,
        trackAuthorization: String? = nil,
        user: SCUser? = nil,
        media: SCMedia? = nil
    ) {
        self.id = id
        self.title = title
        self.duration = duration
        self.fullDuration = fullDuration
        self.artworkURL = artworkURL
        self.description = description
        self.genre = genre
        self.createdAt = createdAt
        self.releaseDate = releaseDate
        self.displayDate = displayDate
        self.playbackCount = playbackCount
        self.likesCount = likesCount
        self.permalinkURL = permalinkURL
        self.waveformURL = waveformURL
        self.streamable = streamable
        self.policy = policy
        self.trackAuthorization = trackAuthorization
        self.user = user
        self.media = media
    }

    var effectiveReleaseDate: Date? {
        TimeFormatter.parseDate(releaseDate)
            ?? TimeFormatter.parseDate(displayDate)
            ?? TimeFormatter.parseDate(createdAt)
    }

    var releaseYearText: String? {
        guard let date = effectiveReleaseDate else { return nil }
        return TimeFormatter.yearString(date)
    }

    /// Признак того, что объект является полной моделью трека, а не stub-объектом `{ "id": 123 }` из плейлиста
    var isHydrated: Bool {
        title != nil && media != nil
    }

    var displayTitle: String {
        let raw = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? "Без названия" : raw
    }

    var artistName: String {
        user?.username ?? "Неизвестный артист"
    }

    var durationSeconds: TimeInterval {
        let ms = duration ?? fullDuration ?? 0
        return max(0, Double(ms) / 1000.0)
    }

    /// Полная длительность релиза (учитывает `full_duration`, когда `duration` урезан до 30 сек у Go+ превью)
    var realTrackDurationSeconds: TimeInterval {
        let fullMs = fullDuration ?? 0
        let durMs = duration ?? 0
        return max(0, Double(max(fullMs, durMs)) / 1000.0)
    }

    var formattedDuration: String {
        TimeFormatter.formatSeconds(realTrackDurationSeconds > 0 ? realTrackDurationSeconds : durationSeconds)
    }

    var isPreviewOnly: Bool {
        (policy ?? "").uppercased() == "SNIP"
    }

    var isBlockedInRegion: Bool {
        (policy ?? "").uppercased() == "BLOCK"
    }

    /// Подмена `-large` на `-t500x500` с фолбэком на аватар артиста
    var highResArtworkURL: URL? {
        let source = (artworkURL?.isEmpty == false) ? artworkURL : user?.avatarURL
        guard let raw = source, !raw.isEmpty else { return nil }
        let upgraded = raw
            .replacingOccurrences(of: "-large", with: "-t500x500")
            .replacingOccurrences(of: "-t300x300", with: "-t500x500")
            .replacingOccurrences(of: "-badge", with: "-t500x500")
        return URL(string: upgraded)
    }

    static func == (lhs: SCTrack, rhs: SCTrack) -> Bool {
        lhs.id == rhs.id && lhs.title == rhs.title
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

struct SCMedia: Codable, Hashable {
    let transcodings: [SCTranscoding]?
}

struct SCTranscoding: Codable, Hashable {
    let url: String?
    let preset: String?
    let duration: Int?
    let snipped: Bool?
    let format: SCTranscodingFormat?
    let quality: String?
}

struct SCTranscodingFormat: Codable, Hashable {
    let `protocol`: String?
    let mimeType: String?

    enum CodingKeys: String, CodingKey {
        case `protocol` = "protocol"
        case mimeType = "mime_type"
    }
}

struct SCStreamResolution: Codable {
    let url: String
}

// MARK: - Плейлист SoundCloud

struct SCPlaylist: Codable, Identifiable, Hashable {
    let id: Int
    let title: String?
    let description: String?
    let artworkURL: String?
    let trackCount: Int?
    let duration: Int?
    let isAlbum: Bool?
    let setType: String?
    let genre: String?
    let permalinkURL: String?
    let createdAt: String?
    let releaseDate: String?
    let displayDate: String?
    let user: SCUser?
    let tracks: [SCTrack]?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case description
        case artworkURL = "artwork_url"
        case trackCount = "track_count"
        case duration
        case isAlbum = "is_album"
        case setType = "set_type"
        case genre
        case permalinkURL = "permalink_url"
        case createdAt = "created_at"
        case releaseDate = "release_date"
        case displayDate = "display_date"
        case user
        case tracks
    }

    init(
        id: Int,
        title: String? = nil,
        description: String? = nil,
        artworkURL: String? = nil,
        trackCount: Int? = nil,
        duration: Int? = nil,
        isAlbum: Bool? = nil,
        setType: String? = nil,
        genre: String? = nil,
        permalinkURL: String? = nil,
        createdAt: String? = nil,
        releaseDate: String? = nil,
        displayDate: String? = nil,
        user: SCUser? = nil,
        tracks: [SCTrack]? = nil
    ) {
        self.id = id
        self.title = title
        self.description = description
        self.artworkURL = artworkURL
        self.trackCount = trackCount
        self.duration = duration
        self.isAlbum = isAlbum
        self.setType = setType
        self.genre = genre
        self.permalinkURL = permalinkURL
        self.createdAt = createdAt
        self.releaseDate = releaseDate
        self.displayDate = displayDate
        self.user = user
        self.tracks = tracks
    }

    var effectiveReleaseDate: Date? {
        TimeFormatter.parseDate(releaseDate)
            ?? TimeFormatter.parseDate(displayDate)
            ?? TimeFormatter.parseDate(createdAt)
    }

    var releaseYearText: String? {
        guard let date = effectiveReleaseDate else { return nil }
        return TimeFormatter.yearString(date)
    }

    /// Определяет, является ли плейлист релизом (Альбом / EP / Сингл), а не пользовательской подборкой
    var isAlbumRelease: Bool {
        if isAlbum == true { return true }
        let kind = (setType ?? "").lowercased()
        return kind == "album" || kind == "ep" || kind == "single"
    }

    /// Определяет, является ли релиз EP/синглом (≤ 6 треков или set_type == ep/single)
    var isEPOrSingle: Bool {
        let kind = (setType ?? "").lowercased()
        if kind == "ep" || kind == "single" { return true }
        let count = resolvedTrackCount
        return count > 0 && count <= 6
    }

    var displayTitle: String {
        let raw = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? "Плейлист" : raw
    }

    var authorName: String {
        user?.username ?? "SoundCloud"
    }

    var resolvedTrackCount: Int {
        trackCount ?? tracks?.count ?? 0
    }

    var highResArtworkURL: URL? {
        if let raw = artworkURL, !raw.isEmpty {
            let upgraded = raw
                .replacingOccurrences(of: "-large", with: "-t500x500")
                .replacingOccurrences(of: "-t300x300", with: "-t500x500")
            if let url = URL(string: upgraded) {
                return url
            }
        }
        if let firstTrackArt = tracks?.compactMap({ $0.highResArtworkURL }).first {
            return firstTrackArt
        }
        return user?.highResAvatarURL
    }

    static func == (lhs: SCPlaylist, rhs: SCPlaylist) -> Bool {
        lhs.id == rhs.id && lhs.resolvedTrackCount == rhs.resolvedTrackCount
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

// MARK: - Комментарий трека с таймкодом (SoundCloud /tracks/{id}/comments)

struct SCComment: Codable, Identifiable, Hashable {
    let id: Int
    let body: String?
    let timestamp: Int?
    let createdAt: String?
    let user: SCUser?

    enum CodingKeys: String, CodingKey {
        case id
        case body
        case timestamp
        case createdAt = "created_at"
        case user
    }

    var text: String {
        (body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var timestampSeconds: TimeInterval {
        guard let ms = timestamp, ms >= 0 else { return 0 }
        return Double(ms) / 1000.0
    }

    var hasTimestamp: Bool {
        (timestamp ?? -1) >= 0
    }

    var formattedTimestamp: String {
        TimeFormatter.formatSeconds(timestampSeconds)
    }

    var relativeDateText: String {
        guard let date = TimeFormatter.parseDate(createdAt) else { return "" }
        return TimeFormatter.relativeDateString(date)
    }
}

// MARK: - Результат резолва ссылки SoundCloud (/resolve)

enum SCResolvedEntity {
    case track(SCTrack)
    case playlist(SCPlaylist)
    case user(SCUser)
}

struct SCWaveformData: Decodable {
    let width: Int?
    let height: Int?
    let samples: [Int]?
}

// MARK: - Обёртки коллекций API v2 (/stream, /me/likes, /me/library/all)

struct SCCollectionResponse<Item: Decodable>: Decodable {
    let collection: [Item]
    let nextHref: String?

    enum CodingKeys: String, CodingKey {
        case collection
        case nextHref = "next_href"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.collection = (try? container.decode([Item].self, forKey: .collection)) ?? []
        self.nextHref = try? container.decodeIfPresent(String.self, forKey: .nextHref)
    }
}

struct SCLikeWrapper: Decodable {
    let createdAt: String?
    let track: SCTrack?
    let playlist: SCPlaylist?

    enum CodingKeys: String, CodingKey {
        case createdAt = "created_at"
        case track
        case playlist
    }
}

struct SCStreamItem: Identifiable, Hashable {
    let id: String
    let type: String
    let createdAt: Date?
    let actor: SCUser?
    let track: SCTrack?
    let playlist: SCPlaylist?

    var isRepost: Bool {
        type.lowercased().contains("repost")
    }

    var badgeText: String {
        if isRepost {
            return "Репост"
        }
        return playlist != nil ? "Новый плейлист" : "Новый релиз"
    }

    var relativeDateText: String {
        guard let date = createdAt else { return "" }
        return TimeFormatter.relativeDateString(date)
    }
}

struct SCRawStreamEntry: Decodable {
    let uuid: String?
    let type: String?
    let createdAt: String?
    let user: SCUser?
    let track: SCTrack?
    let playlist: SCPlaylist?

    enum CodingKeys: String, CodingKey {
        case uuid
        case type
        case createdAt = "created_at"
        case user
        case track
        case playlist
    }
}

// MARK: - Жанровые карточки для экрана «Поиск»

struct SCGenreCard: Identifiable, Hashable {
    let id: String
    let title: String
    let query: String
    let icon: String
    let startHex: UInt32
    let endHex: UInt32

    static let presets: [SCGenreCard] = [
        SCGenreCard(id: "electronic", title: "Электроника", query: "electronic", icon: "sparkles", startHex: 0x007AFF, endHex: 0x5856D6),
        SCGenreCard(id: "phonk", title: "Фонк", query: "phonk", icon: "bolt.fill", startHex: 0xFF2D55, endHex: 0x7D12FF),
        SCGenreCard(id: "hiphop", title: "Хип-хоп", query: "hip hop", icon: "mic.fill", startHex: 0xFF9500, endHex: 0xFF3B30),
        SCGenreCard(id: "lofi", title: "Лоу-фай", query: "lofi chill", icon: "moon.stars.fill", startHex: 0x5E5CE6, endHex: 0x32ADE6),
        SCGenreCard(id: "hyperpop", title: "Хайперпоп", query: "hyperpop", icon: "waveform.path.ecg", startHex: 0xFA243C, endHex: 0xFF6B8B),
        SCGenreCard(id: "dnb", title: "Драм-н-бейс", query: "drum and bass", icon: "speaker.wave.3.fill", startHex: 0x00C7BE, endHex: 0x007AFF),
        SCGenreCard(id: "techno", title: "Техно", query: "techno", icon: "dial.high.fill", startHex: 0x1C1C1E, endHex: 0x48484A),
        SCGenreCard(id: "rock", title: "Рок и Альтернатива", query: "alternative rock", icon: "guitars.fill", startHex: 0xD70015, endHex: 0x8E000E),
        SCGenreCard(id: "indie", title: "Инди", query: "indie pop", icon: "sun.max.fill", startHex: 0x34C759, endHex: 0x30B0C7),
        SCGenreCard(id: "ambient", title: "Эмбиент", query: "ambient atmospheric", icon: "cloud.fog.fill", startHex: 0x3A3A5C, endHex: 0x1D1D2E)
    ]
}

// MARK: - Утилиты форматирования времени и чисел

enum TimeFormatter {
    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let fallbackISOFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let scClassicFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy/MM/dd HH:mm:ss Z"
        return f
    }()

    private static let ruRelativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.unitsStyle = .short
        return f
    }()

    private static let ruFullDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "d MMMM yyyy 'г.'"
        return f
    }()

    private static let ruShortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "d MMM yyyy"
        return f
    }()

    private static let yearFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy"
        return f
    }()

    static func parseDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        return isoFormatter.date(from: raw)
            ?? fallbackISOFormatter.date(from: raw)
            ?? scClassicFormatter.date(from: raw)
    }

    static func relativeDateString(_ date: Date) -> String {
        ruRelativeFormatter.localizedString(for: date, relativeTo: Date())
    }

    static func russianFullDate(_ date: Date) -> String {
        ruFullDateFormatter.string(from: date)
    }

    static func russianShortDate(_ date: Date) -> String {
        ruShortDateFormatter.string(from: date)
    }

    static func yearString(_ date: Date) -> String {
        yearFormatter.string(from: date)
    }

    static func russianDurationSummary(seconds: TimeInterval) -> String {
        let totalMinutes = max(1, Int((seconds / 60.0).rounded()))
        let hours = totalMinutes / 60
        let mins = totalMinutes % 60
        if hours > 0 {
            return mins > 0 ? "\(hours) ч. \(mins) мин." : "\(hours) ч."
        }
        return "\(mins) мин."
    }

    static func formatSeconds(_ seconds: TimeInterval, prefixMinus: Bool = false) -> String {
        guard seconds.isFinite && seconds >= 0 else { return prefixMinus ? "-0:00" : "0:00" }
        let total = Int(seconds.rounded(.down))
        let hours = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        let sign = prefixMinus ? "-" : ""
        if hours > 0 {
            return String(format: "%@%d:%02d:%02d", sign, hours, mins, secs)
        }
        return String(format: "%@%d:%02d", sign, mins, secs)
    }

    static func russianTrackCount(_ count: Int) -> String {
        let mod100 = abs(count) % 100
        let mod10 = mod100 % 10
        let word: String
        if mod100 >= 11 && mod100 <= 19 {
            word = "треков"
        } else if mod10 == 1 {
            word = "трек"
        } else if mod10 >= 2 && mod10 <= 4 {
            word = "трека"
        } else {
            word = "треков"
        }
        return "\(count) \(word)"
    }

    static func compactCount(_ value: Int?) -> String {
        guard let value, value > 0 else { return "0" }
        if value >= 1_000_000 {
            return String(format: "%.1f млн", Double(value) / 1_000_000.0).replacingOccurrences(of: ".0", with: "")
        }
        if value >= 1_000 {
            return String(format: "%.1f тыс.", Double(value) / 1_000.0).replacingOccurrences(of: ".0", with: "")
        }
        return "\(value)"
    }
}

// MARK: - Сообщения и диалоги SoundCloud (встроенный чат Cloud X)

struct SCConversationsResponse: Codable {
    let collection: [SCConversation]?
    let nextHref: String?

    enum CodingKeys: String, CodingKey {
        case collection
        case nextHref = "next_href"
    }
}

struct SCMessagesResponse: Codable {
    let collection: [SCMessage]?
    let nextHref: String?

    enum CodingKeys: String, CodingKey {
        case collection
        case nextHref = "next_href"
    }
}

struct SCConversation: Codable, Identifiable, Hashable {
    let id: String
    let lastMessageAt: String?
    let read: Bool?
    let summary: String?
    let users: [SCUser]?
    let messages: [SCMessage]?

    enum CodingKeys: String, CodingKey {
        case id
        case lastMessageAt = "last_message_at"
        case read
        case summary
        case users
        case messages
    }

    init(
        id: String,
        lastMessageAt: String? = nil,
        read: Bool? = true,
        summary: String? = nil,
        users: [SCUser]? = nil,
        messages: [SCMessage]? = nil
    ) {
        self.id = id
        self.lastMessageAt = lastMessageAt
        self.read = read
        self.summary = summary
        self.users = users
        self.messages = messages
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let strID = try? c.decode(String.self, forKey: .id) {
            self.id = strID
        } else if let intID = try? c.decode(Int.self, forKey: .id) {
            self.id = String(intID)
        } else {
            self.id = UUID().uuidString
        }
        self.lastMessageAt = try? c.decode(String.self, forKey: .lastMessageAt)
        self.read = try? c.decode(Bool.self, forKey: .read)
        self.summary = try? c.decode(String.self, forKey: .summary)
        self.users = try? c.decode([SCUser].self, forKey: .users)
        self.messages = try? c.decode([SCMessage].self, forKey: .messages)
    }

    func peerUser(myID: Int?) -> SCUser? {
        guard let users, !users.isEmpty else { return nil }
        if let myID, let other = users.first(where: { $0.id != myID }) {
            return other
        }
        return users.first
    }

    var previewText: String {
        if let lastMsg = messages?.first?.content, !lastMsg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return lastMsg
        }
        if let summary, !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return summary
        }
        return "Открыть диалог"
    }
}

struct SCMessage: Codable, Identifiable, Hashable {
    let id: String
    let content: String
    let sentAt: String?
    let senderID: Int?
    let sender: SCUser?

    enum CodingKeys: String, CodingKey {
        case id
        case content
        case contents
        case sentAt = "sent_at"
        case senderID = "sender_id"
        case senderUrn = "sender_urn"
        case sender
    }

    init(
        id: String = UUID().uuidString,
        content: String,
        sentAt: String? = nil,
        senderID: Int? = nil,
        sender: SCUser? = nil
    ) {
        self.id = id
        self.content = content
        self.sentAt = sentAt
        self.senderID = senderID
        self.sender = sender
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawContent = (try? c.decode(String.self, forKey: .content))
            ?? (try? c.decode(String.self, forKey: .contents))
            ?? ""
        self.content = rawContent
        self.sentAt = try? c.decode(String.self, forKey: .sentAt)
        self.sender = try? c.decode(SCUser.self, forKey: .sender)

        if let sid = try? c.decode(Int.self, forKey: .senderID) {
            self.senderID = sid
        } else if let senderObj = self.sender {
            self.senderID = senderObj.id
        } else if let urn = try? c.decode(String.self, forKey: .senderUrn),
                  let lastPart = urn.split(separator: ":").last,
                  let parsed = Int(lastPart) {
            self.senderID = parsed
        } else {
            self.senderID = nil
        }

        if let strID = try? c.decode(String.self, forKey: .id) {
            self.id = strID
        } else if let intID = try? c.decode(Int.self, forKey: .id) {
            self.id = String(intID)
        } else {
            self.id = "\(self.sentAt ?? "")_\(self.senderID ?? 0)_\(rawContent.prefix(24).hashValue)"
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(content, forKey: .content)
        try c.encodeIfPresent(sentAt, forKey: .sentAt)
        try c.encodeIfPresent(senderID, forKey: .senderID)
        try c.encodeIfPresent(sender, forKey: .sender)
    }

    var effectiveSenderID: Int? {
        senderID ?? sender?.id
    }

    /// Извлекает первую ссылку SoundCloud из текста сообщения для отображения в виде карточки-плеера
    var extractedSoundCloudURL: URL? {
        let pattern = #"https?://(?:(?:m|on)\.)?soundcloud\.com/[^\s<>\"\)]+"#
        guard let range = content.range(of: pattern, options: .regularExpression) else { return nil }
        let raw = String(content[range]).trimmingCharacters(in: CharacterSet(charactersIn: ".,!?;:"))
        return URL(string: raw)
    }

    var textWithoutSoundCloudURL: String {
        let pattern = #"https?://(?:(?:m|on)\.)?soundcloud\.com/[^\s<>\"\)]+"#
        let stripped = content.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        return stripped.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
