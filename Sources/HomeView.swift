import SwiftUI
import UIKit

/// Экран «Главная» в оригинальном стиле Apple Music iOS 26 / iOS 27:
/// Крупные редакционные карточки «Лучшее для вас» (Top Picks) с живыми обложками и мягкой тонированной подложкой,
/// полка «Недавно добавленное» и горизонтальные страницы по 4 трека «Подобрано для вас» на чистых 120Hz.
struct HomeView: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var cache = OfflineCacheManager.shared
    @ObservedObject private var theme = ThemeManager.shared
    @ObservedObject private var connect = RemoteConnectManager.shared
    @ObservedObject private var chat = CloudXChatManager.shared

    let onOpenSettings: () -> Void
    var onOpenConnect: (() -> Void)? = nil
    var onOpenChat: (() -> Void)? = nil

    private let heroCardWidth: CGFloat = 258
    private let heroCardHeight: CGFloat = 328

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 28) {
                headerRow
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                if !api.isAuthenticated {
                    onboardingBanner
                        .padding(.horizontal, 16)
                }

                // 1. «Лучшее для вас» (фирменная карусель высоких карточек Apple Music Top Picks)
                topPicksCarouselSection

                // 2. «Недавно добавленное» (квадратные обложки плейлистов 156×156)
                if !api.playlists.isEmpty {
                    recentPlaylistsSection
                }

                // 3. «Подобрано для вас» (горизонтальные страницы по 4 строки треков как в Apple Music iOS 27)
                forYouPagedTracksSection
            }
            .padding(.bottom, 12)
        }
        .contentMargins(.bottom, 24, for: .scrollContent)
        .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .refreshable {
            try? await api.bootstrapAllData()
        }
    }

    // MARK: - Верхняя шапка «Главная» + кнопка Connect + аватар профиля

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 10) {
            Text("Главная")
                .font(.system(size: 34, weight: .bold))
                .tracking(-0.4)
                .foregroundStyle(.primary)

            Spacer()

            if let onOpenChat {
                Button(action: onOpenChat) {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "bubble.left.and.bubble.right.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 36, height: 36)
                            .glassEffect(.regular.interactive(), in: Circle())

                        if chat.hasUnread {
                            Circle()
                                .fill(theme.accentColor)
                                .frame(width: 8, height: 8)
                                .offset(x: 0, y: 1)
                        }
                    }
                }
                .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.90))
                .accessibilityLabel("Сообщения Cloud X")
            }

            if let onOpenConnect {
                Button(action: onOpenConnect) {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: connect.isControllingRemote ? "desktopcomputer" : "airplayaudio")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(connect.isControllingRemote ? Color.green : .primary)
                            .frame(width: 36, height: 36)
                            .glassEffect(.regular.interactive(), in: Circle())

                        if connect.hasOnlinePC {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 8, height: 8)
                                .offset(x: 0, y: 1)
                        }
                    }
                }
                .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.90))
                .accessibilityLabel("Устройства Cloud X Connect")
            }

            Button(action: onOpenSettings) {
                if let user = api.currentUser {
                    ArtistAvatarView(
                        url: user.highResAvatarURL,
                        name: user.displayName,
                        size: 36
                    )
                } else {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(theme.accentColor)
                        .frame(width: 36, height: 36)
                }
            }
            .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.90))
            .accessibilityLabel("Открыть настройки и профиль")
        }
    }

    // MARK: - Ненавязчивая плашка входа, если токен ещё не задан

    private var onboardingBanner: some View {
        Button(action: onOpenSettings) {
            HStack(spacing: 14) {
                Image(systemName: "person.badge.key.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(theme.accentColor)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(theme.accentColor.opacity(0.14)))

                VStack(alignment: .leading, spacing: 2) {
                    Text("Войдите в Cloud X")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text("Войдите через SoundCloud в настройках для синхронизации медиатеки и ПК.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(theme.cardBackground(in: systemScheme))
            )
        }
        .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.98))
    }

    // MARK: - 1. Фирменная карусель Apple Music iOS 26/27 «Лучшее для вас» (Top Picks)

    private var topPicksCarouselSection: some View {
        let likedSource = !api.likedTracks.isEmpty ? api.likedTracks : cache.sortedOfflineTracks
        let isOfflineFallback = api.likedTracks.isEmpty && !cache.sortedOfflineTracks.isEmpty
        let stationTracks = buildPersonalStationQueue()

        return VStack(alignment: .leading, spacing: 12) {
            Text("Лучшее для вас")
                .font(.system(size: 22, weight: .bold))
                .tracking(-0.25)
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    // Карточка 1: Любимые треки (живой 2×2 коллаж обложек как в Apple Music Favorites Mix)
                    favoritesHeroCard(tracks: likedSource, isOfflineFallback: isOfflineFallback)

                    // Карточка 2: Персональная станция пользователя (Apple Music Personal Station)
                    personalStationHeroCard(tracks: stationTracks)

                    // Карточка 3: Свежий релиз из Потока (если есть)
                    if let freshTrack = api.streamItems.compactMap(\.track).first {
                        freshReleaseHeroCard(track: freshTrack)
                    }

                    // Карточки 4+: Плейлисты пользователя
                    ForEach(api.playlists.prefix(3)) { playlist in
                        playlistHeroCard(playlist: playlist)
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, 16)
            }
            .scrollTargetBehavior(.viewAligned)
        }
    }

    private func favoritesHeroCard(tracks: [SCTrack], isOfflineFallback: Bool) -> some View {
        let coverTracks = Array(tracks.filter { $0.highResArtworkURL != nil }.prefix(4))
        let title = isOfflineFallback ? "Скачанное" : "Любимые треки"
        let subtitle = tracks.isEmpty
            ? "Ваша коллекция"
            : TimeFormatter.russianTrackCount(tracks.count)

        return VStack(alignment: .leading, spacing: 6) {
            Text(isOfflineFallback ? "Офлайн-коллекция" : "Избранное")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            ZStack(alignment: .bottom) {
                Button {
                    if tracks.isEmpty {
                        onOpenSettings()
                    } else {
                        AppRouter.shared.navigateFromAnywhere(.collection(isOfflineFallback ? .offline : .liked))
                    }
                } label: {
                    ZStack(alignment: .bottom) {
                        // Верхняя визуальная часть: 2×2 мозаика обложек или чистый градиент Apple Music
                        Group {
                            if coverTracks.count >= 4 {
                                VStack(spacing: 0) {
                                    HStack(spacing: 0) {
                                        ArtworkImageView(url: coverTracks[0].highResArtworkURL, trackId: coverTracks[0].id, cornerRadius: 0)
                                            .frame(width: heroCardWidth / 2, height: heroCardWidth / 2)
                                            .clipped()
                                        ArtworkImageView(url: coverTracks[1].highResArtworkURL, trackId: coverTracks[1].id, cornerRadius: 0)
                                            .frame(width: heroCardWidth / 2, height: heroCardWidth / 2)
                                            .clipped()
                                    }
                                    HStack(spacing: 0) {
                                        ArtworkImageView(url: coverTracks[2].highResArtworkURL, trackId: coverTracks[2].id, cornerRadius: 0)
                                            .frame(width: heroCardWidth / 2, height: heroCardWidth / 2)
                                            .clipped()
                                        ArtworkImageView(url: coverTracks[3].highResArtworkURL, trackId: coverTracks[3].id, cornerRadius: 0)
                                            .frame(width: heroCardWidth / 2, height: heroCardWidth / 2)
                                            .clipped()
                                    }
                                    Spacer(minLength: 0)
                                }
                            } else if let firstCover = coverTracks.first {
                                ArtworkImageView(url: firstCover.highResArtworkURL, trackId: firstCover.id, cornerRadius: 0)
                                    .frame(width: heroCardWidth, height: heroCardHeight)
                                    .clipped()
                            } else {
                                LinearGradient(
                                    colors: [theme.accentColor, Color(red: 0.14, green: 0.10, blue: 0.24)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                                .overlay {
                                    Image(systemName: "heart.fill")
                                        .font(.system(size: 64, weight: .bold))
                                        .foregroundStyle(.white.opacity(0.26))
                                        .offset(y: -26)
                                }
                            }
                        }
                        .frame(width: heroCardWidth, height: heroCardHeight)

                        // Фирменная нижняя тонированная подложка Apple Music (плавное растворение)
                        heroFooterOverlay(
                            title: title,
                            subtitle: subtitle,
                            tint: Color(red: 0.12, green: 0.11, blue: 0.16)
                        )
                    }
                    .frame(width: heroCardWidth, height: heroCardHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )
                }
                .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.97))

                // Круглая кнопка быстрого запуска поверх угла карточки
                if !tracks.isEmpty {
                    heroCornerPlayButton {
                        if let first = tracks.first {
                            player.playTrack(first, in: tracks)
                        }
                    }
                }
            }
        }
        .frame(width: heroCardWidth)
    }

    private func personalStationHeroCard(tracks: [SCTrack]) -> some View {
        let userName = api.currentUser?.displayName ?? "Для вас"
        let seedArt = api.recommendedTracks.first?.highResArtworkURL ?? api.currentUser?.highResAvatarURL

        return VStack(alignment: .leading, spacing: 6) {
            Text("Персональная станция")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            ZStack(alignment: .bottom) {
                Button {
                    guard !tracks.isEmpty else {
                        onOpenSettings()
                        return
                    }
                    player.playShuffled(tracks: tracks)
                } label: {
                    ZStack(alignment: .bottom) {
                        LinearGradient(
                            colors: [
                                theme.accentColor.opacity(0.92),
                                Color(red: 0.34, green: 0.11, blue: 0.38),
                                Color(red: 0.09, green: 0.08, blue: 0.14)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        .overlay {
                            ZStack {
                                Circle()
                                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                                    .frame(width: 196, height: 196)
                                Circle()
                                    .strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
                                    .frame(width: 146, height: 146)

                                if let seedArt {
                                    ArtworkImageView(url: seedArt, cornerRadius: 52, placeholderIcon: "waveform")
                                        .frame(width: 104, height: 104)
                                        .clipShape(Circle())
                                        .shadow(color: .black.opacity(0.32), radius: 14, y: 6)
                                } else {
                                    Image(systemName: "dot.radiowaves.left.and.right")
                                        .font(.system(size: 46, weight: .semibold))
                                        .foregroundStyle(.white.opacity(0.88))
                                }
                            }
                            .offset(y: -34)
                        }
                        .frame(width: heroCardWidth, height: heroCardHeight)

                        heroFooterOverlay(
                            title: "Станция \(userName)",
                            subtitle: "Бесконечный микс по вашим вкусам",
                            tint: Color(red: 0.11, green: 0.08, blue: 0.15)
                        )
                    }
                    .frame(width: heroCardWidth, height: heroCardHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )
                }
                .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.97))

                if !tracks.isEmpty {
                    heroCornerPlayButton {
                        player.playShuffled(tracks: tracks)
                    }
                }
            }
        }
        .frame(width: heroCardWidth)
    }

    private func freshReleaseHeroCard(track: SCTrack) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Свежий релиз")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            ZStack(alignment: .bottom) {
                Button {
                    AppRouter.shared.navigateFromAnywhere(.release(.single(track, resolveParentAlbum: true)))
                } label: {
                    ZStack(alignment: .bottom) {
                        ArtworkImageView(
                            url: track.highResArtworkURL,
                            trackId: track.id,
                            cornerRadius: 0
                        )
                        .frame(width: heroCardWidth, height: heroCardHeight)
                        .clipped()

                        heroFooterOverlay(
                            title: track.displayTitle,
                            subtitle: track.artistName,
                            tint: Color(red: 0.10, green: 0.10, blue: 0.12)
                        )
                    }
                    .frame(width: heroCardWidth, height: heroCardHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )
                }
                .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.97))

                heroCornerPlayButton {
                    let streamQueue = api.streamItems.compactMap(\.track)
                    player.playTrack(track, in: streamQueue.isEmpty ? [track] : streamQueue)
                }
            }
        }
        .frame(width: heroCardWidth)
    }

    private func playlistHeroCard(playlist: SCPlaylist) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(playlist.isAlbumRelease ? "Альбом" : "Плейлист")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            ZStack(alignment: .bottom) {
                Button {
                    if playlist.isAlbumRelease {
                        AppRouter.shared.navigateFromAnywhere(.release(.album(playlist)))
                    } else {
                        AppRouter.shared.navigateFromAnywhere(.collection(.playlist(playlist)))
                    }
                } label: {
                    ZStack(alignment: .bottom) {
                        ArtworkImageView(
                            url: playlist.highResArtworkURL,
                            cornerRadius: 0,
                            placeholderIcon: "music.note.list"
                        )
                        .frame(width: heroCardWidth, height: heroCardHeight)
                        .clipped()

                        heroFooterOverlay(
                            title: playlist.displayTitle,
                            subtitle: "\(playlist.authorName) • \(TimeFormatter.russianTrackCount(playlist.resolvedTrackCount))",
                            tint: Color(red: 0.10, green: 0.10, blue: 0.13)
                        )
                    }
                    .frame(width: heroCardWidth, height: heroCardHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )
                }
                .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.97))

                if let tracks = playlist.tracks, let first = tracks.first {
                    heroCornerPlayButton {
                        player.playTrack(first, in: tracks)
                    }
                }
            }
        }
        .frame(width: heroCardWidth)
    }

    private func heroFooterOverlay(title: String, subtitle: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.trailing, 44)

            Text(subtitle)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(Color.white.opacity(0.74))
                .lineLimit(1)
                .padding(.trailing, 44)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.bottom, 15)
        .padding(.top, 42)
        .background(
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: tint.opacity(0.72), location: 0.42),
                    .init(color: tint.opacity(0.96), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    private func heroCornerPlayButton(action: @escaping () -> Void) -> some View {
        HStack {
            Spacer()
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                action()
            } label: {
                Image(systemName: "play.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .offset(x: 1)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.white.opacity(0.22)))
                    .glassEffect(.clear.interactive(), in: Circle())
            }
            .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.88))
        }
        .padding(.trailing, 14)
        .padding(.bottom, 14)
    }

    private func buildPersonalStationQueue() -> [SCTrack] {
        var combined: [SCTrack] = []
        var seen = Set<Int>()
        for tr in (api.recommendedTracks + api.likedTracks + api.streamItems.compactMap(\.track)) {
            if !seen.contains(tr.id) {
                seen.insert(tr.id)
                combined.append(tr)
            }
            if combined.count >= 45 { break }
        }
        return combined
    }

    // MARK: - 2. Полка «Недавно добавленное» (квадратные обложки 156×156 как в Apple Music)

    private var recentPlaylistsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Недавно добавленное")
                .font(.system(size: 22, weight: .bold))
                .tracking(-0.25)
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(api.playlists.prefix(12)) { playlist in
                        NavigationLink {
                            PlaylistDetailView(mode: .playlist(playlist))
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ArtworkImageView(
                                    url: playlist.highResArtworkURL,
                                    cornerRadius: 12,
                                    placeholderIcon: "music.note.list"
                                )
                                .frame(width: 156, height: 156)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(playlist.displayTitle)
                                        .font(.system(size: 14, weight: .regular))
                                        .lineSpacing(1)
                                        .foregroundStyle(.primary)
                                        .multilineTextAlignment(.leading)
                                        .lineLimit(2)

                                    Text(playlist.authorName)
                                        .font(.system(size: 13, weight: .regular))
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

    // MARK: - 3. «Подобрано для вас» — горизонтальные страницы по 4 трека в стиле Apple Music iOS 27

    private var forYouPagedTracksSection: some View {
        let tracks = Array(api.recommendedTracks.prefix(20))
        let pages: [[SCTrack]] = stride(from: 0, to: tracks.count, by: 4).map { start in
            Array(tracks[start..<min(start + 4, tracks.count)])
        }
        let pageWidth = max(290, UIScreen.main.bounds.width - 40)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(api.isAuthenticated ? "Подобрано для вас" : "Популярное сейчас")
                    .font(.system(size: 22, weight: .bold))
                    .tracking(-0.25)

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

            if api.isLoadingLibrary && tracks.isEmpty {
                HStack {
                    Spacer()
                    ProgressView("Загружаем рекомендации…")
                        .padding(.vertical, 28)
                    Spacer()
                }
            } else if pages.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text(api.lastErrorMessage ?? "Рекомендации появятся после загрузки вашей медиатеки.")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                    if api.lastErrorMessage != nil {
                        HStack(spacing: 12) {
                            Button("Повторить") {
                                Task { try? await api.bootstrapAllData() }
                            }
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(theme.accentColor)

                            Button("Открыть настройки") {
                                onOpenSettings()
                            }
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(Array(pages.enumerated()), id: \.offset) { _, pageTracks in
                            VStack(spacing: 0) {
                                ForEach(Array(pageTracks.enumerated()), id: \.element.id) { idx, track in
                                    TrackRowView(track: track, contextQueue: api.recommendedTracks)
                                    if idx < pageTracks.count - 1 {
                                        Divider().padding(.leading, 58)
                                    }
                                }
                            }
                            .frame(width: pageWidth)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, 16)
                }
                .scrollTargetBehavior(.viewAligned)
            }
        }
    }
}
