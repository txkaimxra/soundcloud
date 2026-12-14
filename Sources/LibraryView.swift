import SwiftUI

struct LibraryView: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var cache = OfflineCacheManager.shared
    @ObservedObject private var theme = ThemeManager.shared

    let onOpenSettings: () -> Void

    private let gridColumns = [
        GridItem(.flexible(), spacing: 16),
        GridItem(.flexible(), spacing: 16)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                // Чистый список категорий Apple Music (прямо на фоне с тонкими разделителями, без серой плашки)
                VStack(spacing: 0) {
                    NavigationLink {
                        AllPlaylistsListView()
                    } label: {
                        libraryCategoryRow(
                            icon: "music.note.list",
                            title: "Плейлисты",
                            countText: api.playlists.isEmpty ? nil : "\(api.playlists.count)"
                        )
                    }
                    .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.98))

                    Divider().padding(.leading, 56)

                    NavigationLink {
                        FollowedArtistsListView()
                    } label: {
                        libraryCategoryRow(
                            icon: "music.mic",
                            title: "Артисты",
                            countText: api.followedArtists.isEmpty ? nil : "\(api.followedArtists.count)"
                        )
                    }
                    .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.98))

                    Divider().padding(.leading, 56)

                    NavigationLink {
                        PlaylistDetailView(mode: .liked)
                    } label: {
                        libraryCategoryRow(
                            icon: "heart.fill",
                            title: "Любимые треки",
                            countText: api.likedTracks.isEmpty ? nil : "\(api.likedTracks.count)"
                        )
                    }
                    .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.98))

                    Divider().padding(.leading, 56)

                    NavigationLink {
                        PlaylistDetailView(mode: .offline)
                    } label: {
                        libraryCategoryRow(
                            icon: "arrow.down.circle.fill",
                            title: "Скачанное",
                            countText: cache.cachedRecords.isEmpty ? nil : "\(cache.cachedRecords.count)"
                        )
                    }
                    .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.98))

                    Divider().padding(.leading, 20)
                }

                // Секция «Недавно добавленное» — сетка 2 колонки с непрерывными скруглениями 14pt
                recentlyAddedGridSection
                    .padding(.horizontal, 20)
            }
            .padding(.top, 4)
        }
        .contentMargins(.bottom, 130, for: .scrollContent)
        .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
        .navigationTitle("Медиатека")
        .toolbarTitleDisplayMode(.inlineLarge)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    Task { try? await api.bootstrapAllData() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("Обновить медиатеку")

                Button(action: onOpenSettings) {
                    Image(systemName: "slider.horizontal.3")
                }
                .accessibilityLabel("Настройки")
            }
        }
        .refreshable {
            try? await api.bootstrapAllData()
        }
    }

    private func libraryCategoryRow(icon: String, title: String, countText: String?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 22, weight: .regular))
                .foregroundStyle(theme.accentColor)
                .frame(width: 32, alignment: .center)

            Text(title)
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(.primary)

            Spacer()

            if let countText {
                Text(countText)
                    .font(.system(size: 15))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 20)
        .frame(height: 52)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var recentlyAddedGridSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Недавно добавленное")
                .font(.system(size: 22, weight: .bold))
                .tracking(-0.2)

            if api.playlists.isEmpty && !api.isAuthenticated {
                VStack(spacing: 12) {
                    Text("Войдите в аккаунт SoundCloud, чтобы синхронизировать ваши плейлисты и лайки.")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Настроить аккаунт", action: onOpenSettings)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 20)
                        .frame(height: 40)
                        .background(Capsule().fill(theme.accentColor))
                        .buttonStyle(AppleMusicButtonStyle())
                }
                .padding(22)
                .frame(maxWidth: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(theme.cardBackground(in: systemScheme))
                )
            } else {
                LazyVGrid(columns: gridColumns, spacing: 20) {
                    NavigationLink {
                        PlaylistDetailView(mode: .liked)
                    } label: {
                        VStack(alignment: .leading, spacing: 7) {
                            GeometryReader { geo in
                                ZStack {
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(
                                            LinearGradient(
                                                colors: [theme.accentColor, theme.accentColor.opacity(0.55)],
                                                startPoint: .topLeading,
                                                endPoint: .bottomTrailing
                                            )
                                        )
                                    Image(systemName: "heart.fill")
                                        .font(.system(size: 44, weight: .bold))
                                        .foregroundStyle(.white)
                                }
                                .frame(width: geo.size.width, height: geo.size.width)
                            }
                            .aspectRatio(1, contentMode: .fit)

                            Text("Любимые треки")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)

                            Text(TimeFormatter.russianTrackCount(api.likedTracks.count))
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.96))

                    ForEach(api.playlists) { playlist in
                        NavigationLink {
                            PlaylistDetailView(mode: .playlist(playlist))
                        } label: {
                            VStack(alignment: .leading, spacing: 7) {
                                GeometryReader { geo in
                                    ArtworkImageView(
                                        url: playlist.highResArtworkURL,
                                        cornerRadius: 14,
                                        placeholderIcon: "music.note.list"
                                    )
                                    .frame(width: geo.size.width, height: geo.size.width)
                                }
                                .aspectRatio(1, contentMode: .fit)

                                Text(playlist.displayTitle)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)

                                Text(playlist.authorName)
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.96))
                    }
                }
            }
        }
    }
}

// MARK: - Экран всех плейлистов («Медиатека -> Плейлисты»)

struct AllPlaylistsListView: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var theme = ThemeManager.shared
    @State private var filterText: String = ""

    private var filtered: [SCPlaylist] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return api.playlists }
        return api.playlists.filter {
            $0.displayTitle.lowercased().contains(q) || $0.authorName.lowercased().contains(q)
        }
    }

    var body: some View {
        List {
            ForEach(filtered) { playlist in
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
                                .lineLimit(1)
                            Text("\(playlist.authorName) • \(TimeFormatter.russianTrackCount(playlist.resolvedTrackCount))")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .listRowBackground(theme.backgroundColor(in: systemScheme))
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .contentMargins(.bottom, 130, for: .scrollContent)
        .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
        .navigationTitle("Плейлисты")
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $filterText, prompt: "Найти плейлист")
    }
}

// MARK: - Экран подписок («Медиатека -> Артисты»)

struct FollowedArtistsListView: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var theme = ThemeManager.shared
    @State private var filterText: String = ""

    private var filtered: [SCUser] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return api.followedArtists }
        return api.followedArtists.filter {
            $0.username.lowercased().contains(q) || $0.displayName.lowercased().contains(q)
        }
    }

    var body: some View {
        List {
            ForEach(filtered) { artist in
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
                            Text("\(TimeFormatter.compactCount(artist.followersCount)) подписчиков")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .listRowBackground(theme.backgroundColor(in: systemScheme))
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .contentMargins(.bottom, 130, for: .scrollContent)
        .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
        .navigationTitle("Артисты")
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $filterText, prompt: "Найти артиста")
    }
}
