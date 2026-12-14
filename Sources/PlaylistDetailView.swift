import SwiftUI

enum CollectionDetailMode: Hashable {
    case playlist(SCPlaylist)
    case liked
    case offline
    case artist(SCUser)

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
        List {
            // Шапка плейлиста в стиле Apple Music iOS 26
            Section {
                headerHeroView
                    .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 16, trailing: 20))
                    .listRowSeparator(.hidden)
                    .listRowBackground(theme.backgroundColor(in: systemScheme))
            }

            // Поле быстрого фильтра внутри плейлиста
            if !activeTracks.isEmpty {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.secondary)
                        TextField("Фильтр по названию или артисту", text: $filterQuery)
                            .font(.system(size: 15))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        if !filterQuery.isEmpty {
                            Button {
                                filterQuery = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 38)
                    .background(
                        Capsule().fill(theme.cardBackground(in: systemScheme))
                    )
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 10, trailing: 20))
                    .listRowSeparator(.hidden)
                    .listRowBackground(theme.backgroundColor(in: systemScheme))
                }
            }

            // Состояние загрузки / ошибки / список треков со свайпами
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
                        TrackRowView(track: track, contextQueue: filteredTracks)
                            .listRowInsets(EdgeInsets(top: 2, leading: 20, bottom: 2, trailing: 16))
                            .listRowBackground(theme.backgroundColor(in: systemScheme))
                    }
                }
            }

            FloatingBarsBottomSpacer()
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if mode != .offline && !activeTracks.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    downloadAllToolbarButton
                }
            }
        }
        .task {
            await loadCollectionIfNeeded(force: false)
        }
        .refreshable {
            await loadCollectionIfNeeded(force: true)
        }
    }

    // MARK: - Центральная обложка 220x220 + кнопки «Слушать», «Перемешать» и «Скачать всё»

    private var headerHeroView: some View {
        VStack(spacing: 14) {
            // Крупная обложка по центру (220x220, скругление 16pt)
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
                case .playlist, .artist:
                    ArtworkImageView(
                        url: mode.coverURL ?? activeTracks.first?.highResArtworkURL,
                        cornerRadius: 16,
                        placeholderIcon: "music.note.list"
                    )
                }
            }
            .frame(width: 220, height: 220)
            .shadow(color: Color.black.opacity(0.22), radius: 20, x: 0, y: 10)
            .padding(.top, 4)

            // Заголовок и автор
            VStack(spacing: 4) {
                Text(mode.title)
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

            // Капсульные кнопки «Слушать» и «Перемешать»
            HStack(spacing: 12) {
                Button {
                    guard let first = filteredTracks.first else { return }
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    player.playTrack(first, in: filteredTracks, startShuffled: false)
                } label: {
                    Label("Слушать", systemImage: "play.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(Capsule().fill(theme.accentColor))
                }
                .buttonStyle(.plain)
                .disabled(filteredTracks.isEmpty)

                Button {
                    guard !filteredTracks.isEmpty else { return }
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    player.playShuffled(tracks: filteredTracks)
                } label: {
                    Label("Перемешать", systemImage: "shuffle")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(theme.accentColor)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(Capsule().fill(theme.cardBackground(in: systemScheme)))
                }
                .buttonStyle(.plain)
                .disabled(filteredTracks.isEmpty)
            }
            .padding(.top, 4)

            // Кнопка «Скачать всё» с индикатором прогресса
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
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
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
                        .background(Capsule().fill(theme.cardBackground(in: systemScheme)))
                    }
                    .buttonStyle(.plain)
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
