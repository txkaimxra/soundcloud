import SwiftUI
import UIKit

struct LibraryView: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var cache = OfflineCacheManager.shared
    @ObservedObject private var theme = ThemeManager.shared

    let onOpenSettings: () -> Void

    @State private var showCreatePlaylistSheet: Bool = false

    private let gridColumns = [
        GridItem(.flexible(), spacing: 16),
        GridItem(.flexible(), spacing: 16)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Шапка «Медиатека» 1-в-1 Apple Music iOS 26: заголовок 32pt .bold и стеклянная капсула 36pt (+ / Обновить / Настройки)
                HStack(alignment: .center, spacing: 12) {
                    Text("Медиатека")
                        .font(.system(size: 32, weight: .bold))
                        .tracking(-0.3)
                        .foregroundStyle(.primary)

                    Spacer()

                    HStack(spacing: 2) {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            showCreatePlaylistSheet = true
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.primary)
                                .frame(width: 36, height: 36)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.88))
                        .accessibilityLabel("Создать плейлист")

                        Button {
                            Task { try? await api.bootstrapAllData() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.primary)
                                .frame(width: 36, height: 36)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.88))
                        .accessibilityLabel("Обновить медиатеку")

                        Button(action: onOpenSettings) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.primary)
                                .frame(width: 36, height: 36)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.88))
                        .accessibilityLabel("Настройки")
                    }
                    .padding(.horizontal, 4)
                    .frame(height: 36)
                    .interactiveGlassCapsule()
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                // Строки категорий 1-в-1 Apple Music iOS 26 (Плейлисты, Артисты, Альбомы, Любимые треки, Скачанное)
                VStack(spacing: 0) {
                    NavigationLink {
                        AllPlaylistsListView()
                    } label: {
                        libraryCategoryRow(
                            icon: "music.note.list",
                            title: "Плейлисты"
                        )
                    }
                    .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.98))

                    Divider().padding(.leading, 52)

                    NavigationLink {
                        FollowedArtistsListView()
                    } label: {
                        libraryCategoryRow(
                            icon: "music.mic",
                            title: "Артисты"
                        )
                    }
                    .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.98))

                    Divider().padding(.leading, 52)

                    NavigationLink {
                        SavedAlbumsGridView()
                    } label: {
                        libraryCategoryRow(
                            icon: "square.stack",
                            title: "Альбомы"
                        )
                    }
                    .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.98))

                    Divider().padding(.leading, 52)

                    NavigationLink {
                        PlaylistDetailView(mode: .liked)
                    } label: {
                        libraryCategoryRow(
                            icon: "heart",
                            title: "Любимые треки"
                        )
                    }
                    .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.98))

                    Divider().padding(.leading, 52)

                    NavigationLink {
                        PlaylistDetailView(mode: .offline)
                    } label: {
                        libraryCategoryRow(
                            icon: "arrow.down.circle",
                            title: "Скачанное"
                        )
                    }
                    .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.98))

                    Divider().padding(.leading, 52)

                    NavigationLink {
                        ListeningStatsView()
                    } label: {
                        libraryCategoryRow(
                            icon: "chart.bar.fill",
                            title: "Статистика"
                        )
                    }
                    .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.98))

                    Divider().padding(.leading, 52)
                }

                // Секция «Недавно добавленное» — сетка 2 колонки (избранные альбомы + плейлисты карточками!)
                recentlyAddedGridSection
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
            }
        }
        .contentMargins(.bottom, 24, for: .scrollContent)
        .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .refreshable {
            try? await api.bootstrapAllData()
        }
        .sheet(isPresented: $showCreatePlaylistSheet) {
            CreatePlaylistSheetView()
                .preferredColorScheme(theme.themeMode.preferredColorScheme)
                .tint(theme.accentColor)
        }
    }

    private func libraryCategoryRow(icon: String, title: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(Color.primary)
                .frame(width: 28, alignment: .center)

            Text(title)
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(.primary)

            Spacer()

            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .frame(height: 46)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var recentlyAddedGridSection: some View {
        let collections = api.recentLibraryCollections

        VStack(alignment: .leading, spacing: 14) {
            Text("Недавно добавленное")
                .font(.system(size: 20, weight: .bold))
                .tracking(-0.2)

            if collections.isEmpty && !api.isAuthenticated {
                VStack(spacing: 12) {
                    Text("Войдите в аккаунт SoundCloud, чтобы синхронизировать ваши альбомы, плейлисты и лайки.")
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
                    // Карточки всех избранных альбомов и плейлистов
                    ForEach(collections) { item in
                        NavigationLink {
                            if item.isAlbumRelease {
                                ReleaseDetailView(target: .album(item))
                            } else {
                                PlaylistDetailView(mode: .playlist(item))
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                GeometryReader { geo in
                                    ArtworkImageView(
                                        url: item.highResArtworkURL,
                                        cornerRadius: 12,
                                        placeholderIcon: item.isAlbumRelease ? "square.stack" : "music.note.list"
                                    )
                                    .frame(width: geo.size.width, height: geo.size.width)
                                }
                                .aspectRatio(1, contentMode: .fit)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.displayTitle)
                                        .font(.system(size: 14, weight: .regular))
                                        .lineSpacing(1)
                                        .foregroundStyle(.primary)
                                        .multilineTextAlignment(.leading)
                                        .lineLimit(1)

                                    Text(item.authorName)
                                        .font(.system(size: 13, weight: .regular))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                        .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.96))
                    }

                    // Карточка «Любимые треки»
                    NavigationLink {
                        PlaylistDetailView(mode: .liked)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            GeometryReader { geo in
                                ZStack {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(
                                            LinearGradient(
                                                colors: [theme.accentColor, theme.accentColor.opacity(0.55)],
                                                startPoint: .topLeading,
                                                endPoint: .bottomTrailing
                                            )
                                        )
                                    Image(systemName: "heart.fill")
                                        .font(.system(size: 42, weight: .bold))
                                        .foregroundStyle(.white)
                                }
                                .frame(width: geo.size.width, height: geo.size.width)
                            }
                            .aspectRatio(1, contentMode: .fit)

                            VStack(alignment: .leading, spacing: 2) {
                                Text("Любимые треки")
                                    .font(.system(size: 14, weight: .regular))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)

                                Text(TimeFormatter.russianTrackCount(api.likedTracks.count))
                                    .font(.system(size: 13, weight: .regular))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.96))
                }
            }
        }
    }
}

// MARK: - Экран избранных альбомов («Медиатека -> Альбомы», сетка 2 колонки)

struct SavedAlbumsGridView: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var theme = ThemeManager.shared
    @State private var filterText: String = ""

    private let gridColumns = [
        GridItem(.flexible(), spacing: 16),
        GridItem(.flexible(), spacing: 16)
    ]

    private var filtered: [SCPlaylist] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return api.savedAlbums }
        return api.savedAlbums.filter {
            $0.displayTitle.lowercased().contains(q) || $0.authorName.lowercased().contains(q)
        }
    }

    var body: some View {
        ScrollView {
            if filtered.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "square.stack")
                        .font(.system(size: 38))
                        .foregroundStyle(.secondary)
                        .padding(.top, 56)
                    Text("Избранных альбомов пока нет")
                        .font(.system(size: 17, weight: .semibold))
                    Text("Нажмите звёздочку ★ на странице любого альбома или сингла, чтобы сохранить его в медиатеку.")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }
                .frame(maxWidth: .infinity)
            } else {
                LazyVGrid(columns: gridColumns, spacing: 20) {
                    ForEach(filtered) { album in
                        NavigationLink {
                            ReleaseDetailView(target: .album(album))
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                GeometryReader { geo in
                                    ArtworkImageView(
                                        url: album.highResArtworkURL,
                                        cornerRadius: 12,
                                        placeholderIcon: "square.stack"
                                    )
                                    .frame(width: geo.size.width, height: geo.size.width)
                                }
                                .aspectRatio(1, contentMode: .fit)

                                Text(album.displayTitle)
                                    .font(.system(size: 14, weight: .regular))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)

                                Text(album.authorName)
                                    .font(.system(size: 13, weight: .regular))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.96))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
        }
        .contentMargins(.bottom, 24, for: .scrollContent)
        .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
        .toolbar(.visible, for: .navigationBar)
        .navigationTitle("Альбомы")
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $filterText, prompt: "Найти альбом")
    }
}

// MARK: - Экран всех плейлистов («Медиатека -> Плейлисты») с кнопкой создания «+»

struct AllPlaylistsListView: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var theme = ThemeManager.shared
    @ObservedObject private var player = AudioPlayerManager.shared

    @State private var filterText: String = ""
    @State private var showCreateSheet: Bool = false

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
                let isOwn = (playlist.user?.id != nil && playlist.user?.id == api.currentUser?.id)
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
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) {
                        Task {
                            if isOwn {
                                try? await api.deletePlaylist(playlistID: playlist.id)
                                player.showToast("Плейлист удалён", icon: "trash")
                            } else {
                                _ = try? await api.togglePlaylistLike(playlist)
                                player.showToast("Удалено из медиатеки", icon: "trash")
                            }
                        }
                    } label: {
                        Label("Удалить", systemImage: "trash")
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .contentMargins(.bottom, 24, for: .scrollContent)
        .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
        .toolbar(.visible, for: .navigationBar)
        .navigationTitle("Плейлисты")
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $filterText, prompt: "Найти плейлист")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showCreateSheet = true
                } label: {
                    Image(systemName: "plus")
                        .fontWeight(.semibold)
                }
                .accessibilityLabel("Создать новый плейлист")
            }
        }
        .sheet(isPresented: $showCreateSheet) {
            CreatePlaylistSheetView()
                .preferredColorScheme(theme.themeMode.preferredColorScheme)
                .tint(theme.accentColor)
        }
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
                    ArtistProfileView(artist: artist)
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
        .contentMargins(.bottom, 24, for: .scrollContent)
        .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
        .toolbar(.visible, for: .navigationBar)
        .navigationTitle("Артисты")
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $filterText, prompt: "Найти артиста")
    }
}

// MARK: - Шторка создания нового плейлиста

struct CreatePlaylistSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var theme = ThemeManager.shared

    var initialTrack: SCTrack? = nil
    var onCreated: ((SCPlaylist) -> Void)? = nil

    @State private var title: String = ""
    @State private var isPrivate: Bool = false
    @State private var isSaving: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Название плейлиста", text: $title)
                        .font(.system(size: 17, weight: .medium))

                    Toggle("Приватный плейлист", isOn: $isPrivate)
                } header: {
                    Text("Новый плейлист")
                } footer: {
                    if let tr = initialTrack {
                        Text("В плейлист сразу добавится трек «\(tr.displayTitle)».")
                    } else {
                        Text("Плейлист синхронизируется с вашим аккаунтом SoundCloud и появится на iPhone и ПК.")
                    }
                }
            }
            .navigationTitle("Создать плейлист")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        createAction()
                    } label: {
                        if isSaving {
                            ProgressView()
                        } else {
                            Text("Создать")
                                .fontWeight(.semibold)
                        }
                    }
                    .disabled(isSaving || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func createAction() {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSaving = true
        Task {
            do {
                let tracks = initialTrack.map { [$0] } ?? []
                let created = try await api.createPlaylist(title: trimmed, isPrivate: isPrivate, initialTracks: tracks)
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                player.showToast("Плейлист «\(created.displayTitle)» создан", icon: "checkmark.circle.fill")
                onCreated?(created)
                dismiss()
            } catch {
                player.showToast(error.localizedDescription, icon: "exclamationmark.triangle")
            }
            isSaving = false
        }
    }
}

// MARK: - Шторка добавления трека в плейлист («Добавить в плейлист…»)

struct AddToPlaylistSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var theme = ThemeManager.shared

    let track: SCTrack

    @State private var showCreateNew: Bool = false
    @State private var addingToID: Int? = nil

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        showCreateNew = true
                    } label: {
                        HStack(spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(theme.accentColor.opacity(0.15))
                                    .frame(width: 46, height: 46)
                                Image(systemName: "plus")
                                    .font(.system(size: 20, weight: .bold))
                                    .foregroundStyle(theme.accentColor)
                            }
                            Text("Новый плейлист…")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(theme.accentColor)
                        }
                        .padding(.vertical, 2)
                    }
                }

                Section("Ваши плейлисты") {
                    let editable = api.editableUserPlaylists
                    if editable.isEmpty {
                        Text("У вас пока нет собственных плейлистов. Нажмите «Новый плейлист…» выше.")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    } else {
                        ForEach(editable) { pl in
                            Button {
                                addTrackTo(pl)
                            } label: {
                                HStack(spacing: 12) {
                                    ArtworkImageView(
                                        url: pl.highResArtworkURL,
                                        cornerRadius: 8,
                                        placeholderIcon: "music.note.list"
                                    )
                                    .frame(width: 46, height: 46)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(pl.displayTitle)
                                            .font(.system(size: 16, weight: .medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text(TimeFormatter.russianTrackCount(pl.resolvedTrackCount))
                                            .font(.system(size: 13))
                                            .foregroundStyle(.secondary)
                                    }

                                    Spacer()

                                    if addingToID == pl.id {
                                        ProgressView()
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                            .disabled(addingToID != nil)
                        }
                    }
                }
            }
            .navigationTitle("Добавить в плейлист")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Отмена") { dismiss() }
                }
            }
            .sheet(isPresented: $showCreateNew) {
                CreatePlaylistSheetView(initialTrack: track) { _ in
                    dismiss()
                }
                .preferredColorScheme(theme.themeMode.preferredColorScheme)
                .tint(theme.accentColor)
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func addTrackTo(_ pl: SCPlaylist) {
        addingToID = pl.id
        Task {
            do {
                try await api.addTrack(track, toPlaylist: pl.id)
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                player.showToast("Добавлено в «\(pl.displayTitle)»", icon: "checkmark.circle.fill")
                dismiss()
            } catch {
                player.showToast(error.localizedDescription, icon: "exclamationmark.triangle")
            }
            addingToID = nil
        }
    }
}
