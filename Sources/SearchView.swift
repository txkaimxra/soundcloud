import SwiftUI

enum SearchScopeTab: String, CaseIterable, Identifiable {
    case tracks = "Треки"
    case artists = "Артисты"
    case playlists = "Плейлисты"

    var id: String { rawValue }
}

struct SearchView: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var theme = ThemeManager.shared

    @State private var query: String = ""
    @State private var selectedScope: SearchScopeTab = .tracks

    @State private var foundTracks: [SCTrack] = []
    @State private var foundArtists: [SCUser] = []
    @State private var foundPlaylists: [SCPlaylist] = []
    @State private var isSearching: Bool = false
    @State private var searchError: String?
    @State private var searchTask: Task<Void, Never>?

    private let genreColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Поиск")
                    .font(.system(size: 34, weight: .bold))
                    .tracking(-0.4)
                    .padding(.horizontal, 20)
                    .padding(.top, 8)

                // Стеклянная поисковая строка-капсула
                searchCapsuleBar
                    .padding(.horizontal, 20)

                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    genresBrowseGrid
                        .padding(.horizontal, 20)
                } else {
                    liveSearchResultsSection
                        .padding(.horizontal, 20)
                }

                FloatingBarsBottomSpacer()
            }
        }
        .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
        .navigationBarHidden(true)
        .onChange(of: query) { _, newValue in
            triggerDebouncedSearch(for: newValue)
        }
        .onChange(of: selectedScope) { _, _ in
            triggerDebouncedSearch(for: query, immediate: true)
        }
    }

    // MARK: - Поисковая строка-капсула

    private var searchCapsuleBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.secondary)

            TextField("Треки, артисты, плейлисты", text: $query)
                .font(.system(size: 16))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit {
                    triggerDebouncedSearch(for: query, immediate: true)
                }

            if isSearching {
                ProgressView()
                    .scaleEffect(0.8)
            } else if !query.isEmpty {
                Button {
                    query = ""
                    foundTracks = []
                    foundArtists = []
                    foundPlaylists = []
                    searchError = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 46)
        .background(
            Capsule()
                .fill(theme.cardBackground(in: systemScheme))
                .overlay(
                    Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                )
        )
    }

    // MARK: - Сетка карточек жанров и настроений

    private var genresBrowseGrid: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Жанры и теги")
                .font(.system(size: 22, weight: .bold))
                .tracking(-0.2)

            LazyVGrid(columns: genreColumns, spacing: 12) {
                ForEach(SCGenreCard.presets) { card in
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        selectedScope = .tracks
                        query = card.query
                    } label: {
                        ZStack(alignment: .bottomLeading) {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [Color(hex: card.startHex), Color(hex: card.endHex)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )

                            Image(systemName: card.icon)
                                .font(.system(size: 36, weight: .bold))
                                .foregroundStyle(Color.white.opacity(0.22))
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                                .padding(12)

                            Text(card.title)
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                                .padding(14)
                        }
                        .frame(height: 92)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Результаты живого поиска

    private var liveSearchResultsSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Капсульный переключатель категорий поиска
            HStack(spacing: 8) {
                ForEach(SearchScopeTab.allCases) { scope in
                    let active = (selectedScope == scope)
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                            selectedScope = scope
                        }
                    } label: {
                        Text(scope.rawValue)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(active ? Color.white : Color.primary)
                            .padding(.horizontal, 16)
                            .frame(height: 34)
                            .background(
                                Capsule().fill(active ? theme.accentColor : theme.cardBackground(in: systemScheme))
                            )
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }

            if let searchError {
                Text(searchError)
                    .font(.system(size: 14))
                    .foregroundStyle(.red)
                    .padding(.vertical, 12)
            }

            switch selectedScope {
            case .tracks:
                if !isSearching && foundTracks.isEmpty {
                    emptySearchPlaceholder("Треки не найдены")
                } else {
                    LazyVStack(spacing: 4) {
                        ForEach(foundTracks) { track in
                            TrackRowView(track: track, contextQueue: foundTracks)
                            Divider().opacity(0.35)
                        }
                    }
                }

            case .artists:
                if !isSearching && foundArtists.isEmpty {
                    emptySearchPlaceholder("Артисты не найдены")
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(foundArtists) { artist in
                            NavigationLink {
                                PlaylistDetailView(mode: .artist(artist))
                            } label: {
                                HStack(spacing: 14) {
                                    ArtworkImageView(
                                        url: artist.highResAvatarURL,
                                        cornerRadius: 26,
                                        placeholderIcon: "person.fill"
                                    )
                                    .frame(width: 52, height: 52)
                                    .clipShape(Circle())

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(artist.username)
                                            .font(.system(size: 16, weight: .semibold))
                                            .foregroundStyle(.primary)
                                        Text("\(TimeFormatter.compactCount(artist.followersCount)) подписчиков")
                                            .font(.system(size: 13))
                                            .foregroundStyle(.secondary)
                                    }

                                    Spacer()

                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                }
                                .padding(10)
                                .background(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(theme.cardBackground(in: systemScheme))
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

            case .playlists:
                if !isSearching && foundPlaylists.isEmpty {
                    emptySearchPlaceholder("Плейлисты не найдены")
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(foundPlaylists) { playlist in
                            NavigationLink {
                                PlaylistDetailView(mode: .playlist(playlist))
                            } label: {
                                HStack(spacing: 12) {
                                    ArtworkImageView(
                                        url: playlist.highResArtworkURL,
                                        cornerRadius: 10,
                                        placeholderIcon: "music.note.list"
                                    )
                                    .frame(width: 56, height: 56)

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(playlist.displayTitle)
                                            .font(.system(size: 16, weight: .semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text("\(playlist.authorName) • \(TimeFormatter.russianTrackCount(playlist.resolvedTrackCount))")
                                            .font(.system(size: 13))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }

                                    Spacer()

                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                }
                                .padding(10)
                                .background(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(theme.cardBackground(in: systemScheme))
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func emptySearchPlaceholder(_ title: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }

    private func triggerDebouncedSearch(for text: String, immediate: Bool = false) {
        searchTask?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            isSearching = false
            searchError = nil
            return
        }

        searchTask = Task {
            if !immediate {
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
            if Task.isCancelled { return }

            isSearching = true
            searchError = nil

            do {
                switch selectedScope {
                case .tracks:
                    let res = try await api.searchTracks(query: trimmed)
                    if !Task.isCancelled { foundTracks = res }
                case .artists:
                    let res = try await api.searchArtists(query: trimmed)
                    if !Task.isCancelled { foundArtists = res }
                case .playlists:
                    let res = try await api.searchPlaylists(query: trimmed)
                    if !Task.isCancelled { foundPlaylists = res }
                }
            } catch {
                if !Task.isCancelled {
                    searchError = error.localizedDescription
                }
            }

            if !Task.isCancelled {
                isSearching = false
            }
        }
    }
}
