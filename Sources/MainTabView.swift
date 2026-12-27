import SwiftUI
import UIKit

enum MainTab: Hashable {
    case home
    case stream
    case library
    case search
}

// MARK: - Глобальный роутер пуш-страниц (открывает Артиста и Альбом/Сингл полноценной страницей без модальных шторок)

enum AppNavigationRoute: Hashable {
    case artist(SCUser)
    case release(ReleaseDetailTarget)
    case collection(CollectionDetailMode)
    case chat
    case chatThread(SCUser, String?)
}

@MainActor
final class AppRouter: ObservableObject {
    static let shared = AppRouter()

    @Published var pendingRoute: AppNavigationRoute? = nil
    @Published var requestDismissFullPlayer: Bool = false
    @Published var requestedTab: MainTab? = nil

    func navigateFromAnywhere(_ route: AppNavigationRoute) {
        requestDismissFullPlayer = true
        pendingRoute = route
    }

    func switchToTab(_ tab: MainTab) {
        requestedTab = tab
    }
}

private struct AppRouteDestinationsModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .navigationDestination(for: AppNavigationRoute.self) { route in
                switch route {
                case .artist(let artist):
                    ArtistProfileView(artist: artist)
                case .release(let target):
                    ReleaseDetailView(target: target)
                case .collection(let mode):
                    PlaylistDetailView(mode: mode)
                case .chat:
                    ChatInboxView()
                case .chatThread(let peer, let convID):
                    ChatThreadView(peer: peer, conversationID: convID)
                }
            }
    }
}

extension View {
    fileprivate func withAppRouteDestinations() -> some View {
        modifier(AppRouteDestinationsModifier())
    }
}

struct MainTabView: View {
    @Environment(\.scenePhase) private var scenePhase

    @ObservedObject private var theme = ThemeManager.shared
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var router = AppRouter.shared

    @State private var selectedTab: MainTab
    @State private var isFullPlayerPresented: Bool = false
    @State private var fullPlayerInitialMode: PlayerCenterMode = .artwork
    @State private var isSettingsPresented: Bool = false
    @State private var isConnectPresented: Bool = false

    @State private var homePath = NavigationPath()
    @State private var streamPath = NavigationPath()
    @State private var libraryPath = NavigationPath()
    @State private var searchPath = NavigationPath()

    init() {
        switch DemoScreenshotSeeder.activeScene {
        case .stream:
            _selectedTab = State(initialValue: .stream)
        case .library:
            _selectedTab = State(initialValue: .library)
        case .search:
            _selectedTab = State(initialValue: .search)
        default:
            _selectedTab = State(initialValue: .home)
        }
    }

    @Namespace private var playerNamespace

    var body: some View {
        ZStack(alignment: .top) {
            // Скрытый хост WKWebView (>= 220x220 по требованиям YouTube IFrame API) для резервного плеера YT Official
            YouTubeEmbedHostView()
                .frame(width: 220, height: 220)
                .opacity(0.001)
                .allowsHitTesting(false)

            TabView(selection: $selectedTab) {
                Tab("Главная", systemImage: "house.fill", value: MainTab.home) {
                    NavigationStack(path: $homePath) {
                        HomeView(
                            onOpenSettings: { isSettingsPresented = true },
                            onOpenConnect: { isConnectPresented = true },
                            onOpenChat: { homePath.append(AppNavigationRoute.chat) }
                        )
                        .withAppRouteDestinations()
                    }
                }

                Tab("Поток", systemImage: "dot.radiowaves.left.and.right", value: MainTab.stream) {
                    NavigationStack(path: $streamPath) {
                        StreamView(onOpenSettings: { isSettingsPresented = true })
                            .withAppRouteDestinations()
                    }
                }

                Tab("Медиатека", systemImage: "square.stack.fill", value: MainTab.library) {
                    NavigationStack(path: $libraryPath) {
                        LibraryView(onOpenSettings: { isSettingsPresented = true })
                            .withAppRouteDestinations()
                    }
                }

                Tab(value: MainTab.search, role: .search) {
                    NavigationStack(path: $searchPath) {
                        SearchView()
                            .withAppRouteDestinations()
                    }
                }
            }
            .tabBarMinimizeBehavior(.onScrollDown)
            .tabViewBottomAccessory {
                MiniPlayerBar(
                    onExpand: {
                        fullPlayerInitialMode = .artwork
                        isFullPlayerPresented = true
                    }
                )
                .matchedTransitionSource(id: "miniPlayer", in: playerNamespace) { source in
                    source
                        .background(.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                }
            }

            // Глобальный стеклянный ToastOverlay (1.8 сек, хаптик) для всех вкладок
            if !isFullPlayerPresented, let toast = player.statusToastMessage {
                ToastOverlayView(message: toast, icon: player.statusToastIcon)
                    .padding(.top, 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(95)
            }
        }
        .tint(theme.accentColor)
        .preferredColorScheme(theme.themeMode.preferredColorScheme)
        .fullScreenCover(isPresented: $isFullPlayerPresented) {
            FullPlayerView(
                initialCenterMode: fullPlayerInitialMode,
                onDismiss: {
                    isFullPlayerPresented = false
                }
            )
            .preferredColorScheme(.dark)
            .presentationBackground(.black)
            .navigationTransition(.zoom(sourceID: "miniPlayer", in: playerNamespace))
        }
        .sheet(isPresented: $isSettingsPresented) {
            SettingsSheetView()
                .preferredColorScheme(theme.themeMode.preferredColorScheme)
                .tint(theme.accentColor)
        }
        .sheet(isPresented: $isConnectPresented) {
            ConnectDevicesSheetView()
                .preferredColorScheme(theme.themeMode.preferredColorScheme)
                .tint(theme.accentColor)
        }
        .onChange(of: router.requestedTab) { _, tab in
            guard let tab else { return }
            router.requestedTab = nil
            selectedTab = tab
        }
        .onChange(of: router.pendingRoute) { _, route in
            guard let route else { return }
            router.pendingRoute = nil
            let wasPlayerOpen = isFullPlayerPresented
            if router.requestDismissFullPlayer && isFullPlayerPresented {
                isFullPlayerPresented = false
            }
            router.requestDismissFullPlayer = false

            if wasPlayerOpen {
                // Сразу после сворачивания полноэкранного плеера пушим полноценную страницу на активную вкладку (120fps без двойного рендера)
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 160_000_000)
                    pushRouteOnActiveTab(route)
                }
            } else {
                pushRouteOnActiveTab(route)
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard DemoScreenshotSeeder.activeScene == nil else { return }
            if newPhase == .active {
                RemoteConnectManager.shared.refreshDiscovery()
                if !CloudXChatManager.shared.isConnected {
                    CloudXChatManager.shared.start()
                }
            } else if newPhase == .background || newPhase == .inactive {
                player.savePlaybackState()
                if newPhase == .background {
                    player.deactivateAudioSessionIfIdle(immediate: true)
                }
            }
        }
        .task {
            guard DemoScreenshotSeeder.activeScene == nil else { return }
            RemoteConnectManager.shared.start()
            CloudXChatManager.shared.start()
            try? await api.bootstrapAllData()
        }
    }

    private func pushRouteOnActiveTab(_ route: AppNavigationRoute) {
        switch selectedTab {
        case .home:
            homePath.append(route)
        case .stream:
            streamPath.append(route)
        case .library:
            libraryPath.append(route)
        case .search:
            searchPath.append(route)
        }
    }
}

// MARK: - Универсальная строка трека Apple Music (обложка 46×46 cornerRadius 7, название 16pt, артист 13pt, длительность 13pt)

struct TrackRowView: View {
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var cache = OfflineCacheManager.shared
    @ObservedObject private var theme = ThemeManager.shared

    let track: SCTrack
    var contextQueue: [SCTrack]? = nil
    var showArtwork: Bool = true
    var subtitlePrefix: String? = nil
    var onRemoveFromPlaylist: (() -> Void)? = nil

    @State private var shareSheetItem: ShareSheetItem?
    @State private var showAudioSourceSheet: Bool = false
    @State private var showAddToPlaylistSheet: Bool = false
    @State private var showShareToChatSheet: Bool = false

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
                            cornerRadius: 7
                        )
                        .frame(width: 46, height: 46)

                        if isCurrent {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.black.opacity(0.40))
                                .frame(width: 46, height: 46)
                            Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.white)
                                .symbolEffect(.variableColor.iterative, isActive: player.isPlaying)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(track.displayTitle)
                            .font(.system(size: 16, weight: isCurrent ? .medium : .regular))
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
                                .font(.system(size: 13, weight: .regular))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } else {
                            Text(track.artistName)
                                .font(.system(size: 13, weight: .regular))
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
                    .font(.system(size: 13, weight: .regular))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)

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
        .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.98, response: 0.22, dampingFraction: 0.80))
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                player.insertNextInQueue(track)
            } label: {
                Label("Следующим", systemImage: "text.line.first.and.arrowtriangle.forward")
            }
            .tint(.indigo)

            Button {
                let willLike = !isLiked
                Task {
                    try? await api.toggleLike(for: track)
                    if RemoteConnectManager.shared.isControllingRemote && player.currentTrack?.id == track.id {
                        RemoteConnectManager.shared.sendAction("like")
                    }
                    player.showToast(
                        willLike ? "Добавлено в любимые" : "Удалено из любимых",
                        icon: willLike ? "heart.fill" : "heart.slash"
                    )
                }
            } label: {
                Label(isLiked ? "Убрать лайк" : "Любимое", systemImage: isLiked ? "heart.slash.fill" : "heart.fill")
            }
            .tint(.pink)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if isOffline {
                Button(role: .destructive) {
                    cache.removeCachedTrack(track.id)
                    player.showToast("Удалено из кэша", icon: "trash")
                } label: {
                    Label("Удалить кэш", systemImage: "trash.fill")
                }
            } else {
                Button {
                    Task {
                        try? await cache.downloadTrack(track)
                        player.showToast("Сохранено офлайн", icon: "arrow.down.circle.fill")
                    }
                } label: {
                    Label("Скачать", systemImage: "arrow.down.circle.fill")
                }
                .tint(theme.accentColor)
            }
        }
        .sheet(item: $shareSheetItem) { payload in
            ActivityShareSheet(items: payload.items)
                .ignoresSafeArea()
        }
        .sheet(isPresented: $showAudioSourceSheet) {
            AudioSourcePickerSheetView(track: track)
        }
        .sheet(isPresented: $showAddToPlaylistSheet) {
            AddToPlaylistSheetView(track: track)
                .preferredColorScheme(theme.themeMode.preferredColorScheme)
                .tint(theme.accentColor)
        }
        .sheet(isPresented: $showShareToChatSheet) {
            ShareTrackToChatSheetView(track: track)
                .preferredColorScheme(theme.themeMode.preferredColorScheme)
                .tint(theme.accentColor)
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
            showAddToPlaylistSheet = true
        } label: {
            Label("Добавить в плейлист…", systemImage: "text.badge.plus")
        }

        if let onRemoveFromPlaylist {
            Button(role: .destructive) {
                onRemoveFromPlaylist()
            } label: {
                Label("Убрать из плейлиста", systemImage: "minus.circle")
            }
        }

        Button {
            AppRouter.shared.navigateFromAnywhere(.release(.single(track, resolveParentAlbum: true)))
        } label: {
            Label("Перейти к релизу", systemImage: "square.stack")
        }

        if let artist = track.user {
            Button {
                AppRouter.shared.navigateFromAnywhere(.artist(artist))
            } label: {
                Label("Перейти к артисту", systemImage: "person.crop.circle")
            }
        }

        Button {
            showAudioSourceSheet = true
        } label: {
            Label("Выбрать источник звука", systemImage: "waveform.badge.magnifyingglass")
        }

        Button {
            player.startTrackRadio(from: track)
        } label: {
            Label("Радио по треку", systemImage: "dot.radiowaves.left.and.right")
        }

        Divider()

        Button {
            let willLike = !isLiked
            Task {
                try? await api.toggleLike(for: track)
                if RemoteConnectManager.shared.isControllingRemote && player.currentTrack?.id == track.id {
                    RemoteConnectManager.shared.sendAction("like")
                }
                player.showToast(
                    willLike ? "Добавлено в любимые" : "Удалено из любимых",
                    icon: willLike ? "heart.fill" : "heart.slash"
                )
            }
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
                    player.showToast("Репост опубликован в поток", icon: "arrow.2.squarepath")
                } catch {
                    player.showToast(error.localizedDescription, icon: "exclamationmark.triangle")
                }
            }
        } label: {
            Label("Репостнуть в поток", systemImage: "arrow.2.squarepath")
        }

        Button {
            showShareToChatSheet = true
        } label: {
            Label("Отправить в чат", systemImage: "paperplane.fill")
        }

        Button {
            Task {
                let art = await ArtworkMemoryCache.shared.loadImage(url: track.highResArtworkURL, trackId: track.id)
                let pal: ExtractedPalette
                if let art {
                    pal = await ColorExtractor.extractPaletteAsync(from: art, cacheKey: track.highResArtworkURL?.absoluteString)
                } else {
                    pal = .fallback
                }
                if let card = ShareCardRenderer.renderCard(track: track, artwork: art, palette: pal) {
                    var items: [Any] = [card]
                    if let link = track.permalinkURL, let url = URL(string: link) {
                        items.append(url)
                    }
                    shareSheetItem = ShareSheetItem(items: items)
                }
            }
        } label: {
            Label("Поделиться карточкой", systemImage: "square.and.arrow.up")
        }

        if isOffline {
            Button(role: .destructive) {
                cache.removeCachedTrack(track.id)
                player.showToast("Удалено из кэша", icon: "trash")
            } label: {
                Label("Удалить из скачанного", systemImage: "trash")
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

        if let link = track.permalinkURL {
            Button {
                UIPasteboard.general.string = link
                player.showToast("Ссылка скопирована", icon: "link")
            } label: {
                Label("Скопировать ссылку", systemImage: "link")
            }
        }
    }
}

// MARK: - Глобальный стеклянный тост-оверлей

struct ToastOverlayView: View {
    let message: String
    let icon: String?

    var body: some View {
        HStack(spacing: 8) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
            }
            Text(message)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: Capsule())
        .shadow(color: Color.black.opacity(0.16), radius: 12, y: 5)
        .allowsHitTesting(false)
    }
}
