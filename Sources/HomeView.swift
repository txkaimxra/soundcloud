import SwiftUI

struct HomeView: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var cache = OfflineCacheManager.shared
    @ObservedObject private var theme = ThemeManager.shared

    let onOpenSettings: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                // Шапка «Главная» на одной оси с аватаром профиля (36pt), без пустого зазора сверху
                HStack(alignment: .center, spacing: 12) {
                    Text("Главная")
                        .font(.system(size: 34, weight: .bold, design: .default))
                        .tracking(-0.4)
                        .foregroundStyle(.primary)

                    Spacer()

                    Button(action: onOpenSettings) {
                        if let user = api.currentUser {
                            ArtistAvatarView(
                                url: user.highResAvatarURL,
                                name: user.displayName,
                                size: 36
                            )
                        } else {
                            Image(systemName: "person.crop.circle.fill")
                                .font(.system(size: 26))
                                .foregroundStyle(theme.accentColor)
                                .frame(width: 36, height: 36)
                        }
                    }
                    .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.90))
                    .accessibilityLabel("Открыть настройки и профиль")
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                // Подсказка входа, если OAuth-токен ещё не добавлен
                if !api.isAuthenticated {
                    onboardingBanner
                        .padding(.horizontal, 16)
                }

                // Крупная карточка быстрого запуска «Любимые треки» (скругление 20pt)
                favoritesQuickLaunchCard
                    .padding(.horizontal, 16)

                // Горизонтальная карусель «Недавние плейлисты» (обложки 14pt)
                if !api.playlists.isEmpty {
                    recentPlaylistsSection
                }

                // Чистый список «Похожие треки» в стиле Apple Music
                recommendationsSection
            }
        }
        .contentMargins(.bottom, 130, for: .scrollContent)
        .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .refreshable {
            try? await api.bootstrapAllData()
        }
    }

    // MARK: - Приветственная карточка подключения аккаунта / прокси

    private var onboardingBanner: some View {
        Button(action: onOpenSettings) {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(theme.accentColor.opacity(0.16))
                        .frame(width: 44, height: 44)
                    Image(systemName: "key.radiowaves.forward.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(theme.accentColor)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("Подключите аккаунт SoundCloud")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text("Добавьте oauth_token и при необходимости включите SOCKS5/HTTP прокси в настройках.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(theme.cardBackground(in: systemScheme))
            )
        }
        .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.97))
    }

    // MARK: - Карточка быстрого запуска «Любимых треков»

    private var favoritesQuickLaunchCard: some View {
        let sourceTracks = !api.likedTracks.isEmpty ? api.likedTracks : cache.sortedOfflineTracks
        let isUsingOfflineFallback = api.likedTracks.isEmpty && !cache.sortedOfflineTracks.isEmpty
        let cardTitle = isUsingOfflineFallback ? "Скачанные треки" : "Любимые треки"
        let subtitle = sourceTracks.isEmpty
            ? "Ваши лайки из SoundCloud появятся здесь после входа"
            : "\(TimeFormatter.russianTrackCount(sourceTracks.count)) • Мгновенный микс"

        return VStack(alignment: .leading, spacing: 16) {
            NavigationLink {
                PlaylistDetailView(mode: isUsingOfflineFallback ? .offline : .liked)
            } label: {
                HStack(alignment: .center, spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [theme.accentColor, theme.accentColor.opacity(0.62)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 68, height: 68)

                        Image(systemName: isUsingOfflineFallback ? "arrow.down.circle.fill" : "heart.fill")
                            .font(.system(size: 30, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .shadow(color: theme.accentColor.opacity(0.28), radius: 10, x: 0, y: 5)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("БЫСТРЫЙ ЗАПУСК")
                            .font(.system(size: 11, weight: .bold))
                            .tracking(0.6)
                            .foregroundStyle(theme.accentColor)

                        Text(cardTitle)
                            .font(.system(size: 21, weight: .bold))
                            .foregroundStyle(.primary)

                        Text(subtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }

                    Spacer()

                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.98))

            HStack(spacing: 10) {
                Button {
                    guard let first = sourceTracks.first else {
                        onOpenSettings()
                        return
                    }
                    player.playTrack(first, in: sourceTracks, startShuffled: false)
                } label: {
                    Label("Слушать", systemImage: "play.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(Capsule().fill(theme.accentColor))
                }
                .buttonStyle(AppleMusicButtonStyle())

                Button {
                    guard !sourceTracks.isEmpty else {
                        onOpenSettings()
                        return
                    }
                    player.playShuffled(tracks: sourceTracks)
                } label: {
                    Label("Перемешать", systemImage: "shuffle")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(theme.accentColor)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .interactiveGlassCapsule()
                }
                .buttonStyle(AppleMusicButtonStyle())
            }
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(theme.cardBackground(in: systemScheme))
        )
    }

    // MARK: - Карусель «Недавние плейлисты»

    private var recentPlaylistsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Недавние плейлисты")
                .font(.system(size: 22, weight: .bold))
                .tracking(-0.2)
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(api.playlists.prefix(12)) { playlist in
                        NavigationLink {
                            PlaylistDetailView(mode: .playlist(playlist))
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ArtworkImageView(
                                    url: playlist.highResArtworkURL,
                                    cornerRadius: 14,
                                    placeholderIcon: "music.note.list"
                                )
                                .frame(width: 156, height: 156)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(playlist.displayTitle)
                                        .font(.system(size: 15, weight: .regular))
                                        .lineSpacing(1)
                                        .foregroundStyle(.primary)
                                        .multilineTextAlignment(.leading)
                                        .lineLimit(2)

                                    Text(playlist.authorName)
                                        .font(.system(size: 15, weight: .regular))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .frame(width: 156, alignment: .leading)
                        }
                        .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.96))
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    // MARK: - Чистый список «Похожие треки» в стиле Apple Music (Divider padding 76pt, без серой рамки)

    private var recommendationsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(api.isAuthenticated ? "Похожие треки" : "Популярное сейчас")
                    .font(.system(size: 22, weight: .bold))
                    .tracking(-0.2)

                Spacer()

                if !api.recommendedTracks.isEmpty {
                    Button {
                        if let first = api.recommendedTracks.first {
                            player.playTrack(first, in: api.recommendedTracks)
                        }
                    } label: {
                        Text("Слушать все")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(theme.accentColor)
                    }
                    .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.94))
                }
            }
            .padding(.horizontal, 16)

            if api.isLoadingLibrary && api.recommendedTracks.isEmpty {
                HStack {
                    Spacer()
                    ProgressView("Загружаем подборку…")
                        .padding(.vertical, 32)
                    Spacer()
                }
            } else if api.recommendedTracks.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary)
                    Text("Рекомендации появятся после загрузки треков")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(api.recommendedTracks.enumerated()), id: \.element.id) { index, track in
                        TrackRowView(track: track, contextQueue: api.recommendedTracks)
                            .padding(.horizontal, 16)

                        if index < api.recommendedTracks.count - 1 {
                            Divider()
                                .padding(.leading, 76) // 16pt отступ + 48pt обложка + 12pt интервал
                        }
                    }
                }
            }
        }
    }
}
