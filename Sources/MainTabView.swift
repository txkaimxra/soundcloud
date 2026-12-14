import SwiftUI

enum MainTab: Hashable {
    case home
    case stream
    case library
    case search
}

struct MainTabView: View {
    @ObservedObject private var theme = ThemeManager.shared
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var api = SoundCloudAPI.shared

    @State private var selectedTab: MainTab = .home
    @State private var isFullPlayerPresented: Bool = false
    @State private var isSettingsPresented: Bool = false

    @Namespace private var playerNamespace

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("Главная", systemImage: "house.fill", value: MainTab.home) {
                NavigationStack {
                    HomeView(onOpenSettings: { isSettingsPresented = true })
                }
            }

            Tab("Поток", systemImage: "waveform", value: MainTab.stream) {
                NavigationStack {
                    StreamView(onOpenSettings: { isSettingsPresented = true })
                }
            }

            Tab("Медиатека", systemImage: "square.stack.fill", value: MainTab.library) {
                NavigationStack {
                    LibraryView(onOpenSettings: { isSettingsPresented = true })
                }
            }

            Tab(value: MainTab.search, role: .search) {
                NavigationStack {
                    SearchView()
                }
            } label: {
                Label("Поиск", systemImage: "magnifyingglass")
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory {
            MiniPlayerBar(
                onExpand: {
                    isFullPlayerPresented = true
                }
            )
            .matchedTransitionSource(id: "miniPlayer", in: playerNamespace)
        }
        .tint(theme.accentColor)
        .preferredColorScheme(theme.themeMode.preferredColorScheme)
        .fullScreenCover(isPresented: $isFullPlayerPresented) {
            FullPlayerView(
                onDismiss: {
                    isFullPlayerPresented = false
                }
            )
            .navigationTransition(.zoom(sourceID: "miniPlayer", in: playerNamespace))
        }
        .sheet(isPresented: $isSettingsPresented) {
            SettingsSheetView()
                .preferredColorScheme(theme.themeMode.preferredColorScheme)
                .tint(theme.accentColor)
        }
        .task {
            try? await api.bootstrapAllData()
        }
    }
}

// MARK: - Универсальная строка трека в стиле Apple Music со свайп-действиями и контекстным меню

struct TrackRowView: View {
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var cache = OfflineCacheManager.shared
    @ObservedObject private var theme = ThemeManager.shared

    let track: SCTrack
    var contextQueue: [SCTrack]? = nil
    var showArtwork: Bool = true
    var subtitlePrefix: String? = nil

    var body: some View {
        let isCurrent = (player.currentTrack?.id == track.id)
        let isLiked = api.isTrackLiked(track.id)
        let isOffline = cache.isTrackCached(track.id)
        let downloadProgress = cache.activeTrackDownloads[track.id]

        Button {
            if isCurrent {
                player.togglePlayPause()
            } else {
                player.playTrack(track, in: contextQueue)
            }
        } label: {
            HStack(spacing: 12) {
                if showArtwork {
                    ZStack {
                        ArtworkImageView(
                            url: track.highResArtworkURL,
                            trackId: track.id,
                            cornerRadius: 10
                        )
                        .frame(width: 48, height: 48)

                        if isCurrent {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.black.opacity(0.40))
                                .frame(width: 48, height: 48)
                            Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(.white)
                                .symbolEffect(.variableColor.iterative, isActive: player.isPlaying)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(track.displayTitle)
                            .font(.system(size: 16, weight: isCurrent ? .semibold : .regular))
                            .foregroundStyle(isCurrent ? theme.accentColor : Color.primary)
                            .lineLimit(1)

                        if track.isPreviewOnly {
                            Text("Go+")
                                .font(.system(size: 9, weight: .bold))
                                .lineLimit(1)
                                .fixedSize()
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(theme.accentColor.opacity(0.16)))
                                .foregroundStyle(theme.accentColor)
                        }
                    }

                    HStack(spacing: 5) {
                        if isOffline {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        } else if let progress = downloadProgress {
                            ProgressView(value: progress)
                                .frame(width: 28)
                        }

                        if let prefix = subtitlePrefix, !prefix.isEmpty {
                            Text("\(prefix) • \(track.artistName)")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } else {
                            Text(track.artistName)
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }

                Spacer(minLength: 6)

                if isLiked {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(theme.accentColor)
                }

                Text(track.formattedDuration)
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)

                Menu {
                    trackMenuActions(isLiked: isLiked, isOffline: isOffline)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 36)
                        .contentShape(Rectangle())
                }
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.98))
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                player.insertNextInQueue(track)
            } label: {
                Label("Следующим", systemImage: "text.line.first.and.arrowtriangle.forward")
            }
            .tint(.indigo)

            Button {
                Task { try? await api.toggleLike(for: track) }
            } label: {
                Label(isLiked ? "Убрать лайк" : "Любимое", systemImage: isLiked ? "heart.slash.fill" : "heart.fill")
            }
            .tint(.pink)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if isOffline {
                Button(role: .destructive) {
                    cache.removeCachedTrack(track.id)
                } label: {
                    Label("Удалить кэш", systemImage: "trash.fill")
                }
            } else {
                Button {
                    Task { try? await cache.downloadTrack(track) }
                } label: {
                    Label("Скачать", systemImage: "arrow.down.circle.fill")
                }
                .tint(theme.accentColor)
            }
        }
    }

    @ViewBuilder
    private func trackMenuActions(isLiked: Bool, isOffline: Bool) -> some View {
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
            player.startTrackRadio(from: track)
        } label: {
            Label("Радио по треку", systemImage: "dot.radiowaves.left.and.right")
        }

        Divider()

        Button {
            Task { try? await api.toggleLike(for: track) }
        } label: {
            Label(
                isLiked ? "Удалить из «Любимых треков»" : "Добавить в «Любимые треки»",
                systemImage: isLiked ? "heart.slash" : "heart"
            )
        }

        Button {
            Task {
                do {
                    try await api.repostTrack(trackID: track.id)
                    player.showToast("Репост опубликован в поток")
                } catch {
                    player.showToast(error.localizedDescription)
                }
            }
        } label: {
            Label("Репостнуть в поток", systemImage: "arrow.2.squarepath")
        }

        if isOffline {
            Button(role: .destructive) {
                cache.removeCachedTrack(track.id)
            } label: {
                Label("Удалить из скачанного", systemImage: "trash")
            }
        } else {
            Button {
                Task { try? await cache.downloadTrack(track) }
            } label: {
                Label("Скачать офлайн", systemImage: "arrow.down.circle")
            }
        }

        if let link = track.permalinkURL {
            Button {
                UIPasteboard.general.string = link
            } label: {
                Label("Скопировать ссылку", systemImage: "link")
            }
        }
    }
}
