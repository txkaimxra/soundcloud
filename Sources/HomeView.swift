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
                // Верхняя шапка «Главная» + круглый аватар профиля
                headerRow
                    .padding(.horizontal, 20)
                    .padding(.top, 8)

                // Подсказка входа, если OAuth-токен ещё не добавлен
                if !api.isAuthenticated {
                    onboardingBanner
                        .padding(.horizontal, 20)
                }

                // Баннер быстрого запуска «Любимые треки» (или офлайн-медиатеки)
                favoritesQuickLaunchCard
                    .padding(.horizontal, 20)

                // Горизонтальная карусель «Недавние плейлисты»
                if !api.playlists.isEmpty {
                    recentPlaylistsSection
                }

                // Секция «Похожие треки» / «Подобрано для вас»
                recommendationsSection
                    .padding(.horizontal, 20)

                FloatingBarsBottomSpacer()
            }
        }
        .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
        .navigationBarHidden(true)
        .refreshable {
            try? await api.bootstrapAllData()
        }
    }

    // MARK: - Заголовок с круглым аватаром профиля

    private var headerRow: some View {
        HStack(alignment: .center) {
            Text("Главная")
                .font(.system(size: 34, weight: .bold))
                .tracking(-0.4)
                .foregroundStyle(.primary)

            Spacer()

            Button(action: onOpenSettings) {
                if let avatarURL = api.currentUser?.highResAvatarURL {
                    ArtworkImageView(
                        url: avatarURL,
                        cornerRadius: 18,
                        placeholderIcon: "person.fill"
                    )
                    .frame(width: 36, height: 36)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                } else {
                    ZStack {
                        Circle()
                            .fill(theme.cardBackground(in: systemScheme))
                            .frame(width: 36, height: 36)
                        Image(systemName: "person.crop.circle.fill")
                            .font(.system(size: 24))
                            .foregroundStyle(theme.accentColor)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Открыть настройки и профиль")
        }
    }

    // MARK: - Приветственная карточка подключения аккаунта / прокси

    private var onboardingBanner: some View {
        Button(action: onOpenSettings) {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(theme.accentColor.opacity(0.15))
                        .frame(width: 44, height: 44)
                    Image(systemName: "key.radiowaves.forward.fill")
                        .font(.system(size: 19, weight: .semibold))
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
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(theme.cardBackground(in: systemScheme))
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Карточка быстрого запуска «Любимых треков»

    private var favoritesQuickLaunchCard: some View {
        let sourceTracks = !api.likedTracks.isEmpty ? api.likedTracks : cache.sortedOfflineTracks
        let isUsingOfflineFallback = api.likedTracks.isEmpty && !cache.sortedOfflineTracks.isEmpty
        let cardTitle = isUsingOfflineFallback ? "Скачанные треки" : "Любимые треки"
        let subtitle = sourceTracks.isEmpty
            ? "Ваши лайки из SoundCloud появятся здесь после входа"
            : "\(TimeFormatter.russianTrackCount(sourceTracks.count)) • Мгновенный микс"

        return NavigationLink {
            PlaylistDetailView(mode: isUsingOfflineFallback ? .offline : .liked)
        } label: {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [theme.accentColor, theme.accentColor.opacity(0.60)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 68, height: 68)

                        Image(systemName: isUsingOfflineFallback ? "arrow.down.circle.fill" : "heart.fill")
                            .font(.system(size: 30, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .shadow(color: theme.accentColor.opacity(0.32), radius: 10, x: 0, y: 5)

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
                }

                HStack(spacing: 10) {
                    Button {
                        guard let first = sourceTracks.first else {
                            onOpenSettings()
                            return
                        }
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        player.playTrack(first, in: sourceTracks, startShuffled: false)
                    } label: {
                        Label("Слушать", systemImage: "play.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 42)
                            .background(Capsule().fill(theme.accentColor))
                    }
                    .buttonStyle(.plain)

                    Button {
                        guard !sourceTracks.isEmpty else {
                            onOpenSettings()
                            return
                        }
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        player.playShuffled(tracks: sourceTracks)
                    } label: {
                        Label("Перемешать", systemImage: "shuffle")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(theme.accentColor)
                            .frame(maxWidth: .infinity)
                            .frame(height: 42)
                            .background(Capsule().fill(theme.accentColor.opacity(0.14)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(18)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(theme.cardBackground(in: systemScheme))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
                    )
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Карусель «Недавние плейлисты»

    private var recentPlaylistsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Недавние плейлисты")
                .font(.system(size: 22, weight: .bold))
                .tracking(-0.2)
                .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(api.playlists.prefix(12)) { playlist in
                        NavigationLink {
                            PlaylistDetailView(mode: .playlist(playlist))
                        } label: {
                            VStack(alignment: .leading, spacing: 7) {
                                ArtworkImageView(
                                    url: playlist.highResArtworkURL,
                                    cornerRadius: 14,
                                    placeholderIcon: "music.note.list"
                                )
                                .frame(width: 154, height: 154)

                                Text(playlist.displayTitle)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)

                                Text("\(playlist.authorName) • \(TimeFormatter.russianTrackCount(playlist.resolvedTrackCount))")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .frame(width: 154)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    // MARK: - Подборка «Похожие треки»

    private var recommendationsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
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
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(theme.accentColor)
                    }
                    .buttonStyle(.plain)
                }
            }

            if api.isLoadingLibrary && api.recommendedTracks.isEmpty {
                HStack {
                    Spacer()
                    ProgressView("Загружаем подборку…")
                        .padding(.vertical, 28)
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
                .padding(.vertical, 28)
            } else {
                VStack(spacing: 4) {
                    ForEach(api.recommendedTracks) { track in
                        TrackRowView(track: track, contextQueue: api.recommendedTracks)
                        Divider().opacity(0.4)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(theme.cardBackground(in: systemScheme))
                )
            }
        }
    }
}
