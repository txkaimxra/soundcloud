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
    @State private var recentQueries: [String] = UserDefaults.standard.stringArray(forKey: "sc.search.history") ?? []
    @FocusState private var isSearchFieldFocused: Bool

    private let historyKey = "sc.search.history"
    private let maxHistoryCount = 10

    private let genreColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Шапка «Поиск» 34pt .bold без пустого зазора сверху + стеклянная строка-капсула
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 12) {
                        Text("Поиск")
                            .font(.system(size: 34, weight: .bold, design: .default))
                            .tracking(-0.4)
                            .foregroundStyle(.primary)

                        Spacer()

                        if isSearchFieldFocused || !query.isEmpty {
                            Button("Отмена") {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                                    query = ""
                                    isSearchFieldFocused = false
                                }
                            }
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(theme.accentColor)
                            .padding(.horizontal, 14)
                            .frame(height: 36)
                            .interactiveGlassCapsule()
                            .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.92))
                        }
                    }

                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.secondary)

                        TextField("Треки, артисты, плейлисты", text: $query)
                            .font(.system(size: 16, weight: .regular))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .submitLabel(.search)
                            .focused($isSearchFieldFocused)
                            .onSubmit {
                                recordSearchHistory(query)
                                triggerDebouncedSearch(for: query, immediate: true)
                            }

                        if !query.isEmpty {
                            Button {
                                query = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 16))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 40)
                    .background(
                        Capsule().fill(theme.cardBackground(in: systemScheme))
                    )
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if !recentQueries.isEmpty {
                        recentSearchHistorySection
                    }
                    genresBrowseGrid
                        .padding(.horizontal, 16)
                } else {
                    liveSearchResultsSection
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .contentMargins(.bottom, 130, for: .scrollContent)
        .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: query) { _, newValue in
            triggerDebouncedSearch(for: newValue)
        }
        .onChange(of: selectedScope) { _, _ in
            triggerDebouncedSearch(for: query, immediate: true)
        }
    }

    // MARK: - История последних 10 поисковых запросов

    private var recentSearchHistorySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Недавние запросы")
                    .font(.system(size: 22, weight: .bold))
                    .tracking(-0.2)

                Spacer()

                Button("Очистить") {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                        recentQueries.removeAll()
                        UserDefaults.standard.removeObject(forKey: historyKey)
                    }
                }
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(theme.accentColor)
                .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.94))
            }
            .padding(.horizontal, 16)

            VStack(spacing: 0) {
                ForEach(Array(recentQueries.enumerated()), id: \.element) { idx, item in
                    HStack(spacing: 12) {
                        Button {
                            query = item
                            triggerDebouncedSearch(for: item, immediate: true)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 24)

                                Text(item)
                                    .font(.system(size: 16))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)

                                Spacer()
                            }
                            .frame(height: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                                removeSearchHistoryItem(item)
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.tertiary)
                                .frame(width: 28, height: 34)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16)

                    if idx < recentQueries.count - 1 {
                        Divider().padding(.leading, 52)
                    }
                }
            }
        }
    }

    private func recordSearchHistory(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return }
        var updated = recentQueries.filter { $0.caseInsensitiveCompare(trimmed) != .orderedSame }
        updated.insert(trimmed, at: 0)
        if updated.count > maxHistoryCount {
            updated = Array(updated.prefix(maxHistoryCount))
        }
        recentQueries = updated
        UserDefaults.standard.set(updated, forKey: historyKey)
    }

    private func removeSearchHistoryItem(_ item: String) {
        recentQueries.removeAll { $0 == item }
        UserDefaults.standard.set(recentQueries, forKey: historyKey)
    }

    // MARK: - Сетка карточек жанров и тегов

    private var genresBrowseGrid: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Жанры и теги")
                .font(.system(size: 22, weight: .bold))
                .tracking(-0.2)

            LazyVGrid(columns: genreColumns, spacing: 12) {
                ForEach(SCGenreCard.presets) { card in
                    Button {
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
                    .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.95))
                }
            }
        }
    }

    // MARK: - Результаты живого поиска

    private var liveSearchResultsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                ForEach(SearchScopeTab.allCases) { scope in
                    let active = (selectedScope == scope)
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                            selectedScope = scope
                        }
                    } label: {
                        Text(scope.rawValue)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize()
                            .foregroundStyle(active ? Color.white : Color.primary)
                            .padding(.horizontal, 16)
                            .frame(height: 34)
                            .background {
                                if active {
                                    Capsule().fill(theme.accentColor)
                                }
                            }
                            .interactiveGlassCapsule(tint: active ? theme.accentColor : nil)
                    }
                    .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.92))
                }
                Spacer()
                if isSearching {
                    ProgressView()
                        .scaleEffect(0.85)
                }
            }
            .padding(.horizontal, 16)

            if let searchError {
                Text(searchError)
                    .font(.system(size: 14))
                    .foregroundStyle(.red)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }

            switch selectedScope {
            case .tracks:
                if !isSearching && foundTracks.isEmpty {
                    emptySearchPlaceholder("Треки не найдены")
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(foundTracks.enumerated()), id: \.element.id) { idx, track in
                            TrackRowView(track: track, contextQueue: foundTracks)
                                .padding(.horizontal, 16)
                            if idx < foundTracks.count - 1 {
                                Divider().padding(.leading, 76)
                            }
                        }
                    }
                }

            case .artists:
                if !isSearching && foundArtists.isEmpty {
                    emptySearchPlaceholder("Артисты не найдены")
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(foundArtists.enumerated()), id: \.element.id) { idx, artist in
                            NavigationLink {
                                PlaylistDetailView(mode: .artist(artist))
                            } label: {
                                HStack(spacing: 14) {
                                    ArtistAvatarView(
                                        url: artist.highResAvatarURL,
                                        name: artist.username,
                                        size: 52
                                    )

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
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 20)
                                .padding(.vertical, 8)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.98))

                            if idx < foundArtists.count - 1 {
                                Divider().padding(.leading, 86)
                            }
                        }
                    }
                }

            case .playlists:
                if !isSearching && foundPlaylists.isEmpty {
                    emptySearchPlaceholder("Плейлисты не найдены")
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(foundPlaylists.enumerated()), id: \.element.id) { idx, playlist in
                            NavigationLink {
                                PlaylistDetailView(mode: .playlist(playlist))
                            } label: {
                                HStack(spacing: 12) {
                                    ArtworkImageView(
                                        url: playlist.highResArtworkURL,
                                        cornerRadius: 12,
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
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 20)
                                .padding(.vertical, 8)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.98))

                            if idx < foundPlaylists.count - 1 {
                                Divider().padding(.leading, 88)
                            }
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
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            if Task.isCancelled { return }

            isSearching = true
            searchError = nil

            do {
                switch selectedScope {
                case .tracks:
                    let res = try await api.searchTracks(query: trimmed)
                    if !Task.isCancelled {
                        foundTracks = res
                        if !res.isEmpty { recordSearchHistory(trimmed) }
                    }
                case .artists:
                    let res = try await api.searchArtists(query: trimmed)
                    if !Task.isCancelled {
                        foundArtists = res
                        if !res.isEmpty { recordSearchHistory(trimmed) }
                    }
                case .playlists:
                    let res = try await api.searchPlaylists(query: trimmed)
                    if !Task.isCancelled {
                        foundPlaylists = res
                        if !res.isEmpty { recordSearchHistory(trimmed) }
                    }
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
