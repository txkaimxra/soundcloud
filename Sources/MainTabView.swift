import SwiftUI

enum MainTab: Int, CaseIterable, Identifiable {
    case home = 0
    case stream = 1
    case library = 2
    case search = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .home: return "Главная"
        case .stream: return "Поток"
        case .library: return "Медиатека"
        case .search: return "Поиск"
        }
    }

    var iconName: String {
        switch self {
        case .home: return "house.fill"
        case .stream: return "waveform"
        case .library: return "square.stack.fill"
        case .search: return "magnifyingglass"
        }
    }

    static let primaryCapsuleTabs: [MainTab] = [.home, .stream, .library]
}

struct MainTabView: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var theme = ThemeManager.shared
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var api = SoundCloudAPI.shared

    @State private var selectedTab: MainTab = .home
    @State private var isFullPlayerPresented: Bool = false
    @State private var isSettingsPresented: Bool = false

    @Namespace private var playerNamespace

    var body: some View {
        ZStack(alignment: .bottom) {
            // Основной контент активной вкладки
            ZStack {
                NavigationStack {
                    HomeView(onOpenSettings: { isSettingsPresented = true })
                }
                .opacity(selectedTab == .home ? 1 : 0)
                .allowsHitTesting(selectedTab == .home)

                NavigationStack {
                    StreamView(onOpenSettings: { isSettingsPresented = true })
                }
                .opacity(selectedTab == .stream ? 1 : 0)
                .allowsHitTesting(selectedTab == .stream)

                NavigationStack {
                    LibraryView(onOpenSettings: { isSettingsPresented = true })
                }
                .opacity(selectedTab == .library ? 1 : 0)
                .allowsHitTesting(selectedTab == .library)

                NavigationStack {
                    SearchView()
                }
                .opacity(selectedTab == .search ? 1 : 0)
                .allowsHitTesting(selectedTab == .search)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())

            // Плавающий стеклянный мини-плеер + разделённый таб-бар iOS 26 Liquid Glass
            if !isFullPlayerPresented {
                VStack(spacing: 8) {
                    MiniPlayerBar(
                        namespace: playerNamespace,
                        isExpanded: isFullPlayerPresented,
                        onExpand: {
                            withAnimation(.spring(response: 0.46, dampingFraction: 0.84)) {
                                isFullPlayerPresented = true
                            }
                        }
                    )

                    splitLiquidGlassTabBar
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 6)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(10)
            }

            // Полноэкранный плеер Apple Music iOS 26
            if isFullPlayerPresented {
                FullPlayerView(
                    namespace: playerNamespace,
                    onDismiss: {
                        withAnimation(.spring(response: 0.44, dampingFraction: 0.86)) {
                            isFullPlayerPresented = false
                        }
                    }
                )
                .transition(.asymmetric(
                    insertion: .move(edge: .bottom).combined(with: .opacity),
                    removal: .move(edge: .bottom).combined(with: .opacity)
                ))
                .zIndex(30)
            }
        }
        .tint(theme.accentColor)
        .preferredColorScheme(theme.themeMode.preferredColorScheme)
        .sheet(isPresented: $isSettingsPresented) {
            SettingsSheetView()
                .preferredColorScheme(theme.themeMode.preferredColorScheme)
                .tint(theme.accentColor)
        }
        .task {
            try? await api.bootstrapAllData()
        }
    }

    // MARK: - Разделённый стеклянный таб-бар iOS 26 (Основная капсула + круглая капсула «Поиск»)

    private var splitLiquidGlassTabBar: some View {
        let dark = theme.isDark(in: systemScheme)

        return HStack(spacing: 10) {
            // Основная капсула: Главная, Поток, Медиатека
            HStack(spacing: 4) {
                ForEach(MainTab.primaryCapsuleTabs) { tab in
                    let isSelected = (selectedTab == tab)
                    Button {
                        if selectedTab != tab {
                            UISelectionFeedbackGenerator().selectionChanged()
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.80)) {
                                selectedTab = tab
                            }
                        }
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: tab.iconName)
                                .font(.system(size: 18, weight: isSelected ? .semibold : .medium))
                            Text(tab.title)
                                .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(isSelected ? theme.accentColor : Color.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(dark ? Color.white.opacity(0.12) : theme.accentColor.opacity(0.13))
                            }
                        }
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 5)
            .frame(height: 58)
            .liquidGlassCapsule()

            // Отдельная круглая стеклянная капсула «Поиск» (роль .search из iOS 26)
            let isSearchSelected = (selectedTab == .search)
            Button {
                if selectedTab != .search {
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.80)) {
                        selectedTab = .search
                    }
                }
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: MainTab.search.iconName)
                        .font(.system(size: 19, weight: isSearchSelected ? .bold : .semibold))
                    Text(MainTab.search.title)
                        .font(.system(size: 9, weight: .semibold))
                }
                .foregroundStyle(isSearchSelected ? theme.accentColor : Color.secondary)
                .frame(width: 58, height: 58)
                .background {
                    if isSearchSelected {
                        Circle()
                            .fill(dark ? Color.white.opacity(0.14) : theme.accentColor.opacity(0.14))
                            .padding(4)
                    }
                }
                .liquidGlassCircle()
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - Нижний отступ прокрутки под плавающий мини-плеер и стеклянный таб-бар

struct FloatingBarsBottomSpacer: View {
    var body: some View {
        Color.clear.frame(height: 136)
    }
}

// MARK: - Универсальная строка трека со свайп-действиями и контекстным меню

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
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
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
                            cornerRadius: 8
                        )
                        .frame(width: 48, height: 48)

                        if isCurrent {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.black.opacity(0.38))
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
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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

        Divider()

        Button {
            Task { try? await api.toggleLike(for: track) }
        } label: {
            Label(
                isLiked ? "Удалить из «Любимых треков»" : "Добавить в «Любимые треки»",
                systemImage: isLiked ? "heart.slash" : "heart"
            )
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
