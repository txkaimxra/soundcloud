import SwiftUI
import UIKit

enum MainTab: Hashable {
    case home
    case stream
    case library
    case search
}

struct MainTabView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var systemScheme

    @ObservedObject private var theme = ThemeManager.shared
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var api = SoundCloudAPI.shared

    @State private var selectedTab: MainTab = .home
    @State private var isFullPlayerPresented: Bool = false
    @State private var fullPlayerInitialMode: PlayerCenterMode = .artwork
    @State private var isSettingsPresented: Bool = false
    @State private var isDirectEQPresented: Bool = false
    @State private var didApplyScreenshotBoot: Bool = false

    // Перехват ссылок SoundCloud из буфера обмена
    @State private var pendingClipboardURL: String?
    @State private var lastPromptedClipboardURL: String?
    @State private var isResolvingClipboardLink: Bool = false
    @State private var resolvedCollectionForSheet: CollectionDetailMode?

    @Namespace private var playerNamespace
    @Namespace private var tabBarNamespace

    private let mainTabs: [(tab: MainTab, title: String, icon: String)] = [
        (.home, "Главная", "house.fill"),
        (.stream, "Поток", "dot.radiowaves.left.and.right"),
        (.library, "Медиатека", "square.stack.fill")
    ]

    var body: some View {
        ZStack(alignment: .top) {
            // Скрытый хост WKWebView (>= 220x220 по требованиям YouTube IFrame API) для резервного плеера YT Official
            YouTubeEmbedHostView()
                .frame(width: 220, height: 220)
                .opacity(0.001)
                .allowsHitTesting(false)

            ZStack(alignment: .bottom) {
                TabView(selection: $selectedTab) {
                    NavigationStack {
                        HomeView(onOpenSettings: { isSettingsPresented = true })
                    }
                    .tag(MainTab.home)
                    .toolbar(.hidden, for: .tabBar)

                    NavigationStack {
                        StreamView(onOpenSettings: { isSettingsPresented = true })
                    }
                    .tag(MainTab.stream)
                    .toolbar(.hidden, for: .tabBar)

                    NavigationStack {
                        LibraryView(onOpenSettings: { isSettingsPresented = true })
                    }
                    .tag(MainTab.library)
                    .toolbar(.hidden, for: .tabBar)

                    NavigationStack {
                        SearchView()
                    }
                    .tag(MainTab.search)
                    .toolbar(.hidden, for: .tabBar)
                }

                // Мягкий короткий градиентный фейд у самой нижней кромки экрана (~34pt, не режет обложки)
                LinearGradient(
                    colors: [
                        Color(.systemBackground).opacity(0.0),
                        Color(.systemBackground).opacity(0.65)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 34)
                .frame(maxWidth: .infinity)
                .ignoresSafeArea(edges: .bottom)
                .allowsHitTesting(false)

                // Плавающий нижний блок Apple Music iOS 26: цельная капсула мини-плеера + разделённый стеклянный таббар
                VStack(spacing: 8) {
                    MiniPlayerBar(
                        onExpand: {
                            fullPlayerInitialMode = .artwork
                            isFullPlayerPresented = true
                        }
                    )
                    .matchedTransitionSource(id: "miniPlayer", in: playerNamespace)

                    floatingLiquidGlassTabBar
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 4)
            }

            // Плавающий стеклянный тост «Открыть ссылку SoundCloud» при обнаружении ссылки в буфере обмена
            if let clipURL = pendingClipboardURL {
                clipboardToastBanner(urlString: clipURL)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(100)
            }

            // Глобальный стеклянный ToastOverlay (1.8 сек, хаптик) для всех вкладок
            if !isFullPlayerPresented, pendingClipboardURL == nil, let toast = player.statusToastMessage {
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
            .navigationTransition(.zoom(sourceID: "miniPlayer", in: playerNamespace))
        }
        .sheet(isPresented: $isSettingsPresented) {
            SettingsSheetView()
                .preferredColorScheme(theme.themeMode.preferredColorScheme)
                .tint(theme.accentColor)
        }
        .sheet(isPresented: $isDirectEQPresented) {
            EqualizerSheetView()
                .preferredColorScheme(theme.themeMode.preferredColorScheme)
                .tint(theme.accentColor)
        }
        .sheet(item: $resolvedCollectionForSheet) { mode in
            NavigationStack {
                PlaylistDetailView(mode: mode)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Готово") {
                                resolvedCollectionForSheet = nil
                            }
                            .fontWeight(.semibold)
                        }
                    }
            }
            .preferredColorScheme(theme.themeMode.preferredColorScheme)
            .tint(theme.accentColor)
        }
        .onAppear {
            applyScreenshotSceneIfRequested()
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard DemoScreenshotSeeder.activeScene == nil else { return }
            if newPhase == .active {
                checkClipboardForSoundCloudLink()
            } else if newPhase == .background || newPhase == .inactive {
                player.savePlaybackState()
            }
        }
        .task {
            guard DemoScreenshotSeeder.activeScene == nil else { return }
            try? await api.bootstrapAllData()
            checkClipboardForSoundCloudLink()
        }
    }

    // MARK: - Чистый плавающий таббар iOS 26 (один .glassEffect на капсулу вкладок и один на кружок поиска, без радужных бликов)

    private var floatingLiquidGlassTabBar: some View {
        let isDark = theme.isDark(in: systemScheme)
        let isSearchSelected = (selectedTab == .search)

        return HStack(spacing: 10) {
            // Капсула основных вкладок (один чистый .glassEffect без двойного наложения)
            HStack(spacing: 4) {
                ForEach(mainTabs, id: \.tab) { item in
                    let isSelected = (selectedTab == item.tab)
                    Button {
                        if selectedTab != item.tab {
                            UISelectionFeedbackGenerator().selectionChanged()
                            withAnimation(.spring(response: 0.30, dampingFraction: 0.80)) {
                                selectedTab = item.tab
                            }
                        }
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: item.icon)
                                .font(.system(size: 19, weight: .semibold))
                            Text(item.title)
                                .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(isSelected ? theme.accentColor : Color.primary.opacity(0.76))
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(Color.primary.opacity(isDark ? 0.14 : 0.08))
                                    .matchedGeometryEffect(id: "activeTabHighlight", in: tabBarNamespace)
                            }
                        }
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .frame(height: 56)
            .modifier(SingleTabCapsuleGlassModifier())
            .clipShape(Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(Color.primary.opacity(0.11), lineWidth: 0.5)
            }
            .shadow(color: Color.black.opacity(0.10), radius: 10, y: 3)

            // Отдельная круглая стеклянная кнопка «Поиск» справа (как в iOS 26)
            Button {
                if selectedTab != .search {
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.80)) {
                        selectedTab = .search
                    }
                }
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(isSearchSelected ? theme.accentColor : Color.primary.opacity(0.82))
                    .frame(width: 56, height: 56)
                    .background {
                        if isSearchSelected {
                            Circle()
                                .fill(Color.primary.opacity(isDark ? 0.14 : 0.08))
                        }
                    }
                    .contentShape(Circle())
            }
            .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.90))
            .modifier(SingleSearchCircleGlassModifier())
            .clipShape(Circle())
            .overlay {
                Circle()
                    .strokeBorder(Color.primary.opacity(0.11), lineWidth: 0.5)
            }
            .shadow(color: Color.black.opacity(0.10), radius: 10, y: 3)
            .accessibilityLabel("Поиск")
        }
    }

    private func applyScreenshotSceneIfRequested() {
        guard !didApplyScreenshotBoot, let scene = DemoScreenshotSeeder.activeScene else { return }
        didApplyScreenshotBoot = true
        DemoScreenshotSeeder.seedAll()

        switch scene {
        case .home:
            selectedTab = .home
        case .stream:
            selectedTab = .stream
        case .library:
            selectedTab = .library
        case .search:
            selectedTab = .search
        case .player:
            selectedTab = .home
            fullPlayerInitialMode = .artwork
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                isFullPlayerPresented = true
            }
        case .lyrics:
            selectedTab = .home
            fullPlayerInitialMode = .lyricsAndComments
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                isFullPlayerPresented = true
            }
        case .settings:
            selectedTab = .library
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                isSettingsPresented = true
            }
        case .equalizer:
            selectedTab = .library
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                isDirectEQPresented = true
            }
        }
    }

    // MARK: - Перехват ссылок soundcloud.com / on.soundcloud.com из буфера обмена

    private func clipboardToastBanner(urlString: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "link.circle.fill")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(theme.accentColor)

            VStack(alignment: .leading, spacing: 1) {
                Text("Открыть ссылку SoundCloud")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(urlString.replacingOccurrences(of: "https://", with: ""))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if isResolvingClipboardLink {
                ProgressView()
                    .scaleEffect(0.85)
            } else {
                Button {
                    openClipboardSoundCloudLink(urlString)
                } label: {
                    Text("Открыть")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(theme.accentColor))
                }
                .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.92))
            }

            Button {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.80)) {
                    pendingClipboardURL = nil
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular.interactive(), in: Capsule())
        .shadow(color: Color.black.opacity(0.14), radius: 14, y: 6)
    }

    private func checkClipboardForSoundCloudLink() {
        guard UIPasteboard.general.hasURLs || UIPasteboard.general.hasStrings else { return }
        guard let raw = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return }

        guard let extracted = extractSoundCloudURL(from: raw),
              extracted != lastPromptedClipboardURL else { return }

        lastPromptedClipboardURL = extracted
        withAnimation(.spring(response: 0.36, dampingFraction: 0.80)) {
            pendingClipboardURL = extracted
        }
    }

    private func extractSoundCloudURL(from text: String) -> String? {
        let pattern = #"https?://(?:www\.|m\.|on\.)?soundcloud\.com/[^\s]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let swiftRange = Range(match.range, in: text) else { return nil }
        return String(text[swiftRange])
    }

    private func openClipboardSoundCloudLink(_ urlString: String) {
        isResolvingClipboardLink = true
        Task {
            do {
                let entity = try await api.resolveSoundCloudURL(urlString)
                withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                    pendingClipboardURL = nil
                }
                switch entity {
                case .track(let track):
                    player.playTrack(track, in: [track])
                    fullPlayerInitialMode = .artwork
                    isFullPlayerPresented = true
                case .playlist(let playlist):
                    resolvedCollectionForSheet = .playlist(playlist)
                case .user(let artist):
                    resolvedCollectionForSheet = .artist(artist)
                }
            } catch {
                player.showToast("Не удалось открыть ссылку SoundCloud")
                withAnimation(.spring(response: 0.30, dampingFraction: 0.80)) {
                    pendingClipboardURL = nil
                }
            }
            isResolvingClipboardLink = false
        }
    }
}

private struct SingleTabCapsuleGlassModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: Capsule())
        } else {
            content.background(.ultraThinMaterial, in: Capsule())
        }
    }
}

private struct SingleSearchCircleGlassModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: Circle())
        } else {
            content.background(.ultraThinMaterial, in: Circle())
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

    @State private var shareSheetItem: ShareSheetItem?
    @State private var showAudioSourceSheet: Bool = false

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
