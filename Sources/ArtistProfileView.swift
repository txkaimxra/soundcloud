import SwiftUI
import UIKit

/// Эталонная страница артиста в стиле Apple Music iOS 26:
/// Full-bleed фото с растворением в цвет, 3 круглые кнопки (i / Play / ★),
/// карточка последнего релиза, «Популярные треки >», «Альбомы» и «Синглы и EP» по дате.
struct ArtistProfileView: View {
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var theme = ThemeManager.shared

    let artist: SCUser
    var showCloseButton: Bool = false
    var onClose: (() -> Void)? = nil

    @State private var profile: SoundCloudAPI.ArtistProfileData?
    @State private var isLoading: Bool = true
    @State private var dominantTint: Color = Color(red: 0.14, green: 0.14, blue: 0.15)
    @State private var showBioSheet: Bool = false
    @State private var shareSheetItem: ShareSheetItem?
    @State private var isStarredLocal: Bool = false

    private var resolvedUser: SCUser {
        profile?.user ?? artist
    }

    private enum LatestRelease {
        case playlist(SCPlaylist)
        case track(SCTrack)

        var date: Date {
            switch self {
            case .playlist(let pl): return pl.effectiveReleaseDate ?? .distantPast
            case .track(let tr): return tr.effectiveReleaseDate ?? .distantPast
            }
        }

        var title: String {
            switch self {
            case .playlist(let pl): return pl.displayTitle
            case .track(let tr): return "\(tr.displayTitle) — Сингл"
            }
        }

        var subtitleCount: String {
            switch self {
            case .playlist(let pl): return TimeFormatter.russianTrackCount(pl.resolvedTrackCount)
            case .track: return "1 трек"
            }
        }

        var artworkURL: URL? {
            switch self {
            case .playlist(let pl): return pl.highResArtworkURL
            case .track(let tr): return tr.highResArtworkURL
            }
        }

        var target: ReleaseDetailTarget {
            switch self {
            case .playlist(let pl): return .album(pl)
            case .track(let tr): return .single(tr, resolveParentAlbum: false)
            }
        }
    }

    private var latestRelease: LatestRelease? {
        guard let profile else { return nil }
        var candidates: [LatestRelease] = []
        if let newestAlbum = profile.albums.first {
            candidates.append(.playlist(newestAlbum))
        }
        if let newestEP = profile.epsAndPlaylists.first {
            candidates.append(.playlist(newestEP))
        }
        if let newestSingle = profile.singles.first {
            candidates.append(.track(newestSingle))
        }
        return candidates.max(by: { $0.date < $1.date })
    }

    /// Единый список «Синглы и EP», отсортированный по дате релиза (новые сначала)
    private struct SingleOrEPItem: Identifiable {
        let id: String
        let title: String
        let yearText: String
        let date: Date
        let artworkURL: URL?
        let trackId: Int?
        let target: ReleaseDetailTarget
    }

    private var singlesAndEPs: [SingleOrEPItem] {
        guard let profile else { return [] }
        var items: [SingleOrEPItem] = []

        for ep in profile.epsAndPlaylists {
            items.append(
                SingleOrEPItem(
                    id: "pl_\(ep.id)",
                    title: ep.displayTitle,
                    yearText: ep.releaseYearText ?? "",
                    date: ep.effectiveReleaseDate ?? .distantPast,
                    artworkURL: ep.highResArtworkURL,
                    trackId: ep.tracks?.first?.id,
                    target: .album(ep)
                )
            )
        }

        for single in profile.singles.prefix(24) {
            items.append(
                SingleOrEPItem(
                    id: "tr_\(single.id)",
                    title: "\(single.displayTitle) — Сингл",
                    yearText: single.releaseYearText ?? "",
                    date: single.effectiveReleaseDate ?? .distantPast,
                    artworkURL: single.highResArtworkURL,
                    trackId: single.id,
                    target: .single(single, resolveParentAlbum: false)
                )
            )
        }

        return items.sorted(by: { $0.date > $1.date })
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 26) {
                heroHeaderSection

                if let latest = latestRelease {
                    latestReleaseCard(latest)
                        .padding(.horizontal, 20)
                }

                if isLoading && profile == nil {
                    HStack {
                        Spacer()
                        ProgressView("Загружаем дискографию…")
                            .tint(.white)
                            .foregroundStyle(Color.white.opacity(0.75))
                            .padding(.vertical, 40)
                        Spacer()
                    }
                } else if let profile {
                    if !profile.topTracks.isEmpty {
                        topSongsSection(tracks: profile.topTracks)
                    }

                    if !profile.albums.isEmpty {
                        albumsCarouselSection(albums: profile.albums)
                    }

                    if !singlesAndEPs.isEmpty {
                        singlesAndEPsCarouselSection(items: singlesAndEPs)
                    }
                }
            }
            .padding(.bottom, 36)
        }
        .ignoresSafeArea(edges: .top)
        .contentMargins(.bottom, 24, for: .scrollContent)
        .background(
            LinearGradient(
                colors: [dominantTint, dominantTint.opacity(0.92), Color(red: 0.08, green: 0.08, blue: 0.09)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
            .animation(.easeInOut(duration: 0.55), value: dominantTint)
        )
        .environment(\.colorScheme, .dark)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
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
                    if let link = resolvedUser.permalinkURL, let url = URL(string: link) {
                        shareSheetItem = ShareSheetItem(items: [url])
                    } else {
                        UIPasteboard.general.string = "https://soundcloud.com/search/people?q=\(resolvedUser.username.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")"
                        player.showToast("Ссылка на артиста скопирована", icon: "link")
                    }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }

                Menu {
                    Button {
                        if let top = profile?.topTracks, !top.isEmpty {
                            player.playShuffled(tracks: top)
                        }
                    } label: {
                        Label("Перемешать все треки", systemImage: "shuffle")
                    }

                    Button {
                        showBioSheet = true
                    } label: {
                        Label("Об артисте", systemImage: "info.circle")
                    }

                    if let link = resolvedUser.permalinkURL {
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
        .sheet(isPresented: $showBioSheet) {
            artistInfoSheet
        }
        .sheet(item: $shareSheetItem) { payload in
            ActivityShareSheet(items: payload.items)
                .ignoresSafeArea()
        }
        .task(id: "\(artist.id)_\(artist.username)") {
            var targetArtist = artist
            if targetArtist.id <= 0 {
                let q = targetArtist.username.trimmingCharacters(in: .whitespacesAndNewlines)
                if !q.isEmpty, let found = try? await api.searchArtists(query: q, limit: 8) {
                    if let exact = found.first(where: {
                        $0.username.caseInsensitiveCompare(q) == .orderedSame ||
                        $0.displayName.caseInsensitiveCompare(q) == .orderedSame
                    }) ?? found.first {
                        targetArtist = exact
                    }
                }
            }
            isStarredLocal = api.followedArtists.contains(where: { $0.id == targetArtist.id })
            if targetArtist.id > 0, let cached = api.cachedArtistProfile(userID: targetArtist.id) {
                profile = cached
                isLoading = false
            }
            async let colorTask: Void = extractHeroTint(from: targetArtist.highResAvatarURL)
            let fetched = await api.fetchArtistProfile(artist: targetArtist)
            withAnimation(.easeOut(duration: 0.28)) {
                profile = fetched
                isLoading = false
            }
            _ = await colorTask
        }
    }

    // MARK: - Hero Header (Full-bleed фото + имя + 3 круглые кнопки i / ▶ / ★)

    private var heroHeaderSection: some View {
        ZStack(alignment: .bottom) {
            // Полноразмерное фото артиста сверху
            GeometryReader { geo in
                let width = geo.size.width
                let minY = geo.frame(in: .global).minY
                let stretchedHeight = max(370, 370 + (minY > 0 ? minY : 0))

                Group {
                    if let avatarURL = resolvedUser.highResAvatarURL {
                        ArtworkImageView(
                            url: avatarURL,
                            cornerRadius: 0,
                            placeholderIcon: "person.fill"
                        )
                    } else {
                        LinearGradient(
                            colors: [theme.accentColor.opacity(0.65), Color(red: 0.12, green: 0.12, blue: 0.14)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                }
                .frame(width: width, height: stretchedHeight)
                .clipped()
                .offset(y: minY > 0 ? -minY : 0)
            }
            .frame(height: 370)
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0.0),
                        .init(color: .black, location: 0.52),
                        .init(color: .black.opacity(0.45), location: 0.78),
                        .init(color: .clear, location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )

            VStack(spacing: 18) {
                Text(resolvedUser.username)
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .shadow(color: Color.black.opacity(0.35), radius: 10, y: 3)
                    .padding(.horizontal, 24)

                // 3 круглые кнопки: i | большая белая ▶ | ★
                HStack(spacing: 22) {
                    Button {
                        showBioSheet = true
                    } label: {
                        Image(systemName: "info")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(Color.white.opacity(0.18)))
                            .glassEffect(.clear.interactive(), in: Circle())
                    }
                    .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.90))

                    Button {
                        let queue = profile?.topTracks ?? []
                        guard let first = queue.first else { return }
                        player.playTrack(first, in: queue, startShuffled: false)
                    } label: {
                        Image(systemName: "play.fill")
                            .font(.system(size: 25, weight: .bold))
                            .foregroundStyle(Color.black.opacity(0.86))
                            .offset(x: 2)
                            .frame(width: 64, height: 64)
                            .background(Circle().fill(Color.white))
                            .shadow(color: Color.black.opacity(0.24), radius: 14, y: 6)
                    }
                    .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.92, hapticStyle: .medium))
                    .disabled((profile?.topTracks ?? []).isEmpty)

                    Button {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.75)) {
                            isStarredLocal.toggle()
                        }
                        player.showToast(
                            isStarredLocal ? "Артист добавлен в избранное" : "Артист убран из избранного",
                            icon: isStarredLocal ? "star.fill" : "star"
                        )
                    } label: {
                        Image(systemName: isStarredLocal ? "star.fill" : "star")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(isStarredLocal ? .yellow : .white)
                            .symbolEffect(.bounce, value: isStarredLocal)
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(Color.white.opacity(0.18)))
                            .glassEffect(.clear.interactive(), in: Circle())
                    }
                    .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.90))
                }
            }
            .padding(.bottom, 6)
        }
    }

    // MARK: - Карточка последнего релиза (как Smokey Eyes - Single на эталоне)

    private func latestReleaseCard(_ release: LatestRelease) -> some View {
        NavigationLink {
            ReleaseDetailView(target: release.target)
        } label: {
            HStack(spacing: 14) {
                ArtworkImageView(
                    url: release.artworkURL,
                    cornerRadius: 10,
                    placeholderIcon: "music.note"
                )
                .frame(width: 74, height: 74)
                .shadow(color: Color.black.opacity(0.22), radius: 8, y: 4)

                VStack(alignment: .leading, spacing: 3) {
                    if release.date != .distantPast {
                        Text(TimeFormatter.russianShortDate(release.date))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.72))
                    }

                    Text(release.title)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    Text(release.subtitleCount)
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(Color.white.opacity(0.64))
                }

                Spacer(minLength: 4)
            }
            .padding(12)
            .background {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.white.opacity(0.10))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
            }
        }
        .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.98))
    }

    // MARK: - Секция «Популярные треки >» (Top Songs)

    private func topSongsSection(tracks: [SCTrack]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            NavigationLink {
                ArtistAllTracksView(artistName: resolvedUser.username, tracks: tracks)
            } label: {
                HStack(spacing: 5) {
                    Text("Популярные треки")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(.white)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.55))
                    Spacer()
                }
                .padding(.horizontal, 20)
            }
            .buttonStyle(.plain)

            let topFive = Array(tracks.prefix(5))
            LazyVStack(spacing: 0) {
                ForEach(Array(topFive.enumerated()), id: \.element.id) { idx, track in
                    artistTopTrackRow(track: track, queue: tracks)
                        .padding(.horizontal, 20)

                    if idx < topFive.count - 1 {
                        Divider()
                            .overlay(Color.white.opacity(0.12))
                            .padding(.leading, 80)
                            .padding(.trailing, 20)
                    }
                }
            }
        }
    }

    private func artistTopTrackRow(track: SCTrack, queue: [SCTrack]) -> some View {
        let isCurrent = (player.currentTrack?.id == track.id)
        let metaSubtitle: String = {
            var parts: [String] = []
            if let genre = track.genre?.trimmingCharacters(in: .whitespacesAndNewlines), !genre.isEmpty {
                parts.append(genre)
            } else {
                parts.append("Сингл")
            }
            if let year = track.releaseYearText {
                parts.append(year)
            }
            return parts.joined(separator: " • ")
        }()

        return HStack(spacing: 12) {
            Button {
                if isCurrent {
                    player.togglePlayPause()
                } else {
                    player.playTrack(track, in: queue)
                }
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        ArtworkImageView(
                            url: track.highResArtworkURL,
                            trackId: track.id,
                            cornerRadius: 8
                        )
                        .frame(width: 48, height: 48)

                        if isCurrent {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.black.opacity(0.42))
                                .frame(width: 48, height: 48)
                            Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.white)
                                .symbolEffect(.variableColor.iterative, isActive: player.isPlaying)
                        }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.displayTitle)
                            .font(.system(size: 16, weight: isCurrent ? .semibold : .medium))
                            .foregroundStyle(isCurrent ? theme.accentColor : .white)
                            .lineLimit(1)

                        Text(metaSubtitle)
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(Color.white.opacity(0.62))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 6)
                }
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
                    player.startTrackRadio(from: track)
                } label: {
                    Label("Радио по треку", systemImage: "dot.radiowaves.left.and.right")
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

                if let link = track.permalinkURL {
                    Button {
                        UIPasteboard.general.string = link
                        player.showToast("Ссылка скопирована", icon: "link")
                    } label: {
                        Label("Скопировать ссылку", systemImage: "link")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.70))
                    .frame(width: 32, height: 40)
                    .contentShape(Rectangle())
            }
        }
        .padding(.vertical, 7)
    }

    // MARK: - Секция «Альбомы» (горизонтальный скролл, сортировка по дате)

    private func albumsCarouselSection(albums: [SCPlaylist]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Альбомы")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(albums) { album in
                        NavigationLink {
                            ReleaseDetailView(target: .album(album))
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ArtworkImageView(
                                    url: album.highResArtworkURL,
                                    cornerRadius: 12,
                                    placeholderIcon: "square.stack"
                                )
                                .frame(width: 164, height: 164)
                                .shadow(color: Color.black.opacity(0.24), radius: 10, y: 5)

                                Text(album.displayTitle)
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)

                                if let year = album.releaseYearText {
                                    Text(year)
                                        .font(.system(size: 14, weight: .regular))
                                        .foregroundStyle(Color.white.opacity(0.62))
                                        .lineLimit(1)
                                }
                            }
                            .frame(width: 164, alignment: .leading)
                        }
                        .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.96))
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    // MARK: - Секция «Синглы и EP» (горизонтальный скролл, сортировка по дате)

    private func singlesAndEPsCarouselSection(items: [SingleOrEPItem]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 5) {
                Text("Синглы и EP")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(.white)
                Spacer()
            }
            .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(items) { item in
                        NavigationLink {
                            ReleaseDetailView(target: item.target)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ArtworkImageView(
                                    url: item.artworkURL,
                                    trackId: item.trackId,
                                    cornerRadius: 12,
                                    placeholderIcon: "music.note"
                                )
                                .frame(width: 164, height: 164)
                                .shadow(color: Color.black.opacity(0.24), radius: 10, y: 5)

                                Text(item.title)
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)

                                if !item.yearText.isEmpty {
                                    Text(item.yearText)
                                        .font(.system(size: 14, weight: .regular))
                                        .foregroundStyle(Color.white.opacity(0.62))
                                        .lineLimit(1)
                                }
                            }
                            .frame(width: 164, alignment: .leading)
                        }
                        .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.96))
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    // MARK: - Шторка «Об артисте» (кнопка i)

    private var artistInfoSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 14) {
                        ArtistAvatarView(
                            url: resolvedUser.highResAvatarURL,
                            name: resolvedUser.username,
                            size: 64
                        )
                        VStack(alignment: .leading, spacing: 3) {
                            Text(resolvedUser.displayName)
                                .font(.title3.weight(.bold))
                            Text("\(TimeFormatter.compactCount(resolvedUser.followersCount)) подписчиков")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            if let city = resolvedUser.city, !city.isEmpty {
                                Text(city)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if let bio = resolvedUser.description?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !bio.isEmpty {
                        Divider()
                        Text(bio)
                            .font(.body)
                            .lineSpacing(4)
                    } else {
                        Text("Описание профиля на SoundCloud не заполнено.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(20)
            }
            .navigationTitle("Об артисте")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Готово") { showBioSheet = false }
                        .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - Фоновое извлечение доминантного цвета из фото артиста (0 блокировок MainActor)

    private func extractHeroTint(from url: URL?) async {
        guard let url else { return }
        if let img = await ArtworkMemoryCache.shared.loadImage(url: url, trackId: nil) {
            let pal = await ColorExtractor.extractPaletteAsync(from: img, cacheKey: "artist_\(url.absoluteString)")
            await MainActor.run {
                dominantTint = pal.deep
            }
        }
    }
}

// MARK: - Полный список всех треков артиста (по тапу на «Популярные треки >»)

private struct ArtistAllTracksView: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var theme = ThemeManager.shared

    let artistName: String
    let tracks: [SCTrack]

    var body: some View {
        List {
            ForEach(tracks) { track in
                TrackRowView(track: track, contextQueue: tracks)
                    .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16))
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 62 }
                    .listRowBackground(theme.backgroundColor(in: systemScheme))
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .contentMargins(.bottom, 24, for: .scrollContent)
        .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
        .navigationTitle("Популярные треки")
        .navigationBarTitleDisplayMode(.inline)
    }
}
