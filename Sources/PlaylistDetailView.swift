import SwiftUI

enum CollectionDetailMode: Hashable, Identifiable {
    case playlist(SCPlaylist)
    case liked
    case offline
    case artist(SCUser)

    var id: Int { syntheticID }

    var syntheticID: Int {
        switch self {
        case .playlist(let pl): return pl.id
        case .liked: return -1001
        case .offline: return -1002
        case .artist(let user): return -200000 - user.id
        }
    }

    var title: String {
        switch self {
        case .playlist(let pl): return pl.displayTitle
        case .liked: return "Любимые треки"
        case .offline: return "Скачанное"
        case .artist(let user): return user.username
        }
    }

    var authorSubtitle: String {
        switch self {
        case .playlist(let pl): return pl.authorName
        case .liked: return "Ваша коллекция лайков"
        case .offline: return "Доступно без интернета и прокси"
        case .artist(let user): return "\(TimeFormatter.compactCount(user.followersCount)) подписчиков"
        }
    }

    var coverURL: URL? {
        switch self {
        case .playlist(let pl): return pl.highResArtworkURL
        case .liked, .offline: return nil
        case .artist(let user): return user.highResAvatarURL
        }
    }
}

struct PlaylistDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var cache = OfflineCacheManager.shared
    @ObservedObject private var theme = ThemeManager.shared

    let mode: CollectionDetailMode

    @State private var loadedTracks: [SCTrack] = []
    @State private var isLoading: Bool = false
    @State private var errorMessage: String?
    @State private var filterQuery: String = ""
    @State private var showRenameAlert: Bool = false
    @State private var renameInput: String = ""
    @State private var customPlaylistTitle: String? = nil

    private var ownEditablePlaylist: SCPlaylist? {
        if case .playlist(let pl) = mode, let myID = api.currentUser?.id, pl.user?.id == myID {
            return pl
        }
        return nil
    }

    private var activeTracks: [SCTrack] {
        switch mode {
        case .liked:
            return api.likedTracks
        case .offline:
            return cache.sortedOfflineTracks
        case .playlist, .artist:
            return loadedTracks
        }
    }

    private var filteredTracks: [SCTrack] {
        let trimmed = filterQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return activeTracks }
        return activeTracks.filter {
            $0.displayTitle.lowercased().contains(trimmed) ||
            $0.artistName.lowercased().contains(trimmed)
        }
    }

    private var allCached: Bool {
        !activeTracks.isEmpty && activeTracks.allSatisfy { cache.isTrackCached($0.id) }
    }

    var body: some View {
        if case .artist(let artist) = mode {
            ArtistProfileView(artist: artist)
        } else if case .playlist(let pl) = mode, pl.isAlbum == true {
            ReleaseDetailView(target: .album(pl))
        } else {
            collectionListBody
        }
    }

    private var collectionListBody: some View {
        List {
            // Шапка плейлиста в стиле Apple Music iOS 26
            Section {
                headerHeroView
                    .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 16, trailing: 20))
                    .listRowSeparator(.hidden)
                    .listRowBackground(theme.backgroundColor(in: systemScheme))
            }

            if isLoading && activeTracks.isEmpty {
                Section {
                    HStack {
                        Spacer()
                        ProgressView("Загружаем треки…")
                            .padding(.vertical, 32)
                        Spacer()
                    }
                    .listRowSeparator(.hidden)
                    .listRowBackground(theme.backgroundColor(in: systemScheme))
                }
            } else if let errorMessage, activeTracks.isEmpty {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 28))
                            .foregroundStyle(.orange)
                        Text(errorMessage)
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("Повторить") {
                            Task { await loadCollectionIfNeeded(force: true) }
                        }
                        .font(.system(size: 15, weight: .semibold))
                        .buttonStyle(AppleMusicButtonStyle())
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                    .listRowSeparator(.hidden)
                    .listRowBackground(theme.backgroundColor(in: systemScheme))
                }
            } else if filteredTracks.isEmpty {
                Section {
                    VStack(spacing: 8) {
                        Image(systemName: "music.note")
                            .font(.system(size: 30))
                            .foregroundStyle(.secondary)
                        Text(filterQuery.isEmpty ? "Список треков пуст" : "Ничего не найдено по запросу «\(filterQuery)»")
                            .font(.system(size: 15))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
                    .listRowSeparator(.hidden)
                    .listRowBackground(theme.backgroundColor(in: systemScheme))
                }
            } else {
                Section {
                    ForEach(filteredTracks) { track in
                        TrackRowView(
                            track: track,
                            contextQueue: filteredTracks,
                            onRemoveFromPlaylist: ownEditablePlaylist.map { pl in
                                {
                                    Task {
                                        try? await api.removeTrack(trackID: track.id, fromPlaylist: pl.id)
                                        loadedTracks.removeAll { $0.id == track.id }
                                        player.showToast("Трек убран из плейлиста", icon: "minus.circle")
                                    }
                                }
                            }
                        )
                        .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16))
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 58 }
                        .listRowBackground(theme.backgroundColor(in: systemScheme))
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .contentMargins(.bottom, 24, for: .scrollContent)
        .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
        .toolbar(.visible, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $filterQuery, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Поиск в списке")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if mode != .offline && !activeTracks.isEmpty {
                    downloadAllToolbarButton
                }
                if case .playlist(let pl) = mode {
                    Menu {
                        if ownEditablePlaylist != nil {
                            Button {
                                renameInput = customPlaylistTitle ?? pl.displayTitle
                                showRenameAlert = true
                            } label: {
                                Label("Переименовать плейлист", systemImage: "pencil")
                            }

                            Button(role: .destructive) {
                                Task {
                                    try? await api.deletePlaylist(playlistID: pl.id)
                                    player.showToast("Плейлист удалён", icon: "trash")
                                    dismiss()
                                }
                            } label: {
                                Label("Удалить плейлист", systemImage: "trash")
                            }
                        } else {
                            let isSaved = api.isPlaylistSaved(pl)
                            Button(role: isSaved ? .destructive : nil) {
                                Task {
                                    let nowSaved = (try? await api.togglePlaylistLike(pl)) ?? false
                                    player.showToast(
                                        nowSaved ? "Добавлено в медиатеку" : "Удалено из медиатеки",
                                        icon: nowSaved ? "star.fill" : "trash"
                                    )
                                }
                            } label: {
                                Label(
                                    isSaved ? "Удалить из медиатеки" : "Добавить в медиатеку",
                                    systemImage: isSaved ? "trash" : "star"
                                )
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
        .alert("Переименовать плейлист", isPresented: $showRenameAlert) {
            TextField("Название плейлиста", text: $renameInput)
            Button("Сохранить") {
                if let pl = ownEditablePlaylist {
                    let clean = renameInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !clean.isEmpty else { return }
                    customPlaylistTitle = clean
                    Task {
                        try? await api.renamePlaylist(playlistID: pl.id, newTitle: clean)
                        player.showToast("Плейлист переименован", icon: "checkmark.circle.fill")
                    }
                }
            }
            Button("Отмена", role: .cancel) {}
        }
        .task {
            await loadCollectionIfNeeded(force: false)
        }
        .refreshable {
            await loadCollectionIfNeeded(force: true)
        }
    }

    // MARK: - Центральная обложка 220x220 + Liquid Glass кнопки «Слушать», «Перемешать», «Скачать всё»

    private var headerHeroView: some View {
        VStack(spacing: 14) {
            Group {
                switch mode {
                case .liked:
                    ZStack {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [theme.accentColor, theme.accentColor.opacity(0.52)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                        Image(systemName: "heart.fill")
                            .font(.system(size: 74, weight: .bold))
                            .foregroundStyle(.white)
                    }
                case .offline:
                    ZStack {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [Color(hex: 0x34C759), Color(hex: 0x007AFF)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 74, weight: .bold))
                            .foregroundStyle(.white)
                    }
                case .artist(let user):
                    ArtistAvatarView(
                        url: user.highResAvatarURL,
                        name: user.username,
                        size: 200
                    )
                case .playlist:
                    ArtworkImageView(
                        url: mode.coverURL ?? activeTracks.first?.highResArtworkURL,
                        cornerRadius: 16,
                        placeholderIcon: "music.note.list"
                    )
                }
            }
            .frame(width: 220, height: 220)
            .shadow(color: Color.black.opacity(0.22), radius: 22, x: 0, y: 10)
            .padding(.top, 4)

            VStack(spacing: 4) {
                Text(customPlaylistTitle ?? mode.title)
                    .font(.system(size: 22, weight: .bold))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)

                Text(mode.authorSubtitle)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(theme.accentColor)

                Text(TimeFormatter.russianTrackCount(activeTracks.count))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Button {
                    guard let first = filteredTracks.first else { return }
                    player.playTrack(first, in: filteredTracks, startShuffled: false)
                } label: {
                    Label("Слушать", systemImage: "play.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(Capsule().fill(theme.accentColor))
                }
                .buttonStyle(AppleMusicButtonStyle())
                .disabled(filteredTracks.isEmpty)

                Button {
                    guard !filteredTracks.isEmpty else { return }
                    player.playShuffled(tracks: filteredTracks)
                } label: {
                    Label("Перемешать", systemImage: "shuffle")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(theme.accentColor)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .interactiveGlassCapsule()
                }
                .buttonStyle(AppleMusicButtonStyle())
                .disabled(filteredTracks.isEmpty)
            }
            .padding(.top, 4)

            if mode != .offline && !activeTracks.isEmpty {
                if let batchProgress = cache.activePlaylistProgress[mode.syntheticID] {
                    VStack(spacing: 6) {
                        ProgressView(value: batchProgress)
                            .tint(theme.accentColor)
                        Text("Скачивание офлайн: \(Int(batchProgress * 100))%")
                            .font(.system(size: 12, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 4)
                } else {
                    Button {
                        Task {
                            await cache.downloadPlaylist(playlistId: mode.syntheticID, tracks: activeTracks)
                        }
                    } label: {
                        Label(
                            allCached ? "Все треки скачаны офлайн" : "Скачать всё для офлайна",
                            systemImage: allCached ? "checkmark.circle.fill" : "arrow.down.circle"
                        )
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(allCached ? Color.secondary : theme.accentColor)
                        .padding(.horizontal, 16)
                        .frame(height: 36)
                        .interactiveGlassCapsule()
                    }
                    .buttonStyle(AppleMusicButtonStyle())
                    .disabled(allCached)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var downloadAllToolbarButton: some View {
        Button {
            Task {
                await cache.downloadPlaylist(playlistId: mode.syntheticID, tracks: activeTracks)
            }
        } label: {
            if cache.activePlaylistProgress[mode.syntheticID] != nil {
                ProgressView()
            } else {
                Image(systemName: allCached ? "checkmark.circle.fill" : "arrow.down.circle")
                    .foregroundStyle(theme.accentColor)
            }
        }
        .disabled(allCached || cache.activePlaylistProgress[mode.syntheticID] != nil)
    }

    private func loadCollectionIfNeeded(force: Bool) async {
        switch mode {
        case .liked:
            if force || api.likedTracks.isEmpty {
                _ = try? await api.fetchLikes()
            }
        case .offline:
            cache.recalculateCacheSize()
        case .playlist(let pl):
            if !force && !loadedTracks.isEmpty { return }
            if let inline = pl.tracks, !inline.isEmpty, inline.allSatisfy(\.isHydrated), !force {
                loadedTracks = inline
                return
            }
            isLoading = true
            errorMessage = nil
            do {
                loadedTracks = try await api.fetchPlaylistTracks(playlistID: pl.id)
            } catch {
                errorMessage = error.localizedDescription
            }
            isLoading = false
        case .artist(let user):
            if !force && !loadedTracks.isEmpty { return }
            isLoading = true
            errorMessage = nil
            do {
                loadedTracks = try await api.fetchArtistTracks(userID: user.id)
            } catch {
                errorMessage = error.localizedDescription
            }
            isLoading = false
        }
    }
}
