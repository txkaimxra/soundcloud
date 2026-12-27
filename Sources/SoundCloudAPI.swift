import CoreGraphics
import Foundation

enum SoundCloudAPIError: LocalizedError {
    case invalidURL
    case missingToken
    case unauthorized
    case notFound(String)
    case clientIDExtractionFailed
    case noPlayableStream
    case streamNotFound404
    case drmProtectedTrack
    case trackBlockedInRegion
    case previewOnlyTrack
    case httpError(Int, String)
    case networkError(String)

    var isSkippableTrackError: Bool {
        switch self {
        case .noPlayableStream, .streamNotFound404, .drmProtectedTrack, .trackBlockedInRegion, .previewOnlyTrack:
            return true
        case .httpError(let code, _) where code == 403 || code == 404:
            return true
        default:
            return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Некорректный URL запроса к SoundCloud."
        case .missingToken:
            return "Для доступа к личной медиатеке укажите OAuth-токен в настройках."
        case .unauthorized:
            return "Сессия истекла или указан неверный OAuth-токен. Проверьте токен в настройках."
        case .notFound(let resource):
            return "Ресурс не найден на SoundCloud (HTTP 404\(resource.isEmpty ? "" : ": \(resource)"))."
        case .clientIDExtractionFailed:
            return "Не удалось автоматически обновить client_id SoundCloud. Проверьте сеть или прокси."
        case .noPlayableStream:
            return "Для этого трека нет доступных аудиопотоков."
        case .streamNotFound404:
            return "Аудиопоток недоступен (HTTP 404): трек удалён автором или ограничен в регионе."
        case .drmProtectedTrack:
            return "Нет доступного совместимого источника воспроизведения для этого трека."
        case .trackBlockedInRegion:
            return "Этот трек недоступен в текущем регионе. Попробуйте включить прокси другой страны."
        case .previewOnlyTrack:
            return "Трек доступен только как 30-секундное превью (Go+)."
        case .httpError(let code, let details):
            return "Ошибка сервера SoundCloud (HTTP \(code))\(details.isEmpty ? "" : ": \(details)")."
        case .networkError(let reason):
            return "Ошибка сети: \(reason)"
        }
    }
}

struct ResolvedAudioStream {
    let url: URL
    let qualityBadge: String
    let isHLS: Bool
}

@MainActor
final class SoundCloudAPI: ObservableObject {
    static let shared = SoundCloudAPI()

    private let webBaseURL = "https://soundcloud.com"
    private let apiBaseURL = "https://api-v2.soundcloud.com"
    private let defaultFallbackClientID = "AIHZZjzO6rIdedSyW65nc3VZfwnq6n8n"

    @Published private(set) var oauthToken: String
    @Published private(set) var clientID: String
    @Published private(set) var currentUser: SCUser?
    @Published private(set) var likedTracks: [SCTrack] = []
    @Published private(set) var likedTrackIDs: Set<Int> = []
    @Published private(set) var repostedTrackIDs: Set<Int> = []
    @Published private(set) var playlists: [SCPlaylist] = []
    @Published private(set) var savedAlbums: [SCPlaylist] = []
    @Published private(set) var savedAlbumIDs: Set<Int> = []
    @Published private(set) var followedArtists: [SCUser] = []
    @Published private(set) var streamItems: [SCStreamItem] = []
    @Published private(set) var recommendedTracks: [SCTrack] = []

    @Published var isLoadingLibrary: Bool = false
    @Published var isLoadingStream: Bool = false
    @Published var lastErrorMessage: String?
    @Published private(set) var conversations: [SCConversation] = []
    @Published private(set) var resolvedChatTracks: [String: SCTrack] = [:]

    private enum Keys {
        static let tokenKeychain = "sc.oauth.token"
        static let cachedClientID = "sc.cached.client_id"
        static let localSavedAlbums = "sc.saved.albums.v1"
        static let localRemovedAlbums = "sc.removed.albums.v1"
        static let cachedCurrentUser = "sc.cachedCurrentUser.v1"
    }

    var recentLibraryCollections: [SCPlaylist] {
        var seen = Set<Int>()
        var combined: [SCPlaylist] = []
        for al in savedAlbums where seen.insert(al.id).inserted {
            combined.append(al)
        }
        for pl in playlists where seen.insert(pl.id).inserted {
            combined.append(pl)
        }
        return combined
    }

    var editableUserPlaylists: [SCPlaylist] {
        guard let myID = currentUser?.id else { return [] }
        return playlists.filter { $0.user?.id == myID && !$0.isAlbumRelease }
    }

    var isAuthenticated: Bool {
        !oauthToken.isEmpty
    }

    private init() {
        let savedToken = KeychainHelper.readString(account: Keys.tokenKeychain) ?? ""
        self.oauthToken = Self.normalizeToken(savedToken)
        self.clientID = UserDefaults.standard.string(forKey: Keys.cachedClientID) ?? defaultFallbackClientID
        if !self.oauthToken.isEmpty,
           let userData = UserDefaults.standard.data(forKey: Keys.cachedCurrentUser),
           let cachedUser = try? JSONDecoder().decode(SCUser.self, from: userData) {
            self.currentUser = cachedUser
        }
        if let data = UserDefaults.standard.data(forKey: Keys.localSavedAlbums),
           let decoded = try? JSONDecoder().decode([SCPlaylist].self, from: data) {
            self.savedAlbums = decoded
            self.savedAlbumIDs = Set(decoded.map(\.id))
        }
    }

    nonisolated static func normalizeToken(_ raw: String) -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        for prefix in ["OAuth ", "oauth ", "Bearer ", "bearer "] {
            if cleaned.hasPrefix(prefix) {
                cleaned = String(cleaned.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return cleaned
    }

    nonisolated static func isLikelyOAuthToken(_ raw: String) -> Bool {
        let cleaned = normalizeToken(raw)
        guard !cleaned.isEmpty,
              cleaned.range(of: #"^2-\d+-\d+-[A-Za-z0-9_\-]+$"#, options: .regularExpression) != nil else {
            return false
        }
        return true
    }

    private func persistRotatedTokenIfNeeded(_ rawToken: String) {
        let cleaned = Self.normalizeToken(rawToken)
        let lower = cleaned.lowercased()
        guard cleaned.count >= 8,
              lower != "null",
              lower != "deleted",
              cleaned != oauthToken else { return }
        self.oauthToken = cleaned
        KeychainHelper.saveString(cleaned, account: Keys.tokenKeychain)
    }

    /// Проверяет текущую сессию через /me, не сбрасывая токен и кэш профиля при ошибке.
    func verifySessionDiagnostic() async -> (message: String, isError: Bool) {
        let proxyOn = ProxyURLSessionManager.shared.isEnabled
        let proxyTag = proxyOn ? "Прокси: вкл" : "Прокси: выкл"
        let tokenTag: String
        if oauthToken.isEmpty {
            return ("Токен отсутствует (\(proxyTag)). Войдите через SoundCloud.", true)
        } else if Self.isLikelyOAuthToken(oauthToken) {
            tokenTag = "Токен: OK (2-...)"
        } else {
            tokenTag = "Токен: нестандартный формат"
        }

        do {
            let me = try await fetchCurrentUser()
            if let encoded = try? JSONEncoder().encode(me) {
                UserDefaults.standard.set(encoded, forKey: Keys.cachedCurrentUser)
            }
            return ("Сессия активна: \(me.displayName) • \(tokenTag) • \(proxyTag)", false)
        } catch SoundCloudAPIError.unauthorized {
            return ("HTTP 401 (SoundCloud отклонил токен) • \(tokenTag) • \(proxyTag). Нажмите «Переподключить SoundCloud».", true)
        } catch {
            return ("Нет связи с API: \(error.localizedDescription) • \(tokenTag) • \(proxyTag)", true)
        }
    }

    // MARK: - Управление аккаунтом и токеном

    func updateOAuthToken(_ rawToken: String) async throws {
        let cleaned = Self.normalizeToken(rawToken)
        guard !cleaned.isEmpty else {
            logout()
            return
        }
        self.oauthToken = cleaned
        KeychainHelper.saveString(cleaned, account: Keys.tokenKeychain)
        self.lastErrorMessage = nil
        try await bootstrapAllData()
    }

    func logout() {
        oauthToken = ""
        KeychainHelper.delete(account: Keys.tokenKeychain)
        UserDefaults.standard.removeObject(forKey: Keys.cachedCurrentUser)
        currentUser = nil
        likedTracks = []
        likedTrackIDs = []
        playlists = []
        followedArtists = []
        streamItems = []
        lastErrorMessage = nil
        Task {
            await SoundCloudAuthSession.clearWebCookiesAndData()
        }
    }

    /// Локальное демо-наполнение только при запуске с флагом `--ui-screenshot-scene` в iOS Simulator
    func applyDemoScreenshotData(
        user: SCUser,
        playlists: [SCPlaylist],
        likedTracks: [SCTrack],
        followedArtists: [SCUser],
        streamItems: [SCStreamItem],
        recommendedTracks: [SCTrack]
    ) {
        self.oauthToken = "demo_screenshot_session"
        self.currentUser = user
        self.playlists = playlists
        self.likedTracks = likedTracks
        self.likedTrackIDs = Set(likedTracks.map(\.id))
        self.followedArtists = followedArtists
        self.streamItems = streamItems
        self.recommendedTracks = recommendedTracks
        self.isLoadingLibrary = false
        self.isLoadingStream = false
    }

    // MARK: - Начальная загрузка данных приложения

    func bootstrapAllData() async throws {
        lastErrorMessage = nil
        if clientID.isEmpty {
            _ = try? await refreshClientID()
        }

        if isAuthenticated {
            isLoadingLibrary = true
            defer { isLoadingLibrary = false }

            do {
                let me = try await fetchCurrentUser()
                self.currentUser = me
                if let encodedUser = try? JSONEncoder().encode(me) {
                    UserDefaults.standard.set(encodedUser, forKey: Keys.cachedCurrentUser)
                }

                async let likesTask = fetchLikes(userID: me.id)
                async let playlistsTask = fetchPlaylists(userID: me.id)
                async let followingsTask = fetchFollowings(userID: me.id)
                async let streamTask = fetchStream()

                let likes = (try? await likesTask) ?? []
                let pls = (try? await playlistsTask) ?? []
                let artists = (try? await followingsTask) ?? []
                let stream = (try? await streamTask) ?? []

                self.likedTracks = likes
                self.likedTrackIDs = Set(likes.map(\.id))
                self.playlists = pls
                self.followedArtists = artists
                self.streamItems = stream

                if let seedTrack = likes.first {
                    self.recommendedTracks = (try? await fetchRelatedTracks(trackID: seedTrack.id)) ?? []
                } else {
                    self.recommendedTracks = (try? await searchTracks(query: "electronic chill", limit: 16)) ?? []
                }
            } catch {
                self.lastErrorMessage = error.localizedDescription
                throw error
            }
        } else {
            // Гостевой режим: подгружаем свежую подборку для «Главной»
            self.recommendedTracks = (try? await searchTracks(query: "electronic phonk lofi", limit: 16)) ?? []
        }
    }

    // MARK: - Автообновление client_id из веб-бандлов soundcloud.com

    @discardableResult
    func refreshClientID() async throws -> String {
        guard let homeURL = URL(string: webBaseURL) else {
            throw SoundCloudAPIError.invalidURL
        }

        let session = ProxyURLSessionManager.shared.session
        var homeReq = URLRequest(url: homeURL)
        homeReq.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        homeReq.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")

        let (htmlData, _) = try await session.data(for: homeReq)
        let html = String(decoding: htmlData, as: UTF8.self)

        let scriptRegex = try NSRegularExpression(pattern: #"https://a-v2\.sndcdn\.com/assets/[^\s"'<>]+\.js"#)
        let htmlRange = NSRange(html.startIndex..<html.endIndex, in: html)
        let scriptURLs: [URL] = scriptRegex.matches(in: html, range: htmlRange).compactMap { match in
            guard let r = Range(match.range, in: html) else { return nil }
            return URL(string: String(html[r]))
        }

        guard !scriptURLs.isEmpty else {
            throw SoundCloudAPIError.clientIDExtractionFailed
        }

        let idPatterns = [
            #"client_id\s*:\s*"([a-zA-Z0-9]{32})""#,
            #"client_id=([a-zA-Z0-9]{32})"#,
            #""client_id"\s*:\s*"([a-zA-Z0-9]{32})""#
        ]
        let compiledPatterns = idPatterns.compactMap { try? NSRegularExpression(pattern: $0) }

        for bundleURL in scriptURLs.reversed().prefix(8) {
            guard let (jsData, _) = try? await session.data(from: bundleURL) else { continue }
            let js = String(decoding: jsData, as: UTF8.self)
            let jsRange = NSRange(js.startIndex..<js.endIndex, in: js)

            for regex in compiledPatterns {
                if let match = regex.firstMatch(in: js, range: jsRange),
                   match.numberOfRanges > 1,
                   let idRange = Range(match.range(at: 1), in: js) {
                    let extracted = String(js[idRange])
                    self.clientID = extracted
                    UserDefaults.standard.set(extracted, forKey: Keys.cachedClientID)
                    return extracted
                }
            }
        }

        throw SoundCloudAPIError.clientIDExtractionFailed
    }

    // MARK: - Эндпоинты профиля, медиатеки, ленты и поиска

    func fetchCurrentUser() async throws -> SCUser {
        guard isAuthenticated else { throw SoundCloudAPIError.missingToken }
        let user: SCUser = try await requestJSON(path: "/me", requiresAuth: true)
        self.currentUser = user
        return user
    }

    func fetchLikes(userID: Int? = nil, limit: Int = 80) async throws -> [SCTrack] {
        guard isAuthenticated else { throw SoundCloudAPIError.missingToken }
        let uid: Int
        if let provided = userID ?? currentUser?.id {
            uid = provided
        } else {
            uid = try await fetchCurrentUser().id
        }

        // На SoundCloud API v2 /me/likes отдаёт 404; используем актуальные /users/{id}/likes и /users/{id}/track_likes
        let candidatePaths = [
            "/users/\(uid)/likes",
            "/users/\(uid)/track_likes"
        ]

        var lastErr: Error?
        for path in candidatePaths {
            do {
                let response: SCCollectionResponse<SCLikeWrapper> = try await requestJSON(
                    path: path,
                    query: [
                        URLQueryItem(name: "limit", value: "\(limit)"),
                        URLQueryItem(name: "linked_partitioning", value: "1")
                    ],
                    requiresAuth: true
                )
                let tracks = response.collection.compactMap(\.track).filter { $0.id > 0 }
                self.likedTracks = tracks
                self.likedTrackIDs = Set(tracks.map(\.id))
                return tracks
            } catch {
                lastErr = error
            }
        }
        if let lastErr { throw lastErr }
        return []
    }

    func fetchPlaylists(userID: Int? = nil) async throws -> [SCPlaylist] {
        guard isAuthenticated else { throw SoundCloudAPIError.missingToken }
        let uid: Int
        if let provided = userID ?? currentUser?.id {
            uid = provided
        } else {
            uid = try await fetchCurrentUser().id
        }

        let removedSet = loadRemovedAlbumIDs()
        var collectedPlaylists: [SCPlaylist] = []
        var collectedAlbums: [SCPlaylist] = loadPersistedSavedAlbums().filter { !removedSet.contains($0.id) }
        var seenPlaylists = Set<Int>()
        var seenAlbums = Set<Int>(collectedAlbums.map(\.id))

        func ingest(_ pl: SCPlaylist, forcePlaylist: Bool = false) {
            if !forcePlaylist && pl.isAlbumRelease {
                guard !removedSet.contains(pl.id) else { return }
                if seenAlbums.insert(pl.id).inserted {
                    collectedAlbums.append(pl)
                }
            } else {
                if seenPlaylists.insert(pl.id).inserted {
                    collectedPlaylists.append(pl)
                }
            }
        }

        // 1. Собственные плейлисты пользователя (/users/{id}/playlists_without_albums)
        if let userPls: SCCollectionResponse<SCPlaylist> = try? await requestJSON(
            path: "/users/\(uid)/playlists_without_albums",
            query: [
                URLQueryItem(name: "limit", value: "50"),
                URLQueryItem(name: "linked_partitioning", value: "1")
            ],
            requiresAuth: true
        ) {
            for pl in userPls.collection {
                ingest(pl, forcePlaylist: true)
            }
        } else if let allUserPls: SCCollectionResponse<SCPlaylist> = try? await requestJSON(
            path: "/users/\(uid)/playlists",
            query: [
                URLQueryItem(name: "limit", value: "50"),
                URLQueryItem(name: "linked_partitioning", value: "1")
            ],
            requiresAuth: true
        ) {
            for pl in allUserPls.collection {
                ingest(pl)
            }
        }

        // 2. Сохранённые альбомы и плейлисты из библиотеки (/me/library/all)
        if let libResponse: SCCollectionResponse<SCLikeWrapper> = try? await requestJSON(
            path: "/me/library/all",
            query: [URLQueryItem(name: "limit", value: "60")],
            requiresAuth: true
        ) {
            for item in libResponse.collection {
                if let pl = item.playlist {
                    ingest(pl)
                }
            }
        }

        // 3. Лайкнутые плейлисты и альбомы из /users/{id}/playlist_likes и /users/{id}/likes
        if let plLikes: SCCollectionResponse<SCLikeWrapper> = try? await requestJSON(
            path: "/users/\(uid)/playlist_likes",
            query: [
                URLQueryItem(name: "limit", value: "60"),
                URLQueryItem(name: "linked_partitioning", value: "1")
            ],
            requiresAuth: true
        ) {
            for item in plLikes.collection {
                if let pl = item.playlist {
                    ingest(pl)
                }
            }
        }

        if let likesResponse: SCCollectionResponse<SCLikeWrapper> = try? await requestJSON(
            path: "/users/\(uid)/likes",
            query: [
                URLQueryItem(name: "limit", value: "60"),
                URLQueryItem(name: "linked_partitioning", value: "1")
            ],
            requiresAuth: true
        ) {
            for item in likesResponse.collection {
                if let pl = item.playlist {
                    ingest(pl)
                }
            }
        }

        self.playlists = collectedPlaylists
        self.savedAlbums = collectedAlbums
        self.savedAlbumIDs = Set(collectedAlbums.map(\.id))
        persistSavedAlbums(collectedAlbums)
        return collectedPlaylists
    }

    func fetchFollowings(userID: Int? = nil) async throws -> [SCUser] {
        guard isAuthenticated else { return [] }
        let uid: Int
        if let provided = userID ?? currentUser?.id {
            uid = provided
        } else {
            uid = try await fetchCurrentUser().id
        }
        // На SoundCloud API v2 /me/followings отдаёт 404; используем /users/{id}/followings
        let response: SCCollectionResponse<SCUser> = try await requestJSON(
            path: "/users/\(uid)/followings",
            query: [
                URLQueryItem(name: "limit", value: "60"),
                URLQueryItem(name: "linked_partitioning", value: "1")
            ],
            requiresAuth: true
        )
        self.followedArtists = response.collection
        return response.collection
    }

    func fetchStream() async throws -> [SCStreamItem] {
        guard isAuthenticated else { throw SoundCloudAPIError.missingToken }
        isLoadingStream = true
        defer { isLoadingStream = false }

        let response: SCCollectionResponse<SCRawStreamEntry>
        do {
            response = try await requestJSON(
                path: "/stream",
                query: [
                    URLQueryItem(name: "limit", value: "40"),
                    URLQueryItem(name: "linked_partitioning", value: "1")
                ],
                requiresAuth: true
            )
        } catch SoundCloudAPIError.notFound(_) {
            let uid: Int
            if let existingID = currentUser?.id {
                uid = existingID
            } else {
                uid = try await fetchCurrentUser().id
            }
            response = try await requestJSON(
                path: "/stream/users/\(uid)",
                query: [
                    URLQueryItem(name: "limit", value: "40"),
                    URLQueryItem(name: "linked_partitioning", value: "1")
                ],
                requiresAuth: true
            )
        }

        var items: [SCStreamItem] = []
        var seenKeys = Set<String>()
        for entry in response.collection {
            guard entry.track != nil || entry.playlist != nil else { continue }
            let id = entry.uuid ?? "\(entry.type ?? "item")_\(entry.track?.id ?? entry.playlist?.id ?? 0)_\(entry.createdAt ?? "")"
            guard seenKeys.insert(id).inserted else { continue }

            items.append(
                SCStreamItem(
                    id: id,
                    type: entry.type ?? "track",
                    createdAt: TimeFormatter.parseDate(entry.createdAt),
                    actor: entry.user ?? entry.track?.user ?? entry.playlist?.user,
                    track: entry.track,
                    playlist: entry.playlist
                )
            )
        }
        self.streamItems = items
        return items
    }

    /// Загружает полный список треков плейлиста с догрузкой stub-объектов через `/tracks?ids=...`
    func fetchPlaylistTracks(playlistID: Int) async throws -> [SCTrack] {
        let fullPlaylist: SCPlaylist = try await requestJSON(
            path: "/playlists/\(playlistID)",
            requiresAuth: isAuthenticated
        )
        let rawTracks = fullPlaylist.tracks ?? []
        if rawTracks.isEmpty { return [] }

        let stubIDs = rawTracks.filter { !$0.isHydrated }.map(\.id)
        if stubIDs.isEmpty {
            return rawTracks
        }

        var hydratedByID: [Int: SCTrack] = [:]
        for track in rawTracks where track.isHydrated {
            hydratedByID[track.id] = track
        }

        // SoundCloud API v2 принимает до ~50 ID за один запрос /tracks?ids=
        let chunkSize = 45
        for start in stride(from: 0, to: stubIDs.count, by: chunkSize) {
            let slice = stubIDs[start..<min(start + chunkSize, stubIDs.count)]
            let idsParam = slice.map(String.init).joined(separator: ",")
            if let batch: [SCTrack] = try? await requestJSON(
                path: "/tracks",
                query: [URLQueryItem(name: "ids", value: idsParam)],
                requiresAuth: isAuthenticated
            ) {
                for tr in batch {
                    hydratedByID[tr.id] = tr
                }
            }
        }

        return rawTracks.compactMap { hydratedByID[$0.id] }
    }

    func fetchRelatedTracks(trackID: Int, limit: Int = 16) async throws -> [SCTrack] {
        let response: SCCollectionResponse<SCTrack> = try await requestJSON(
            path: "/tracks/\(trackID)/related",
            query: [URLQueryItem(name: "limit", value: "\(limit)")],
            requiresAuth: isAuthenticated
        )
        return response.collection
    }

    func fetchArtistTracks(userID: Int, limit: Int = 50) async throws -> [SCTrack] {
        let response: SCCollectionResponse<SCTrack> = try await requestJSON(
            path: "/users/\(userID)/tracks",
            query: [URLQueryItem(name: "limit", value: "\(limit)")],
            requiresAuth: isAuthenticated
        )
        return response.collection
    }

    // MARK: - Профиль артиста, альбомы, синглы и поиск релиза трека (с быстрым RAM-кэшем)

    struct ArtistProfileData {
        let user: SCUser
        let allTracks: [SCTrack]
        let topTracks: [SCTrack]
        let albums: [SCPlaylist]
        let epsAndPlaylists: [SCPlaylist]
        let singles: [SCTrack]
        let loadedAt: Date
    }

    private var artistProfileCache: [Int: ArtistProfileData] = [:]

    func cachedArtistProfile(userID: Int) -> ArtistProfileData? {
        guard let entry = artistProfileCache[userID] else { return nil }
        if Date().timeIntervalSince(entry.loadedAt) < 600 {
            return entry
        }
        return nil
    }

    /// Загружает полную дискографию артиста (профиль, топ-треки, альбомы, EP/синглы, сортировка по дате релиза)
    func fetchArtistProfile(artist: SCUser, forceRefresh: Bool = false) async -> ArtistProfileData {
        if !forceRefresh, let cached = cachedArtistProfile(userID: artist.id) {
            return cached
        }

        async let userTask: SCUser? = try? requestJSON(
            path: "/users/\(artist.id)",
            requiresAuth: isAuthenticated
        )
        async let tracksTask: SCCollectionResponse<SCTrack>? = try? requestJSON(
            path: "/users/\(artist.id)/tracks",
            query: [URLQueryItem(name: "limit", value: "60")],
            requiresAuth: isAuthenticated
        )
        async let albumsTask: SCCollectionResponse<SCPlaylist>? = try? requestJSON(
            path: "/users/\(artist.id)/albums",
            query: [URLQueryItem(name: "limit", value: "40")],
            requiresAuth: isAuthenticated
        )
        async let playlistsTask: SCCollectionResponse<SCPlaylist>? = try? requestJSON(
            path: "/users/\(artist.id)/playlists_without_albums",
            query: [URLQueryItem(name: "limit", value: "25")],
            requiresAuth: isAuthenticated
        )

        let resolvedUser = await userTask ?? artist
        let rawTracks = (await tracksTask)?.collection ?? []
        let rawAlbums = (await albumsTask)?.collection ?? []
        let rawPlaylists = (await playlistsTask)?.collection ?? []

        // Дедупликация и сортировка по дате релиза (новые сверху)
        var seenPlaylistIDs = Set<Int>()
        var fullAlbums: [SCPlaylist] = []
        var epsAndOthers: [SCPlaylist] = []

        for pl in rawAlbums where seenPlaylistIDs.insert(pl.id).inserted {
            if pl.isEPOrSingle {
                epsAndOthers.append(pl)
            } else {
                fullAlbums.append(pl)
            }
        }
        for pl in rawPlaylists where seenPlaylistIDs.insert(pl.id).inserted {
            if pl.isAlbum == true && !pl.isEPOrSingle {
                fullAlbums.append(pl)
            } else {
                epsAndOthers.append(pl)
            }
        }

        let dateDescPlaylist: (SCPlaylist, SCPlaylist) -> Bool = { a, b in
            (a.effectiveReleaseDate ?? .distantPast) > (b.effectiveReleaseDate ?? .distantPast)
        }
        fullAlbums.sort(by: dateDescPlaylist)
        epsAndOthers.sort(by: dateDescPlaylist)

        // Треки, которые уже входят в альбомы (чтобы синглы не дублировали альбомные треки, если есть id)
        var albumTrackIDs = Set<Int>()
        for album in fullAlbums {
            for tr in album.tracks ?? [] {
                albumTrackIDs.insert(tr.id)
            }
        }

        let sortedTracksByDate = rawTracks.sorted {
            ($0.effectiveReleaseDate ?? .distantPast) > ($1.effectiveReleaseDate ?? .distantPast)
        }
        let topTracks = rawTracks.sorted {
            ($0.playbackCount ?? 0) > ($1.playbackCount ?? 0)
        }
        let singles = sortedTracksByDate.filter { !albumTrackIDs.contains($0.id) }

        let data = ArtistProfileData(
            user: resolvedUser,
            allTracks: sortedTracksByDate,
            topTracks: topTracks,
            albums: fullAlbums,
            epsAndPlaylists: epsAndOthers,
            singles: singles.isEmpty ? sortedTracksByDate : singles,
            loadedAt: Date()
        )
        artistProfileCache[artist.id] = data
        return data
    }

    /// Ищет родительский альбом/EP артиста, в который входит данный трек (для перехода по тапу на название трека)
    func findAlbumContaining(track: SCTrack) async -> SCPlaylist? {
        guard let artist = track.user else { return nil }
        let profile = await fetchArtistProfile(artist: artist)
        let candidates = profile.albums + profile.epsAndPlaylists
        for pl in candidates {
            if let tracks = pl.tracks, tracks.contains(where: { $0.id == track.id }) {
                return pl
            }
        }
        return nil
    }

    /// Загружает таймкод-комментарии трека (`/tracks/{id}/comments`)
    func fetchTrackComments(trackID: Int, limit: Int = 60) async throws -> [SCComment] {
        let response: SCCollectionResponse<SCComment> = try await requestJSON(
            path: "/tracks/\(trackID)/comments",
            query: [
                URLQueryItem(name: "threaded", value: "0"),
                URLQueryItem(name: "filter_replies", value: "0"),
                URLQueryItem(name: "limit", value: "\(limit)")
            ],
            requiresAuth: isAuthenticated
        )
        return response.collection
            .filter { !$0.text.isEmpty }
            .sorted { ($0.timestamp ?? Int.max) < ($1.timestamp ?? Int.max) }
    }

    /// Репост трека в поток (`PUT /e1/me/track_reposts/{id}`)
    func repostTrack(trackID: Int) async throws {
        guard isAuthenticated else {
            throw SoundCloudAPIError.missingToken
        }
        do {
            try await requestEmpty(
                method: "PUT",
                path: "/e1/me/track_reposts/\(trackID)",
                requiresAuth: true
            )
        } catch SoundCloudAPIError.notFound(_) {
            try await requestEmpty(
                method: "PUT",
                path: "/me/track_reposts/\(trackID)",
                requiresAuth: true
            )
        }
        repostedTrackIDs.insert(trackID)
    }

    /// Резолвит ссылку `soundcloud.com/...` или короткую `on.soundcloud.com/...` через `/resolve` API
    func resolveSoundCloudURL(_ rawURLString: String) async throws -> SCResolvedEntity {
        var targetString = rawURLString.trimmingCharacters(in: .whitespacesAndNewlines)

        // Для коротких ссылок on.soundcloud.com сначала раскрываем редирект
        if targetString.lowercased().contains("on.soundcloud.com"),
           let shortURL = URL(string: targetString) {
            var req = URLRequest(url: shortURL)
            req.httpMethod = "GET"
            req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
            if let (_, response) = try? await ProxyURLSessionManager.shared.session.data(for: req),
               let finalURL = response.url?.absoluteString,
               finalURL.lowercased().contains("soundcloud.com") {
                targetString = finalURL
            }
        }

        let data = try await executeRequest(
            method: "GET",
            path: "/resolve",
            fullURLString: nil,
            query: [URLQueryItem(name: "url", value: targetString)],
            requiresAuth: false,
            allowClientIDRetry: true
        )

        struct KindProbe: Decodable { let kind: String? }
        let kind = (try? JSONDecoder().decode(KindProbe.self, from: data))?.kind?.lowercased() ?? ""

        switch kind {
        case "track":
            let track = try JSONDecoder().decode(SCTrack.self, from: data)
            return .track(track)
        case "playlist":
            let playlist = try JSONDecoder().decode(SCPlaylist.self, from: data)
            return .playlist(playlist)
        case "user":
            let user = try JSONDecoder().decode(SCUser.self, from: data)
            return .user(user)
        default:
            if let track = try? JSONDecoder().decode(SCTrack.self, from: data), track.id > 0 {
                return .track(track)
            }
            if let playlist = try? JSONDecoder().decode(SCPlaylist.self, from: data), playlist.id > 0 {
                return .playlist(playlist)
            }
            throw SoundCloudAPIError.notFound(targetString)
        }
    }

    /// Загружает и ресемплирует волну SoundCloud (`track.waveform_url`) в `barCount` нормализованных столбиков (0.12...1.0)
    private var waveformCache: [String: [CGFloat]] = [:]

    func fetchWaveformBars(from urlString: String, barCount: Int = 55) async -> [CGFloat]? {
        if let cached = waveformCache[urlString] {
            return cached
        }
        guard let url = URL(string: urlString) else { return nil }
        do {
            let (data, _) = try await ProxyURLSessionManager.shared.session.data(from: url)
            let bars: [CGFloat]? = await Task.detached(priority: .utility) {
                guard let decoded = try? JSONDecoder().decode(SCWaveformData.self, from: data),
                      let samples = decoded.samples, !samples.isEmpty else {
                    return nil
                }
                let maxSample = max(1, samples.max() ?? 100)
                let count = max(10, barCount)
                var result: [CGFloat] = []
                result.reserveCapacity(count)

                let bucketSize = Double(samples.count) / Double(count)
                for i in 0..<count {
                    let start = Int(Double(i) * bucketSize)
                    let end = min(samples.count, max(start + 1, Int(Double(i + 1) * bucketSize)))
                    let slice = samples[start..<end]
                    let avg = Double(slice.reduce(0, +)) / Double(max(1, slice.count))
                    let norm = CGFloat(avg / Double(maxSample))
                    result.append(min(1.0, max(0.14, norm)))
                }
                return result
            }.value

            if let bars {
                waveformCache[urlString] = bars
            }
            return bars
        } catch {
            return nil
        }
    }

    // MARK: - Поиск

    func searchTracks(query: String, limit: Int = 30) async throws -> [SCTrack] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let response: SCCollectionResponse<SCTrack> = try await requestJSON(
            path: "/search/tracks",
            query: [
                URLQueryItem(name: "q", value: trimmed),
                URLQueryItem(name: "limit", value: "\(limit)")
            ],
            requiresAuth: isAuthenticated
        )
        return response.collection
    }

    func searchArtists(query: String, limit: Int = 20) async throws -> [SCUser] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let response: SCCollectionResponse<SCUser> = try await requestJSON(
            path: "/search/users",
            query: [
                URLQueryItem(name: "q", value: trimmed),
                URLQueryItem(name: "limit", value: "\(limit)")
            ],
            requiresAuth: isAuthenticated
        )
        return response.collection
    }

    func searchPlaylists(query: String, limit: Int = 20) async throws -> [SCPlaylist] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let response: SCCollectionResponse<SCPlaylist> = try await requestJSON(
            path: "/search/playlists",
            query: [
                URLQueryItem(name: "q", value: trimmed),
                URLQueryItem(name: "limit", value: "\(limit)")
            ],
            requiresAuth: isAuthenticated
        )
        return response.collection
    }

    // MARK: - Лайк и дизлайк трека (PUT / DELETE /users/{id}/track_likes/{trackId})

    func isTrackLiked(_ trackID: Int) -> Bool {
        likedTrackIDs.contains(trackID)
    }

    func toggleLike(for track: SCTrack) async throws {
        guard isAuthenticated else {
            throw SoundCloudAPIError.missingToken
        }
        let userID: Int
        if let uid = currentUser?.id {
            userID = uid
        } else {
            userID = try await fetchCurrentUser().id
        }

        let currentlyLiked = likedTrackIDs.contains(track.id)
        if currentlyLiked {
            likedTrackIDs.remove(track.id)
            likedTracks.removeAll { $0.id == track.id }
            do {
                try await requestEmpty(
                    method: "DELETE",
                    path: "/users/\(userID)/track_likes/\(track.id)",
                    requiresAuth: true
                )
            } catch {
                likedTrackIDs.insert(track.id)
                likedTracks.insert(track, at: 0)
                throw error
            }
        } else {
            likedTrackIDs.insert(track.id)
            if !likedTracks.contains(where: { $0.id == track.id }) {
                likedTracks.insert(track, at: 0)
            }
            do {
                try await requestEmpty(
                    method: "PUT",
                    path: "/users/\(userID)/track_likes/\(track.id)",
                    requiresAuth: true
                )
            } catch {
                likedTrackIDs.remove(track.id)
                likedTracks.removeAll { $0.id == track.id }
                throw error
            }
        }
    }

    // MARK: - Избранные альбомы и создание/редактирование плейлистов

    private func loadPersistedSavedAlbums() -> [SCPlaylist] {
        guard let data = UserDefaults.standard.data(forKey: Keys.localSavedAlbums),
              let decoded = try? JSONDecoder().decode([SCPlaylist].self, from: data) else {
            return []
        }
        return decoded
    }

    private func persistSavedAlbums(_ list: [SCPlaylist]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: Keys.localSavedAlbums)
        }
    }

    private func loadRemovedAlbumIDs() -> Set<Int> {
        let arr = (UserDefaults.standard.array(forKey: Keys.localRemovedAlbums) as? [Int]) ?? []
        return Set(arr)
    }

    private func saveRemovedAlbumIDs(_ set: Set<Int>) {
        UserDefaults.standard.set(Array(set), forKey: Keys.localRemovedAlbums)
    }

    func isReleaseInLibrary(album: SCPlaylist?, singleTrack: SCTrack?) -> Bool {
        if let album {
            return savedAlbumIDs.contains(album.id) || playlists.contains(where: { $0.id == album.id })
        }
        if let tr = singleTrack {
            return savedAlbumIDs.contains(-tr.id)
        }
        return false
    }

    func addReleaseToLibrary(album: SCPlaylist?, singleTrack: SCTrack?, tracks: [SCTrack]) async throws {
        var removed = loadRemovedAlbumIDs()
        if let album {
            removed.remove(album.id)
            saveRemovedAlbumIDs(removed)

            var enriched = album
            if (enriched.tracks == nil || enriched.tracks?.isEmpty == true) && !tracks.isEmpty {
                enriched = SCPlaylist(
                    id: album.id,
                    title: album.title,
                    description: album.description,
                    artworkURL: album.artworkURL ?? tracks.first?.artworkURL,
                    trackCount: max(album.trackCount ?? 0, tracks.count),
                    duration: album.duration,
                    isAlbum: true,
                    setType: album.setType ?? "album",
                    genre: album.genre,
                    permalinkURL: album.permalinkURL,
                    createdAt: album.createdAt,
                    releaseDate: album.releaseDate,
                    displayDate: album.displayDate,
                    user: album.user,
                    tracks: tracks
                )
            }
            savedAlbums.removeAll { $0.id == enriched.id }
            savedAlbums.insert(enriched, at: 0)
            savedAlbumIDs.insert(enriched.id)
            persistSavedAlbums(savedAlbums)

            if enriched.id > 0 && isAuthenticated {
                let uid: Int
                if let cur = currentUser?.id {
                    uid = cur
                } else {
                    uid = try await fetchCurrentUser().id
                }
                try? await requestEmpty(
                    method: "PUT",
                    path: "/users/\(uid)/playlist_likes/\(enriched.id)",
                    requiresAuth: true
                )
            }
        } else if let tr = singleTrack {
            let syntheticID = -tr.id
            removed.remove(syntheticID)
            saveRemovedAlbumIDs(removed)

            let singleRelease = SCPlaylist(
                id: syntheticID,
                title: tr.displayTitle,
                description: nil,
                artworkURL: tr.artworkURL,
                trackCount: max(1, tracks.count),
                duration: tr.fullDuration ?? tr.duration,
                isAlbum: true,
                setType: "single",
                genre: tr.genre,
                permalinkURL: tr.permalinkURL,
                createdAt: tr.createdAt,
                releaseDate: tr.releaseDate,
                displayDate: tr.displayDate,
                user: tr.user,
                tracks: tracks.isEmpty ? [tr] : tracks
            )
            savedAlbums.removeAll { $0.id == syntheticID }
            savedAlbums.insert(singleRelease, at: 0)
            savedAlbumIDs.insert(syntheticID)
            persistSavedAlbums(savedAlbums)
            RemoteConnectManager.shared.pushSavedSinglesToPC()
        }
    }

    func mergeSyncedSavedSingles(_ incoming: [SCPlaylist]) {
        let removed = loadRemovedAlbumIDs()
        var changed = false
        for item in incoming where item.id < 0 {
            guard !removed.contains(item.id), !savedAlbumIDs.contains(item.id) else { continue }
            savedAlbums.insert(item, at: 0)
            savedAlbumIDs.insert(item.id)
            changed = true
        }
        if changed {
            persistSavedAlbums(savedAlbums)
        }
    }

    func removeReleaseFromLibrary(album: SCPlaylist?, singleTrack: SCTrack?) async throws {
        var removed = loadRemovedAlbumIDs()
        if let album {
            removed.insert(album.id)
            saveRemovedAlbumIDs(removed)

            savedAlbums.removeAll { $0.id == album.id }
            savedAlbumIDs.remove(album.id)
            playlists.removeAll { $0.id == album.id }
            persistSavedAlbums(savedAlbums)

            if album.id > 0 && isAuthenticated {
                let uid: Int
                if let cur = currentUser?.id {
                    uid = cur
                } else {
                    uid = try await fetchCurrentUser().id
                }
                try? await requestEmpty(
                    method: "DELETE",
                    path: "/users/\(uid)/playlist_likes/\(album.id)",
                    requiresAuth: true
                )
            }
        } else if let tr = singleTrack {
            let syntheticID = -tr.id
            removed.insert(syntheticID)
            saveRemovedAlbumIDs(removed)

            savedAlbums.removeAll { $0.id == syntheticID }
            savedAlbumIDs.remove(syntheticID)
            persistSavedAlbums(savedAlbums)
        }
    }

    func isPlaylistSaved(_ playlist: SCPlaylist) -> Bool {
        if let myID = currentUser?.id, playlist.user?.id == myID {
            return true
        }
        return playlists.contains(where: { $0.id == playlist.id }) || savedAlbumIDs.contains(playlist.id)
    }

    func togglePlaylistLike(_ playlist: SCPlaylist) async throws -> Bool {
        guard isAuthenticated else { throw SoundCloudAPIError.missingToken }
        let uid: Int
        if let cur = currentUser?.id {
            uid = cur
        } else {
            uid = try await fetchCurrentUser().id
        }
        let exists = playlists.contains(where: { $0.id == playlist.id })
        if exists {
            playlists.removeAll { $0.id == playlist.id }
            try await requestEmpty(method: "DELETE", path: "/users/\(uid)/playlist_likes/\(playlist.id)", requiresAuth: true)
            return false
        } else {
            playlists.insert(playlist, at: 0)
            try await requestEmpty(method: "PUT", path: "/users/\(uid)/playlist_likes/\(playlist.id)", requiresAuth: true)
            return true
        }
    }

    /// Создание нового плейлиста на SoundCloud (`POST /playlists`)
    func createPlaylist(title: String, isPrivate: Bool = false, initialTracks: [SCTrack] = []) async throws -> SCPlaylist {
        guard isAuthenticated else { throw SoundCloudAPIError.missingToken }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { throw SoundCloudAPIError.invalidURL }

        let payload: [String: Any] = [
            "playlist": [
                "title": cleanTitle,
                "sharing": isPrivate ? "private" : "public",
                "tracks": initialTracks.map(\.id)
            ]
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let created: SCPlaylist = try await requestJSON(
            method: "POST",
            path: "/playlists",
            body: body,
            requiresAuth: true
        )
        playlists.removeAll { $0.id == created.id }
        playlists.insert(created, at: 0)
        return created
    }

    /// Добавление трека в существующий плейлист пользователя (`PUT /playlists/{id}`)
    func addTrack(_ track: SCTrack, toPlaylist playlistID: Int) async throws {
        guard isAuthenticated else { throw SoundCloudAPIError.missingToken }
        let full: SCPlaylist = try await requestJSON(path: "/playlists/\(playlistID)", requiresAuth: true)
        var trackIDs = (full.tracks ?? []).map(\.id)
        if !trackIDs.contains(track.id) {
            trackIDs.append(track.id)
        }
        let payload: [String: Any] = [
            "playlist": [
                "tracks": trackIDs
            ]
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let updated: SCPlaylist = try await requestJSON(
            method: "PUT",
            path: "/playlists/\(playlistID)",
            body: body,
            requiresAuth: true
        )
        if let idx = playlists.firstIndex(where: { $0.id == playlistID }) {
            playlists[idx] = updated
        }
    }

    /// Удаление трека из собственного плейлиста (`PUT /playlists/{id}`)
    func removeTrack(trackID: Int, fromPlaylist playlistID: Int) async throws {
        guard isAuthenticated else { throw SoundCloudAPIError.missingToken }
        let full: SCPlaylist = try await requestJSON(path: "/playlists/\(playlistID)", requiresAuth: true)
        let trackIDs = (full.tracks ?? []).map(\.id).filter { $0 != trackID }
        let payload: [String: Any] = [
            "playlist": [
                "tracks": trackIDs
            ]
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let updated: SCPlaylist = try await requestJSON(
            method: "PUT",
            path: "/playlists/\(playlistID)",
            body: body,
            requiresAuth: true
        )
        if let idx = playlists.firstIndex(where: { $0.id == playlistID }) {
            playlists[idx] = updated
        }
    }

    /// Переименование собственного плейлиста (`PUT /playlists/{id}`)
    func renamePlaylist(playlistID: Int, newTitle: String) async throws {
        guard isAuthenticated else { throw SoundCloudAPIError.missingToken }
        let cleanTitle = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return }
        let payload: [String: Any] = [
            "playlist": [
                "title": cleanTitle
            ]
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let updated: SCPlaylist = try await requestJSON(
            method: "PUT",
            path: "/playlists/\(playlistID)",
            body: body,
            requiresAuth: true
        )
        if let idx = playlists.firstIndex(where: { $0.id == playlistID }) {
            playlists[idx] = updated
        }
    }

    /// Удаление собственного плейлиста (`DELETE /playlists/{id}`)
    func deletePlaylist(playlistID: Int) async throws {
        guard isAuthenticated else { throw SoundCloudAPIError.missingToken }
        playlists.removeAll { $0.id == playlistID }
        try await requestEmpty(method: "DELETE", path: "/playlists/\(playlistID)", requiresAuth: true)
    }

    // MARK: - Выбор совместимого потока (стандартные hls / progressive + поиск совместимой версии на SoundCloud)

    private static func isStandardCompatibleTranscoding(_ t: SCTranscoding) -> Bool {
        let proto = (t.format?.protocol ?? "").lowercased()
        let url = (t.url ?? "").lowercased()
        guard !proto.contains("encrypted"), !url.contains("encrypted") else {
            return false
        }
        return proto == "hls" || proto == "progressive"
    }

    func resolveBestStream(
        for track: SCTrack,
        quality: AudioQualityPreference,
        allowTrackRefreshOn404: Bool = true,
        allowAlternateSearch: Bool = true
    ) async throws -> ResolvedAudioStream {
        if track.isBlockedInRegion {
            if allowAlternateSearch,
               let alternate = await findCompatibleSoundCloudStream(for: track, quality: quality) {
                return alternate
            }
            throw SoundCloudAPIError.trackBlockedInRegion
        }

        var workingTrack = track
        if workingTrack.media?.transcodings?.isEmpty != false {
            do {
                let hydrated: SCTrack = try await requestJSON(
                    path: "/tracks/\(track.id)",
                    requiresAuth: isAuthenticated
                )
                workingTrack = hydrated
            } catch SoundCloudAPIError.notFound(_) {
                throw SoundCloudAPIError.streamNotFound404
            } catch {
                if allowAlternateSearch,
                   let alternate = await findCompatibleSoundCloudStream(for: track, quality: quality) {
                    return alternate
                }
                throw SoundCloudAPIError.noPlayableStream
            }
        }

        let allTranscodings = workingTrack.media?.transcodings ?? []
        guard !allTranscodings.isEmpty else {
            if allowAlternateSearch,
               let alternate = await findCompatibleSoundCloudStream(for: workingTrack, quality: quality) {
                return alternate
            }
            throw SoundCloudAPIError.noPlayableStream
        }

        // Выбираем только стандартные совместимые контейнеры (format.protocol == "hls" или "progressive")
        let compatibleTranscodings = allTranscodings.filter { Self.isStandardCompatibleTranscoding($0) }
        guard !compatibleTranscodings.isEmpty else {
            if allowAlternateSearch,
               let alternate = await findCompatibleSoundCloudStream(for: workingTrack, quality: quality) {
                return alternate
            }
            throw SoundCloudAPIError.drmProtectedTrack
        }

        let fullStreams = compatibleTranscodings.filter { $0.snipped != true }
        if fullStreams.isEmpty && (workingTrack.isPreviewOnly || compatibleTranscodings.allSatisfy({ $0.snipped == true })) {
            if allowAlternateSearch,
               let alternate = await findCompatibleSoundCloudStream(for: workingTrack, quality: quality) {
                return alternate
            }
            throw SoundCloudAPIError.previewOnlyTrack
        }
        let pool = fullStreams.isEmpty ? compatibleTranscodings : fullStreams

        func score(_ t: SCTranscoding) -> Int {
            let proto = (t.format?.protocol ?? "").lowercased()
            let preset = (t.preset ?? "").lowercased()
            let qual = (t.quality ?? "").lowercased()

            switch quality {
            case .high256AAC:
                if qual == "hq" || preset.contains("256") { return 100 }
                if proto == "progressive" { return 90 }
                if preset.contains("aac_160") { return 85 }
                if qual == "sq" && !preset.contains("abr") && !preset.contains("opus") { return 78 }
                if preset.contains("abr") { return 65 }
                return 50
            case .auto:
                if qual == "hq" || preset.contains("256") { return 98 }
                if preset.contains("aac_160") { return 92 }
                if proto == "progressive" { return 88 }
                if qual == "sq" && !preset.contains("abr") && !preset.contains("opus") { return 82 }
                if preset.contains("abr") { return 72 }
                return 55
            case .economy64Opus:
                if preset.contains("opus") { return 100 }
                if preset.contains("aac_96") || qual == "lq" { return 92 }
                if preset.contains("abr") { return 80 }
                if preset.contains("aac_160") { return 70 }
                if proto == "progressive" { return 60 }
                return 50
            }
        }

        let sorted = pool.sorted { score($0) > score($1) }
        var encountered404 = false
        var lastError: Error?

        for candidate in sorted {
            guard let transcodingURL = candidate.url else { continue }
            var streamQuery: [URLQueryItem] = []
            if let trackAuth = workingTrack.trackAuthorization, !trackAuth.isEmpty {
                streamQuery.append(URLQueryItem(name: "track_authorization", value: trackAuth))
            }

            do {
                let resolution: SCStreamResolution = try await requestJSON(
                    fullURLString: transcodingURL,
                    query: streamQuery,
                    requiresAuth: isAuthenticated
                )
                guard let directURL = URL(string: resolution.url) else { continue }

                let proto = (candidate.format?.protocol ?? "").lowercased()
                let preset = (candidate.preset ?? "").lowercased()
                let qual = (candidate.quality ?? "").lowercased()
                let isHLS = proto == "hls" || directURL.pathExtension.lowercased() == "m3u8" || resolution.url.contains(".m3u8")

                let badge: String
                if qual == "hq" || preset.contains("256") {
                    badge = "AAC 256 Go+"
                } else if !isHLS {
                    badge = "MP3"
                } else if preset.contains("160") {
                    badge = "AAC 160"
                } else if preset.contains("opus") {
                    badge = "OPUS"
                } else {
                    badge = "AAC"
                }

                return ResolvedAudioStream(url: directURL, qualityBadge: badge, isHLS: isHLS)
            } catch SoundCloudAPIError.notFound(_) {
                encountered404 = true
                lastError = SoundCloudAPIError.streamNotFound404
                continue
            } catch SoundCloudAPIError.httpError(let code, _) where code == 404 {
                encountered404 = true
                lastError = SoundCloudAPIError.streamNotFound404
                continue
            } catch {
                lastError = error
            }
        }

        // Если все transcodings отдали 404 (например, протух track_authorization из кэша), перезапрашиваем /tracks/{id} один раз
        if encountered404 && allowTrackRefreshOn404 {
            if let refreshedTrack: SCTrack = try? await requestJSON(
                path: "/tracks/\(track.id)",
                requiresAuth: isAuthenticated
            ) {
                return try await resolveBestStream(
                    for: refreshedTrack,
                    quality: quality,
                    allowTrackRefreshOn404: false,
                    allowAlternateSearch: allowAlternateSearch
                )
            }
        }

        if allowAlternateSearch,
           let alternate = await findCompatibleSoundCloudStream(for: workingTrack, quality: quality) {
            return alternate
        }

        if encountered404 {
            throw SoundCloudAPIError.streamNotFound404
        }
        throw lastError ?? SoundCloudAPIError.noPlayableStream
    }

    /// Догружает полную карточку трека `/tracks/{id}`, чтобы получить точный `full_duration` для 30-секундных превью (`SNIP`)
    func fetchHydratedTrackIfNeeded(_ track: SCTrack) async -> SCTrack {
        if track.realTrackDurationSeconds > 35 && track.media?.transcodings?.isEmpty == false {
            return track
        }
        if let full: SCTrack = try? await requestJSON(
            path: "/tracks/\(track.id)",
            requiresAuth: isAuthenticated
        ) {
            return full
        }
        return track
    }

    /// Возвращает совместимые версии трека на SoundCloud с открытым `hls`/`progressive` и точной длительностью (±4.5 сек)
    func findCompatibleSoundCloudCandidates(for rawTrack: SCTrack) async -> [SCTrack] {
        let track = await fetchHydratedTrackIfNeeded(rawTrack)
        let cleaned = YouTubeEmbedPlayer.normalizeTrackMetadata(rawTitle: track.displayTitle, rawArtist: track.artistName)
        let searchQuery = [cleaned.artist, cleaned.title]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !searchQuery.isEmpty else { return [] }

        var results: [SCTrack] = []
        // Также проверяем сам исходный трек, если у него уже есть стандартный hls/progressive
        if !track.isBlockedInRegion,
           !track.isPreviewOnly,
           (track.media?.transcodings ?? []).contains(where: { Self.isStandardCompatibleTranscoding($0) && $0.snipped != true }) {
            results.append(track)
        }

        guard let candidates = try? await searchTracks(query: searchQuery, limit: 18),
              !candidates.isEmpty else {
            return results
        }

        let targetDuration = track.realTrackDurationSeconds
        let hasReliableFullDuration = targetDuration > 35.0
        let artistLower = cleaned.artist.lowercased()
        let titleLower = cleaned.title.lowercased()
        let rawSCTitleLower = track.displayTitle.lowercased()

        let filtered = candidates.filter { item in
            guard item.id != track.id,
                  !item.isBlockedInRegion,
                  !item.isPreviewOnly else {
                return false
            }
            if YouTubeEmbedPlayer.containsUnexpectedStopWord(
                candidateTitle: item.displayTitle,
                candidateChannel: item.artistName,
                originalSCTitleLower: rawSCTitleLower
            ) {
                return false
            }
            if hasReliableFullDuration {
                let candidateDur = item.realTrackDurationSeconds
                guard candidateDur > 20, abs(candidateDur - targetDuration) <= 4.5 else {
                    return false
                }
            } else if item.realTrackDurationSeconds < 35 {
                return false
            }
            let transcodings = item.media?.transcodings ?? []
            return transcodings.contains { Self.isStandardCompatibleTranscoding($0) && $0.snipped != true }
        }

        let ranked = filtered.sorted { a, b in
            func relevance(_ t: SCTrack) -> Int {
                var pts = 0
                let u = t.artistName.lowercased()
                let ttl = t.displayTitle.lowercased()
                if !artistLower.isEmpty && (u.contains(artistLower) || artistLower.contains(u)) {
                    pts += 45
                }
                if !titleLower.isEmpty && ttl.contains(titleLower) {
                    pts += 35
                }
                if hasReliableFullDuration {
                    let diff = abs(t.realTrackDurationSeconds - targetDuration)
                    pts += diff <= 2.5 ? 25 : 10
                }
                return pts
            }
            return relevance(a) > relevance(b)
        }

        results.append(contentsOf: ranked.prefix(3))
        return results
    }

    /// Ищет на SoundCloud совместимую версию трека со стандартным открытым `hls` / `progressive` и совпадающей длительностью (±4.5 сек)
    private func findCompatibleSoundCloudStream(
        for track: SCTrack,
        quality: AudioQualityPreference
    ) async -> ResolvedAudioStream? {
        let candidates = await findCompatibleSoundCloudCandidates(for: track)
            .filter { $0.id != track.id }
        guard !candidates.isEmpty else { return nil }

        for candidate in candidates.prefix(3) {
            if let stream = try? await resolveBestStream(
                for: candidate,
                quality: quality,
                allowTrackRefreshOn404: false,
                allowAlternateSearch: false
            ) {
                return stream
            }
        }
        return nil
    }

    // MARK: - Универсальный HTTP-клиент через ProxyURLSessionManager с автообновлением client_id

    private func requestJSON<T: Decodable>(
        method: String = "GET",
        path: String? = nil,
        fullURLString: String? = nil,
        query: [URLQueryItem] = [],
        body: Data? = nil,
        requiresAuth: Bool = false
    ) async throws -> T {
        let data = try await executeRequest(
            method: method,
            path: path,
            fullURLString: fullURLString,
            query: query,
            body: body,
            requiresAuth: requiresAuth,
            allowClientIDRetry: true
        )
        return try JSONDecoder().decode(T.self, from: data)
    }

    // MARK: - Редактирование профиля SoundCloud (ник, имя, описание, аватарка)

    @discardableResult
    func updateProfile(
        username: String,
        fullName: String?,
        description: String?,
        city: String?,
        avatarJPEGData: Data?
    ) async throws -> (user: SCUser, avatarUpdated: Bool) {
        guard isAuthenticated else { throw SoundCloudAPIError.missingToken }
        let uid: Int
        if let cur = currentUser?.id {
            uid = cur
        } else {
            uid = try await fetchCurrentUser().id
        }
        let previousAvatarURL = currentUser?.avatarURL

        var payload: [String: Any] = [
            "username": username.trimmingCharacters(in: .whitespacesAndNewlines)
        ]
        if let fullName {
            let trimmed = fullName.trimmingCharacters(in: .whitespacesAndNewlines)
            payload["first_name"] = trimmed
            payload["full_name"] = trimmed
        }
        if let description {
            payload["description"] = description.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let city {
            payload["city"] = city.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let bodyData = try JSONSerialization.data(withJSONObject: payload)
        let data = try await executeRequest(
            method: "PUT",
            path: "/users/\(uid)",
            fullURLString: nil,
            query: [],
            body: bodyData,
            requiresAuth: true,
            allowClientIDRetry: true
        )

        var avatarUploadSucceeded = (avatarJPEGData == nil)
        if let avatarJPEGData {
            avatarUploadSucceeded = await uploadUserAvatar(uid: uid, jpegData: avatarJPEGData)
        }

        let updatedUser: SCUser
        if avatarJPEGData != nil {
            updatedUser = (try? await fetchCurrentUser())
                ?? (try? JSONDecoder().decode(SCUser.self, from: data))
                ?? currentUser!
        } else if let decoded = try? JSONDecoder().decode(SCUser.self, from: data) {
            updatedUser = decoded
        } else {
            updatedUser = try await fetchCurrentUser()
        }

        let newAva = updatedUser.avatarURL ?? ""
        let actuallyChangedAvatar = avatarJPEGData != nil && !newAva.isEmpty && !newAva.lowercased().contains("default_avatar") && (newAva != previousAvatarURL || avatarUploadSucceeded)

        self.currentUser = updatedUser
        if let encoded = try? JSONEncoder().encode(updatedUser) {
            UserDefaults.standard.set(encoded, forKey: Keys.cachedCurrentUser)
        }
        ArtworkMemoryCache.shared.clear()
        return (updatedUser, avatarJPEGData == nil ? true : actuallyChangedAvatar)
    }

    /// Пытается загрузить аватар через реальные эндпоинты SoundCloud (api-v2 /avatar JSON & multipart + api v1 /me multipart)
    private func uploadUserAvatar(uid: Int, jpegData: Data) async -> Bool {
        let dataURI = "data:image/jpeg;base64,\(jpegData.base64EncodedString())"

        // 1. PUT api-v2 /users/{uid}/avatar (JSON image_data)
        if let jsonBody = try? JSONSerialization.data(withJSONObject: ["image_data": dataURI]),
           (try? await executeRequest(
               method: "PUT",
               path: "/users/\(uid)/avatar",
               fullURLString: nil,
               query: [],
               body: jsonBody,
               requiresAuth: true,
               allowClientIDRetry: true
           )) != nil {
            return true
        }

        // 2. PUT api-v2 /users/{uid} с image_data
        if let jsonBody = try? JSONSerialization.data(withJSONObject: ["image_data": dataURI]),
           (try? await executeRequest(
               method: "PUT",
               path: "/users/\(uid)",
               fullURLString: nil,
               query: [],
               body: jsonBody,
               requiresAuth: true,
               allowClientIDRetry: true
           )) != nil {
            // Проверим дальше, реально ли изменился avatar_url
        }

        // 3. Multipart upload на api-v2 /users/{uid}/avatar и api.soundcloud.com/me (user[avatar_data])
        let attempts: [(String, String, String)] = [
            ("POST", "\(apiBaseURL)/users/\(uid)/avatar?client_id=\(clientID)", "image_data"),
            ("PUT", "https://api.soundcloud.com/me?client_id=\(clientID)", "user[avatar_data]")
        ]
        let session = ProxyURLSessionManager.shared.session
        for (method, urlStr, fieldName) in attempts {
            guard let url = URL(string: urlStr) else { continue }
            let boundary = "Boundary-\(UUID().uuidString)"
            var body = Data()
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(fieldName)\"; filename=\"avatar.jpg\"\r\n".data(using: .utf8)!)
            body.append("Content-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
            body.append(jpegData)
            body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

            var req = URLRequest(url: url)
            req.httpMethod = method
            req.httpBody = body
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            req.setValue("OAuth \(oauthToken)", forHTTPHeaderField: "Authorization")
            req.setValue("https://soundcloud.com", forHTTPHeaderField: "Origin")
            req.setValue("https://soundcloud.com/", forHTTPHeaderField: "Referer")
            if let (_, resp) = try? await session.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200...299).contains(http.statusCode) {
                return true
            }
        }
        return false
    }

    // MARK: - Личные сообщения SoundCloud (встроенный чат Cloud X)

    @discardableResult
    func fetchConversations(limit: Int = 30) async throws -> [SCConversation] {
        guard isAuthenticated else { throw SoundCloudAPIError.missingToken }
        let uid: Int
        if let cur = currentUser?.id {
            uid = cur
        } else {
            uid = try await fetchCurrentUser().id
        }

        let resp: SCConversationsResponse = try await requestJSON(
            path: "/users/\(uid)/conversations",
            query: [
                URLQueryItem(name: "limit", value: "\(limit)"),
                URLQueryItem(name: "offset", value: "0"),
                URLQueryItem(name: "linked_partitioning", value: "1")
            ],
            requiresAuth: true
        )
        let items = resp.collection ?? []
        self.conversations = items
        return items
    }

    func fetchConversationMessages(peerID: Int, conversationID: String? = nil, limit: Int = 40) async throws -> [SCMessage] {
        guard isAuthenticated else { throw SoundCloudAPIError.missingToken }
        let uid: Int
        if let cur = currentUser?.id {
            uid = cur
        } else {
            uid = try await fetchCurrentUser().id
        }

        let primaryPath = "/users/\(uid)/conversations/\(peerID)/messages"
        do {
            let resp: SCMessagesResponse = try await requestJSON(
                path: primaryPath,
                query: [
                    URLQueryItem(name: "limit", value: "\(limit)"),
                    URLQueryItem(name: "offset", value: "0"),
                    URLQueryItem(name: "linked_partitioning", value: "1")
                ],
                requiresAuth: true
            )
            return (resp.collection ?? []).reversed()
        } catch {
            if let cid = conversationID, !cid.isEmpty, cid != "\(peerID)" {
                let fallbackResp: SCMessagesResponse = try await requestJSON(
                    path: "/users/\(uid)/conversations/\(cid)/messages",
                    query: [
                        URLQueryItem(name: "limit", value: "\(limit)"),
                        URLQueryItem(name: "linked_partitioning", value: "1")
                    ],
                    requiresAuth: true
                )
                return (fallbackResp.collection ?? []).reversed()
            }
            throw error
        }
    }

    @discardableResult
    func sendMessage(toPeerID peerID: Int, content: String) async throws -> SCMessage {
        guard isAuthenticated else { throw SoundCloudAPIError.missingToken }
        let uid: Int
        if let cur = currentUser?.id {
            uid = cur
        } else {
            uid = try await fetchCurrentUser().id
        }

        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw SoundCloudAPIError.invalidURL }

        let bodyData = try JSONSerialization.data(withJSONObject: ["contents": trimmed])
        let data = try await executeRequest(
            method: "POST",
            path: "/users/\(uid)/conversations/\(peerID)",
            fullURLString: nil,
            query: [],
            body: bodyData,
            requiresAuth: true,
            allowClientIDRetry: true
        )

        if let decoded = try? JSONDecoder().decode(SCMessage.self, from: data), !decoded.content.isEmpty {
            return decoded
        }
        return SCMessage(
            content: trimmed,
            sentAt: ISO8601DateFormatter().string(from: Date()),
            senderID: uid,
            sender: currentUser
        )
    }

    func markConversationRead(peerID: Int) async {
        guard isAuthenticated, let uid = currentUser?.id else { return }
        try? await requestEmpty(
            method: "PUT",
            path: "/users/\(uid)/conversations/\(peerID)/read",
            requiresAuth: true
        )
    }

    func resolveChatTrack(urlString: String) async -> SCTrack? {
        if let cached = resolvedChatTracks[urlString] {
            return cached
        }
        do {
            let entity = try await resolveSoundCloudURL(urlString)
            switch entity {
            case .track(let track):
                resolvedChatTracks[urlString] = track
                return track
            case .playlist(let playlist):
                if let first = playlist.tracks?.first {
                    resolvedChatTracks[urlString] = first
                    return first
                }
                return nil
            case .user:
                return nil
            }
        } catch {
            return nil
        }
    }

    func fetchTrackByID(_ trackID: Int) async -> SCTrack? {
        guard trackID > 0 else { return nil }
        let cacheKey = "id:\(trackID)"
        if let cached = resolvedChatTracks[cacheKey] {
            return cached
        }
        do {
            let track: SCTrack = try await requestJSON(
                method: "GET",
                path: "/tracks/\(trackID)",
                requiresAuth: false
            )
            resolvedChatTracks[cacheKey] = track
            return track
        } catch {
            return nil
        }
    }

    private func requestEmpty(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        body: Data? = nil,
        requiresAuth: Bool = true
    ) async throws {
        _ = try await executeRequest(
            method: method,
            path: path,
            fullURLString: nil,
            query: query,
            body: body,
            requiresAuth: requiresAuth,
            allowClientIDRetry: true
        )
    }

    private func executeRequest(
        method: String,
        path: String?,
        fullURLString: String?,
        query: [URLQueryItem],
        body: Data? = nil,
        requiresAuth: Bool,
        allowClientIDRetry: Bool
    ) async throws -> Data {
        let baseString: String
        if let fullURLString {
            baseString = fullURLString
        } else if let path {
            baseString = path.hasPrefix("http") ? path : "\(apiBaseURL)\(path)"
        } else {
            throw SoundCloudAPIError.invalidURL
        }

        guard var components = URLComponents(string: baseString) else {
            throw SoundCloudAPIError.invalidURL
        }

        var items = components.queryItems ?? []
        items.append(contentsOf: query)
        if !items.contains(where: { $0.name == "client_id" }) {
            items.append(URLQueryItem(name: "client_id", value: clientID))
        }
        if !items.contains(where: { $0.name == "app_locale" }) {
            items.append(URLQueryItem(name: "app_locale", value: "ru"))
        }
        components.queryItems = items

        guard let finalURL = components.url else {
            throw SoundCloudAPIError.invalidURL
        }

        var request = URLRequest(url: finalURL)
        request.httpMethod = method
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("https://soundcloud.com", forHTTPHeaderField: "Origin")
        request.setValue("https://soundcloud.com/", forHTTPHeaderField: "Referer")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        if requiresAuth || !oauthToken.isEmpty {
            if !oauthToken.isEmpty {
                request.setValue("OAuth \(oauthToken)", forHTTPHeaderField: "Authorization")
            } else if requiresAuth {
                throw SoundCloudAPIError.missingToken
            }
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await ProxyURLSessionManager.shared.session.data(for: request)
        } catch {
            throw SoundCloudAPIError.networkError(error.localizedDescription)
        }

        let status = (response as? HTTPURLResponse)?.statusCode ?? 200

        // Если SoundCloud ротировал oauth_token через Set-Cookie — тихо сохраняем его в Keychain
        if let httpResponse = response as? HTTPURLResponse,
           let respURL = httpResponse.url {
            var headerStrings: [String: String] = [:]
            for (k, v) in httpResponse.allHeaderFields {
                if let ks = k as? String, let vs = v as? String {
                    headerStrings[ks] = vs
                }
            }
            let respCookies = HTTPCookie.cookies(withResponseHeaderFields: headerStrings, for: respURL)
            for cookie in respCookies where cookie.name.lowercased() == "oauth_token" {
                persistRotatedTokenIfNeeded(cookie.value.removingPercentEncoding ?? cookie.value)
            }
        }

        if (200...299).contains(status) {
            return data
        }

        // Если client_id устарел (401 / 403), автоматически парсим свежий client_id из бандлов и повторяем запрос 1 раз
        if (status == 401 || status == 403) && allowClientIDRetry {
            if (try? await refreshClientID()) != nil {
                var cleanQuery = query.filter { $0.name != "client_id" }
                cleanQuery.append(URLQueryItem(name: "client_id", value: clientID))
                return try await executeRequest(
                    method: method,
                    path: path,
                    fullURLString: fullURLString,
                    query: cleanQuery,
                    body: body,
                    requiresAuth: requiresAuth,
                    allowClientIDRetry: false
                )
            }
        }

        // Если SoundCloud вернул 401 по oauth_token — пробуем тихо обновить oauth_token из WebKit-сессии (с refresh-cookies)
        if status == 401 && !oauthToken.isEmpty {
            let previousTok = oauthToken
            if let freshToken = await SoundCloudAuthSession.silentRefreshOAuthToken(previousToken: previousTok),
               freshToken != previousTok {
                persistRotatedTokenIfNeeded(freshToken)
                return try await executeRequest(
                    method: method,
                    path: path,
                    fullURLString: fullURLString,
                    query: query,
                    body: body,
                    requiresAuth: requiresAuth,
                    allowClientIDRetry: false
                )
            }
        }

        if status == 401 {
            throw SoundCloudAPIError.unauthorized
        }

        if status == 404 {
            throw SoundCloudAPIError.notFound(path ?? finalURL.path)
        }

        let bodyPreview = String(data: data.prefix(180), encoding: .utf8) ?? ""
        throw SoundCloudAPIError.httpError(status, bodyPreview)
    }
}
