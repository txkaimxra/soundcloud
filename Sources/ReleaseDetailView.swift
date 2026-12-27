import SwiftUI
import UIKit

enum ReleaseDetailTarget: Hashable, Identifiable {
    case album(SCPlaylist)
    case single(SCTrack, resolveParentAlbum: Bool = true)

    var id: String {
        switch self {
        case .album(let pl): return "album_\(pl.id)"
        case .single(let tr, _): return "single_\(tr.id)"
        }
    }
}

/// Эталонная страница альбома или сингла в стиле Apple Music iOS 26:
/// Крупная обложка по центру, кликабельное имя артиста, 3 кнопки (Перемешать / Воспроизвести / Скачать),
/// нумерованный треклист, футер с датой релиза и «Ещё от <Артист>».
struct ReleaseDetailView: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var cache = OfflineCacheManager.shared
    @ObservedObject private var theme = ThemeManager.shared

    let target: ReleaseDetailTarget
    var showCloseButton: Bool = false
    var onClose: (() -> Void)? = nil

    @State private var resolvedAlbum: SCPlaylist?
    @State private var hydratedTrack: SCTrack?
    @State private var tracks: [SCTrack] = []
    @State private var isLoadingTracks: Bool = false
    @State private var moreAlbums: [SCPlaylist] = []
    @State private var moreSingles: [SCTrack] = []
    @State private var shareSheetItem: ShareSheetItem?
    @State private var trackForPlaylistSheet: SCTrack?

    private var isSavedInLibrary: Bool {
        api.isReleaseInLibrary(album: activeAlbum, singleTrack: primaryTrack)
    }

    private var primaryTrack: SCTrack? {
        if let hydratedTrack { return hydratedTrack }
        if case .single(let tr, _) = target { return tr }
        return tracks.first
    }

    private var activeAlbum: SCPlaylist? {
        if let resolvedAlbum { return resolvedAlbum }
        if case .album(let pl) = target { return pl }
        return nil
    }

    private var artistUser: SCUser? {
        activeAlbum?.user ?? primaryTrack?.user
    }

    private var displayTitle: String {
        if let album = activeAlbum {
            return album.displayTitle
        }
        return primaryTrack?.displayTitle ?? "Релиз"
    }

    private var artworkURL: URL? {
        activeAlbum?.highResArtworkURL ?? primaryTrack?.highResArtworkURL
    }

    private var releaseDate: Date? {
        activeAlbum?.effectiveReleaseDate ?? primaryTrack?.effectiveReleaseDate
    }

    private var genreText: String? {
        let g = (activeAlbum?.genre ?? primaryTrack?.genre)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (g?.isEmpty == false) ? g : nil
    }

    private var totalDurationSeconds: TimeInterval {
        if !tracks.isEmpty {
            return tracks.reduce(0) { $0 + ($1.realTrackDurationSeconds > 0 ? $1.realTrackDurationSeconds : $1.durationSeconds) }
        }
        if let durMs = activeAlbum?.duration, durMs > 0 {
            return Double(durMs) / 1000.0
        }
        return primaryTrack?.realTrackDurationSeconds ?? 0
    }

    private var syntheticCollectionID: Int {
        if let album = activeAlbum { return album.id }
        return -(primaryTrack?.id ?? 1)
    }

    private var allCached: Bool {
        !tracks.isEmpty && tracks.allSatisfy { cache.isTrackCached($0.id) }
    }

    private var metadataLine: String {
        var parts: [String] = []
        if let g = genreText { parts.append(g) }
        if let date = releaseDate { parts.append(TimeFormatter.yearString(date)) }
        parts.append(activeAlbum != nil ? "Альбом" : "Сингл")
        return parts.joined(separator: " • ")
    }

    var body: some View {
        let isDark = theme.isDark(in: systemScheme)
        let bgColor = theme.backgroundColor(in: systemScheme)

        ScrollView(showsIndicators: false) {
            VStack(spacing: 0) {
                // Шапка релиза (обложка 236×236, название, кликабельный артист, метаданные, 3 кнопки)
                VStack(spacing: 12) {
                    ArtworkImageView(
                        url: artworkURL,
                        trackId: primaryTrack?.id,
                        cornerRadius: 12,
                        placeholderIcon: "music.note"
                    )
                    .frame(width: 236, height: 236)
                    .shadow(color: Color.black.opacity(isDark ? 0.45 : 0.18), radius: 22, y: 10)
                    .padding(.top, 10)

                    VStack(spacing: 4) {
                        Text(displayTitle)
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)

                        if let artist = artistUser {
                            NavigationLink {
                                ArtistProfileView(artist: artist)
                            } label: {
                                Text(artist.username)
                                    .font(.system(size: 18, weight: .regular))
                                    .foregroundStyle(theme.accentColor)
                                    .lineLimit(1)
                            }
                            .buttonStyle(.plain)
                        }

                        Text(metadataLine)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 24)

                    // 3 кнопки по центру: круглая Shuffle | белая/акцентная капсула Воспроизвести | круглая +/Скачать
                    HStack(spacing: 14) {
                        Button {
                            guard !tracks.isEmpty else { return }
                            player.playShuffled(tracks: tracks)
                        } label: {
                            Image(systemName: "shuffle")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(.primary)
                                .frame(width: 46, height: 46)
                                .background(Circle().fill(Color.primary.opacity(isDark ? 0.14 : 0.08)))
                        }
                        .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.90))
                        .disabled(tracks.isEmpty)

                        Button {
                            guard let first = tracks.first else { return }
                            player.playTrack(first, in: tracks, startShuffled: false)
                        } label: {
                            Label("Воспроизвести", systemImage: "play.fill")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(isDark ? Color.black : Color.white)
                                .padding(.horizontal, 28)
                                .frame(height: 46)
                                .background(Capsule().fill(isDark ? Color.white : theme.accentColor))
                        }
                        .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.94, hapticStyle: .medium))
                        .disabled(tracks.isEmpty)

                        // 3-я кнопка: если альбом ещё НЕ в медиатеке — звёздочка «★»; когда добавлен — превращается в «Скачать»!
                        Button {
                            guard !tracks.isEmpty || activeAlbum != nil || primaryTrack != nil else { return }
                            if !isSavedInLibrary {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                Task {
                                    do {
                                        try await api.addReleaseToLibrary(
                                            album: activeAlbum,
                                            singleTrack: primaryTrack,
                                            tracks: tracks
                                        )
                                        player.showToast("Добавлено в медиатеку", icon: "star.fill")
                                    } catch {
                                        player.showToast(error.localizedDescription, icon: "exclamationmark.triangle")
                                    }
                                }
                            } else {
                                guard !tracks.isEmpty else { return }
                                if allCached {
                                    player.showToast("Все треки уже скачаны офлайн", icon: "checkmark.circle.fill")
                                } else {
                                    Task {
                                        await cache.downloadPlaylist(playlistId: syntheticCollectionID, tracks: tracks)
                                        player.showToast("Сохранено офлайн", icon: "arrow.down.circle.fill")
                                    }
                                }
                            }
                        } label: {
                            Group {
                                if !isSavedInLibrary {
                                    Image(systemName: "star")
                                        .font(.system(size: 17, weight: .semibold))
                                        .foregroundStyle(.primary)
                                        .contentTransition(.symbolEffect(.replace))
                                } else if cache.activePlaylistProgress[syntheticCollectionID] != nil {
                                    ProgressView()
                                        .scaleEffect(0.85)
                                } else {
                                    Image(systemName: allCached ? "checkmark" : "arrow.down")
                                        .font(.system(size: 17, weight: .semibold))
                                        .foregroundStyle(allCached ? theme.accentColor : .primary)
                                        .contentTransition(.symbolEffect(.replace))
                                }
                            }
                            .frame(width: 46, height: 46)
                            .background(Circle().fill(Color.primary.opacity(isDark ? 0.14 : 0.08)))
                            .animation(.spring(response: 0.32, dampingFraction: 0.78), value: isSavedInLibrary)
                        }
                        .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.90))
                        .disabled(tracks.isEmpty && activeAlbum == nil && primaryTrack == nil)
                    }
                    .padding(.top, 6)
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 22)

                // Нумерованный треклист (как 1 jenna, 2 nirvana, ... на эталоне)
                if isLoadingTracks && tracks.isEmpty {
                    ProgressView("Загружаем треки…")
                        .padding(.vertical, 36)
                } else {
                    LazyVStack(spacing: 0) {
                        Divider()
                            .padding(.leading, 44)
                            .padding(.trailing, 20)

                        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                            numberedTrackRow(index: index + 1, track: track)

                            Divider()
                                .padding(.leading, 44)
                                .padding(.trailing, 20)
                        }
                    }
                }

                // Футер релиза: дата, кол-во песен и длительность, ℗ год артист
                VStack(alignment: .leading, spacing: 3) {
                    if let date = releaseDate {
                        Text(TimeFormatter.russianFullDate(date))
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(.secondary)
                    }

                    Text("\(TimeFormatter.russianTrackCount(tracks.count)), \(TimeFormatter.russianDurationSummary(seconds: totalDurationSeconds))")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(.secondary)

                    if let artistName = artistUser?.username {
                        let year = releaseDate.map { TimeFormatter.yearString($0) } ?? ""
                        Text(year.isEmpty ? "℗ \(artistName)" : "℗ \(year) \(artistName)")
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 28)

                // Секция «Ещё от <Артист> >»
                if let artist = artistUser, (!moreAlbums.isEmpty || !moreSingles.isEmpty) {
                    moreByArtistSection(artist: artist)
                }
            }
            .padding(.bottom, 28)
        }
        .contentMargins(.bottom, 24, for: .scrollContent)
        .background(bgColor.ignoresSafeArea())
        .toolbar(.visible, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showCloseButton, let onClose {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        onClose()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .semibold))
                    }
                }
            }

            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    let link = activeAlbum?.permalinkURL ?? primaryTrack?.permalinkURL
                    if let link, let url = URL(string: link) {
                        shareSheetItem = ShareSheetItem(items: [url])
                    }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }

                Menu {
                    if isSavedInLibrary {
                        Button(role: .destructive) {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            Task {
                                try? await api.removeReleaseFromLibrary(
                                    album: activeAlbum,
                                    singleTrack: primaryTrack
                                )
                                player.showToast("Удалено из медиатеки", icon: "trash")
                            }
                        } label: {
                            Label("Удалить из медиатеки", systemImage: "trash")
                        }
                    } else {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            Task {
                                try? await api.addReleaseToLibrary(
                                    album: activeAlbum,
                                    singleTrack: primaryTrack,
                                    tracks: tracks
                                )
                                player.showToast("Добавлено в медиатеку", icon: "star.fill")
                            }
                        } label: {
                            Label("Добавить в медиатеку", systemImage: "star")
                        }
                    }

                    Divider()

                    if let artist = artistUser {
                        NavigationLink {
                            ArtistProfileView(artist: artist)
                        } label: {
                            Label("Перейти к артисту", systemImage: "person.crop.circle")
                        }
                    }

                    if !tracks.isEmpty {
                        Button {
                            player.playShuffled(tracks: tracks)
                        } label: {
                            Label("Перемешать", systemImage: "shuffle")
                        }
                    }

                    if let link = activeAlbum?.permalinkURL ?? primaryTrack?.permalinkURL {
                        Button {
                            UIPasteboard.general.string = link
                            player.showToast("Ссылка скопирована", icon: "link")
                        } label: {
                            Label("Скопировать ссылку", systemImage: "link")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
            }
        }
        .sheet(item: $shareSheetItem) { payload in
            ActivityShareSheet(items: payload.items)
                .ignoresSafeArea()
        }
        .sheet(item: $trackForPlaylistSheet) { tr in
            AddToPlaylistSheetView(track: tr)
                .preferredColorScheme(theme.themeMode.preferredColorScheme)
                .tint(theme.accentColor)
        }
        .task(id: target.id) {
            await loadReleaseData()
        }
    }

    // MARK: - Строка нумерованного трека (как 1 jenna ... •••)

    private func numberedTrackRow(index: Int, track: SCTrack) -> some View {
        let isCurrent = (player.currentTrack?.id == track.id)

        return HStack(spacing: 12) {
            Button {
                if isCurrent {
                    player.togglePlayPause()
                } else {
                    player.playTrack(track, in: tracks)
                }
            } label: {
                HStack(spacing: 10) {
                    ZStack {
                        if isCurrent {
                            Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(theme.accentColor)
                                .symbolEffect(.variableColor.iterative, isActive: player.isPlaying)
                        } else {
                            Text("\(index)")
                                .font(.system(size: 15, weight: .regular))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 24, alignment: .center)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.displayTitle)
                            .font(.system(size: 16, weight: isCurrent ? .semibold : .regular))
                            .foregroundStyle(isCurrent ? theme.accentColor : .primary)
                            .lineLimit(1)

                        if let trackArtist = track.user?.username,
                           let albumArtist = artistUser?.username,
                           trackArtist.lowercased() != albumArtist.lowercased() {
                            Text(trackArtist)
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 8)
                }
                .frame(minHeight: 46)
                .contentShape(Rectangle())
            }
            .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.98, response: 0.22, dampingFraction: 0.80))

            Menu {
                Button {
                    player.insertNextInQueue(track)
                } label: {
                    Label("Играть следующим", systemImage: "text.line.first.and.arrowtriangle.forward")
                }

                Button {
                    player.appendToQueue(track)
                } label: {
                    Label("Добавить в конец очереди", systemImage: "text.append")
                }

                Button {
                    trackForPlaylistSheet = track
                } label: {
                    Label("Добавить в плейлист…", systemImage: "text.badge.plus")
                }

                Button {
                    Task {
                        let willLike = !api.isTrackLiked(track.id)
                        try? await api.toggleLike(for: track)
                        player.showToast(
                            willLike ? "Добавлено в любимые" : "Удалено из любимых",
                            icon: willLike ? "heart.fill" : "heart.slash"
                        )
                    }
                } label: {
                    Label(
                        api.isTrackLiked(track.id) ? "Убрать из любимых" : "В любимые треки",
                        systemImage: api.isTrackLiked(track.id) ? "heart.slash" : "heart"
                    )
                }

                if cache.isTrackCached(track.id) {
                    Button(role: .destructive) {
                        cache.removeCachedTrack(track.id)
                        player.showToast("Удалено из кэша", icon: "trash")
                    } label: {
                        Label("Удалить из кэша", systemImage: "trash")
                    }
                } else {
                    Button {
                        Task {
                            try? await cache.downloadTrack(track)
                            player.showToast("Сохранено офлайн", icon: "arrow.down.circle.fill")
                        }
                    } label: {
                        Label("Скачать офлайн", systemImage: "arrow.down.circle")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 42)
                    .contentShape(Rectangle())
            }
        }
        .padding(.horizontal, 16)
    }

    // MARK: - Секция «Ещё от <Артист> >»

    private func moreByArtistSection(artist: SCUser) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink {
                ArtistProfileView(artist: artist)
            } label: {
                HStack(spacing: 5) {
                    Text("Ещё от \(artist.username)")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(.primary)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.tertiary)
                    Spacer()
                }
                .padding(.horizontal, 20)
            }
            .buttonStyle(.plain)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(moreAlbums) { album in
                        NavigationLink {
                            ReleaseDetailView(target: .album(album))
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                ArtworkImageView(
                                    url: album.highResArtworkURL,
                                    cornerRadius: 10,
                                    placeholderIcon: "square.stack"
                                )
                                .frame(width: 154, height: 154)

                                Text(album.displayTitle)
                                    .font(.system(size: 14, weight: .regular))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)

                                if let y = album.releaseYearText {
                                    Text(y)
                                        .font(.system(size: 13))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(width: 154, alignment: .leading)
                        }
                        .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.96))
                    }

                    ForEach(moreSingles.prefix(8)) { single in
                        NavigationLink {
                            ReleaseDetailView(target: .single(single, resolveParentAlbum: false))
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                ArtworkImageView(
                                    url: single.highResArtworkURL,
                                    trackId: single.id,
                                    cornerRadius: 10,
                                    placeholderIcon: "music.note"
                                )
                                .frame(width: 154, height: 154)

                                Text("\(single.displayTitle) — Сингл")
                                    .font(.system(size: 14, weight: .regular))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)

                                if let y = single.releaseYearText {
                                    Text(y)
                                        .font(.system(size: 13))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(width: 154, alignment: .leading)
                        }
                        .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.96))
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    // MARK: - Загрузка треков релиза, поиск родительского альбома и «Ещё от артиста»

    private func loadReleaseData() async {
        switch target {
        case .album(let pl):
            // Если это локально сохранённый сингл-релиз (id < 0) или все треки уже гидрированы — используем их сразу
            if pl.id < 0, let inline = pl.tracks, !inline.isEmpty {
                tracks = inline
            } else if let inline = pl.tracks, !inline.isEmpty, inline.allSatisfy(\.isHydrated) {
                tracks = inline
            } else {
                isLoadingTracks = true
                if let fetched = try? await api.fetchPlaylistTracks(playlistID: pl.id) {
                    withAnimation(.easeOut(duration: 0.24)) {
                        tracks = fetched
                    }
                }
                isLoadingTracks = false
            }

            if let artist = pl.user {
                let prof = await api.fetchArtistProfile(artist: artist)
                moreAlbums = (prof.albums + prof.epsAndPlaylists).filter { $0.id != pl.id }
                moreSingles = prof.singles
            }

        case .single(let tr, let resolveParent):
            // Сразу показываем сингл мгновенно без ожидания сети
            tracks = [tr]

            // Если трек пришёл из чата/кэша с неполным артистом (user.id <= 0) — догружаем полную карточку трека
            var effectiveTrack = tr
            if (tr.user?.id ?? 0) <= 0 {
                if let full = await api.fetchTrackByID(tr.id) {
                    hydratedTrack = full
                    effectiveTrack = full
                    tracks = [full]
                } else if let url = tr.permalinkURL, !url.isEmpty,
                          let resolved = await api.resolveChatTrack(urlString: url) {
                    hydratedTrack = resolved
                    effectiveTrack = resolved
                    tracks = [resolved]
                }
            }

            if let artist = effectiveTrack.user, artist.id > 0 {
                let prof = await api.fetchArtistProfile(artist: artist)
                if resolveParent, let parent = (prof.albums + prof.epsAndPlaylists).first(where: { pl in
                    pl.tracks?.contains(where: { $0.id == effectiveTrack.id }) == true
                }) {
                    resolvedAlbum = parent
                    if let fullTracks = try? await api.fetchPlaylistTracks(playlistID: parent.id), !fullTracks.isEmpty {
                        withAnimation(.easeOut(duration: 0.26)) {
                            tracks = fullTracks
                        }
                    }
                    moreAlbums = (prof.albums + prof.epsAndPlaylists).filter { $0.id != parent.id }
                    moreSingles = prof.singles.filter { $0.id != tr.id }
                } else {
                    moreAlbums = prof.albums + prof.epsAndPlaylists
                    moreSingles = prof.singles.filter { $0.id != tr.id }
                }
            }
        }
    }
}
