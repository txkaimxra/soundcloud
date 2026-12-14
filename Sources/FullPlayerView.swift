import AVFoundation
import AVKit
import Combine
import MediaPlayer
import SwiftUI
import UIKit

enum PlayerCenterMode: Equatable {
    case artwork
    case lyricsAndComments
    case queue
}

enum LyricsOrCommentsTab: String, CaseIterable, Identifiable {
    case lyrics = "Текст"
    case comments = "Комментарии"

    var id: String { rawValue }
}

struct FullPlayerView: View {
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var cache = OfflineCacheManager.shared
    @ObservedObject private var theme = ThemeManager.shared
    @StateObject private var volumeController = SystemVolumeController()

    let onDismiss: () -> Void

    @Namespace private var morphNS

    @State private var centerMode: PlayerCenterMode = .artwork
    @State private var lyricsTab: LyricsOrCommentsTab = .lyrics

    @State private var showSleepTimerDialog: Bool = false
    @State private var showEqualizerSheet: Bool = false
    @State private var selectedArtistForSheet: SCUser?
    @State private var shareSheetItem: ShareSheetItem?

    // Интерактивный свайп закрытия плеера с учётом скорости (velocity)
    @State private var dismissDragOffset: CGFloat = 0

    // Горизонтальный свайп по обложке для смены трека
    @State private var coverSwipeOffset: CGFloat = 0
    @State private var coverTransitionScale: CGFloat = 1.0

    // Отложенная фоновая загрузка комментариев, текстов и волны (~0.25с после открытия)
    @State private var comments: [SCComment] = []
    @State private var isLoadingComments: Bool = false
    @State private var loadedCommentsTrackID: Int?

    @State private var cachedLyrics: CachedLyrics?
    @State private var isLoadingLyrics: Bool = false
    @State private var loadedLyricsTrackID: Int?
    @State private var showManualLyricsSearch: Bool = false
    @State private var manualLyricsQuery: String = ""

    @State private var waveformBars: [CGFloat]?
    @State private var loadedWaveformTrackID: Int?
    @State private var deferredAuxTask: Task<Void, Never>?

    // Анимация иконок громкости при rubber-band overshoot
    @State private var minSpeakerBounce: Int = 0
    @State private var maxSpeakerBounce: Int = 0

    var body: some View {
        GeometryReader { geo in
            let safeTop = geo.safeAreaInsets.top
            let safeBottom = geo.safeAreaInsets.bottom
            let artworkSide = min(geo.size.width - 48, geo.size.height * 0.43)
            let isFullBleed = (centerMode == .artwork && theme.artworkStyle == .fullBleed)

            ZStack(alignment: .top) {
                // Живой насыщенный MeshGradient-фон с плавным кроссфейдом 0.8s
                AnimatedMeshPlayerBackground(
                    palette: player.currentPalette,
                    isPlaying: player.isPlaying
                )
                .ignoresSafeArea()

                // Режим Full-Bleed: обложка на весь верх, плавно растворяющаяся в фон
                if isFullBleed {
                    fullBleedBackdrop(width: geo.size.width, height: geo.size.height * 0.56)
                        .ignoresSafeArea(edges: .top)
                        .transition(.opacity)
                }

                // Скрытый мост MPVolumeView для аппаратной громкости
                HiddenSystemVolumeBridge(controller: volumeController)
                    .frame(width: 1, height: 1)
                    .opacity(0.01)
                    .allowsHitTesting(false)

                VStack(spacing: 0) {
                    // Нативный верхний граббер (38x5pt, white 0.38) с отступом под safeArea
                    grabberHandle
                        .padding(.top, max(10, safeTop + 4))
                        .padding(.bottom, centerMode == .artwork ? 8 : 8)

                    if centerMode == .artwork {
                        if isFullBleed {
                            // Пространство для Full-Bleed обложки с тем же свайпом трека влево/вправо
                            Color.clear
                                .frame(maxWidth: .infinity)
                                .frame(height: max(180, geo.size.height * 0.36))
                                .contentShape(Rectangle())
                                .gesture(artworkHorizontalSwipeGesture)
                        } else {
                            Spacer(minLength: 4)
                            artworkHeroSection(side: artworkSide)
                                .padding(.horizontal, 24)
                            Spacer(minLength: 14)
                        }

                        titleAndActionsRow
                            .padding(.horizontal, 24)

                        // Изолированный скраббер (подписан на progressTicker, НЕ перерисовывает корень FullPlayerView)
                        PlayerScrubberContainer(
                            scrubberStyle: theme.scrubberStyle,
                            waveformBars: waveformBars,
                            combinedBadge: player.combinedQualityBadge
                        )
                        .padding(.horizontal, 24)
                        .padding(.top, 16)

                        Spacer(minLength: 12)
                    } else {
                        // Компактная шапка (48x48 миниатюра + название + кнопки)
                        compactHeaderRow
                            .padding(.horizontal, 24)
                            .padding(.bottom, 12)

                        Group {
                            if centerMode == .queue {
                                inPlayerQueueSection
                            } else {
                                inPlayerLyricsAndCommentsSection
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }

                    // Нижний блок: транспорт, эластичная громкость и 3 нижние кнопки
                    transportControlsRow
                        .padding(.horizontal, 24)
                        .padding(.top, centerMode == .artwork ? 0 : 10)

                    elasticVolumeRow
                        .padding(.horizontal, 24)
                        .padding(.top, centerMode == .artwork ? 22 : 14)

                    bottomUtilityRow
                        .padding(.horizontal, 32)
                        .padding(.top, 16)
                        .padding(.bottom, max(14, safeBottom + 6))
                }
                .compositingGroup()
                .offset(y: max(0, dismissDragOffset))

                // Плавающий стеклянный тост обратной связи
                if let toast = player.statusToastMessage {
                    Text(toast)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .glassEffect(.regular, in: Capsule())
                        .padding(.top, max(16, safeTop + 18))
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .zIndex(50)
                }
            }
        }
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .onAppear {
            player.refreshOutputRouteName()
            scheduleDeferredAuxLoads(for: player.currentTrack)
        }
        .onDisappear {
            deferredAuxTask?.cancel()
        }
        .onChange(of: player.currentTrack?.id) { _, _ in
            scheduleDeferredAuxLoads(for: player.currentTrack)
        }
        .onChange(of: centerMode) { _, newMode in
            if newMode == .lyricsAndComments, let track = player.currentTrack {
                Task { await ensureLyricsAndCommentsLoaded(for: track) }
            }
        }
        .onChange(of: theme.scrubberStyle) { _, newStyle in
            if newStyle == .soundcloudWaveform, let track = player.currentTrack {
                Task { await loadWaveformIfNeeded(for: track) }
            }
        }
        .confirmationDialog("Таймер сна", isPresented: $showSleepTimerDialog, titleVisibility: .visible) {
            ForEach(SleepTimerOption.allPresets) { preset in
                Button(preset.title) {
                    player.setSleepTimer(preset)
                }
            }
            Button("Отмена", role: .cancel) {}
        }
        .sheet(isPresented: $showEqualizerSheet) {
            EqualizerSheetView()
                .preferredColorScheme(theme.themeMode.preferredColorScheme)
                .tint(theme.accentColor)
        }
        .sheet(item: $selectedArtistForSheet) { artist in
            NavigationStack {
                PlaylistDetailView(mode: .artist(artist))
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Готово") { selectedArtistForSheet = nil }
                                .fontWeight(.semibold)
                        }
                    }
            }
            .preferredColorScheme(theme.themeMode.preferredColorScheme)
            .tint(theme.accentColor)
        }
        .sheet(item: $shareSheetItem) { payload in
            ActivityShareSheet(items: payload.items)
                .ignoresSafeArea()
        }
        .alert("Найти текст вручную", isPresented: $showManualLyricsSearch) {
            TextField("Исполнитель - Название трека", text: $manualLyricsQuery)
            Button("Найти") {
                guard let track = player.currentTrack else { return }
                let q = manualLyricsQuery
                Task {
                    isLoadingLyrics = true
                    cachedLyrics = await LyricsService.shared.searchLyricsManually(trackID: track.id, query: q)
                    loadedLyricsTrackID = track.id
                    isLoadingLyrics = false
                }
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Уточните исполнителя и название трека для поиска в LRCLIB и Genius.")
        }
    }

    // MARK: - Отложенная фоновая загрузка (0.25с после открытия плеера для чистых 120Hz)

    private func scheduleDeferredAuxLoads(for track: SCTrack?) {
        deferredAuxTask?.cancel()
        guard let track else { return }

        if loadedWaveformTrackID != track.id {
            waveformBars = nil
        }

        deferredAuxTask = Task {
            // Ждём ~0.25 сек, чтобы первые кадры открытия плеера прошли строго на 120fps
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return }

            if theme.scrubberStyle == .soundcloudWaveform {
                await loadWaveformIfNeeded(for: track)
            }
            if centerMode == .lyricsAndComments {
                await ensureLyricsAndCommentsLoaded(for: track)
            }
        }
    }

    private func loadWaveformIfNeeded(for track: SCTrack) async {
        guard loadedWaveformTrackID != track.id else { return }
        guard let wfURL = track.waveformURL, !wfURL.isEmpty else {
            waveformBars = nil
            loadedWaveformTrackID = track.id
            return
        }
        if let bars = await api.fetchWaveformBars(from: wfURL, barCount: 55) {
            if player.currentTrack?.id == track.id {
                withAnimation(.easeInOut(duration: 0.25)) {
                    waveformBars = bars
                }
                loadedWaveformTrackID = track.id
            }
        }
    }

    private func ensureLyricsAndCommentsLoaded(for track: SCTrack) async {
        if loadedLyricsTrackID != track.id {
            isLoadingLyrics = true
            let result = await LyricsService.shared.fetchLyrics(for: track)
            if player.currentTrack?.id == track.id {
                cachedLyrics = result
                loadedLyricsTrackID = track.id
            }
            isLoadingLyrics = false
        }

        if loadedCommentsTrackID != track.id {
            isLoadingComments = true
            if let fetched = try? await api.fetchTrackComments(trackID: track.id) {
                if player.currentTrack?.id == track.id {
                    comments = fetched
                    loadedCommentsTrackID = track.id
                }
            }
            isLoadingComments = false
        }
    }

    // MARK: - Верхний граббер со свайпом вниз с учётом скорости (velocity)

    private var grabberHandle: some View {
        Capsule()
            .fill(Color.white.opacity(0.38))
            .frame(width: 38, height: 5)
            .padding(.vertical, 8)
            .padding(.horizontal, 52)
            .contentShape(Rectangle())
            .onTapGesture {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onDismiss()
            }
            .gesture(
                DragGesture(minimumDistance: 10)
                    .onChanged { value in
                        if value.translation.height > 0 {
                            dismissDragOffset = value.translation.height * 0.65
                        }
                    }
                    .onEnded { value in
                        let velocity = value.predictedEndTranslation.height - value.translation.height
                        if value.translation.height > 88 || velocity > 260 {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            onDismiss()
                        } else {
                            withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                                dismissDragOffset = 0
                            }
                        }
                    }
            )
    }

    // MARK: - Full-Bleed обложка (растворяется вертикальной маской в фон)

    private func fullBleedBackdrop(width: CGFloat, height: CGFloat) -> some View {
        let track = player.currentTrack
        return ArtworkImageView(
            url: track?.highResArtworkURL,
            trackId: track?.id,
            cornerRadius: 0
        )
        .frame(width: width, height: height)
        .clipped()
        .offset(x: coverSwipeOffset * 0.35)
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0.0),
                    .init(color: .black, location: 0.56),
                    .init(color: .black.opacity(0.45), location: 0.82),
                    .init(color: .clear, location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .animation(.easeInOut(duration: 0.45), value: track?.id)
    }

    // MARK: - Карточка обложки Apple Music + горизонтальный свайп для переключения треков

    private func artworkHeroSection(side: CGFloat) -> some View {
        let track = player.currentTrack
        let tiltDegrees = Double(coverSwipeOffset / 22.0)

        return ZStack {
            ArtworkImageView(
                url: track?.highResArtworkURL,
                trackId: track?.id,
                cornerRadius: 14
            )
            .matchedGeometryEffect(id: "playerCover", in: morphNS)
            .frame(width: side, height: side)
            .scaleEffect((player.isPlaying ? 1.0 : 0.82) * coverTransitionScale)
            .offset(x: coverSwipeOffset)
            .rotationEffect(.degrees(tiltDegrees))
            .shadow(
                color: player.isPlaying
                    ? player.currentPalette.primary.opacity(0.45)
                    : Color.black.opacity(0.18),
                radius: player.isPlaying ? 28 : 10,
                x: 0,
                y: player.isPlaying ? 14 : 5
            )
            .shadow(
                color: Color.black.opacity(player.isPlaying ? 0.32 : 0.10),
                radius: player.isPlaying ? 18 : 6,
                x: 0,
                y: player.isPlaying ? 10 : 3
            )
            .animation(.spring(response: 0.45, dampingFraction: 0.72), value: player.isPlaying)
            .gesture(artworkHorizontalSwipeGesture)
        }
        .frame(height: side)
    }

    private var artworkHorizontalSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 16)
            .onChanged { value in
                let dx = value.translation.width
                let dy = value.translation.height
                if abs(dx) > abs(dy) * 1.1 {
                    coverSwipeOffset = dx * 0.72
                } else if dy > 24 {
                    dismissDragOffset = dy * 0.55
                }
            }
            .onEnded { value in
                let dx = value.translation.width
                let dy = value.translation.height
                let velY = value.predictedEndTranslation.height - dy

                if dismissDragOffset > 0 {
                    if dy > 92 || velY > 260 {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onDismiss()
                    } else {
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                            dismissDragOffset = 0
                        }
                    }
                    coverSwipeOffset = 0
                    return
                }

                let threshold: CGFloat = 78
                if abs(dx) > threshold {
                    let isNext = dx < 0
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    withAnimation(.easeIn(duration: 0.14)) {
                        coverSwipeOffset = isNext ? -260 : 260
                        coverTransitionScale = 0.88
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                        if isNext {
                            player.playNextTrack()
                        } else {
                            player.playPreviousTrack()
                        }
                        coverSwipeOffset = isNext ? 220 : -220
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.78)) {
                            coverSwipeOffset = 0
                            coverTransitionScale = 1.0
                        }
                    }
                } else {
                    withAnimation(.spring(response: 0.36, dampingFraction: 0.74)) {
                        coverSwipeOffset = 0
                    }
                }
            }
    }

    // MARK: - Компактная шапка (48×48 миниатюра + название + кнопки)

    private var compactHeaderRow: some View {
        let track = player.currentTrack
        return HStack(spacing: 12) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                    centerMode = .artwork
                }
            } label: {
                HStack(spacing: 12) {
                    ArtworkImageView(
                        url: track?.highResArtworkURL,
                        trackId: track?.id,
                        cornerRadius: 8
                    )
                    .matchedGeometryEffect(id: "playerCover", in: morphNS)
                    .frame(width: 48, height: 48)
                    .shadow(color: Color.black.opacity(0.28), radius: 8, y: 4)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(track?.displayTitle ?? "Не исполняется")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        Text(track?.artistName ?? "SoundCloud")
                            .font(.footnote)
                            .foregroundStyle(Color.white.opacity(0.70))
                            .lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer(minLength: 6)

            actionCircleButtons
        }
    }

    // MARK: - Инфо-ряд с бегущей строкой MarqueeText и стеклянными кнопками 32×32

    private var titleAndActionsRow: some View {
        let track = player.currentTrack
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                MarqueeText(
                    text: track?.displayTitle ?? "Не исполняется",
                    font: .title3.weight(.bold),
                    textColor: .white
                )

                HStack(spacing: 6) {
                    Text(track?.artistName ?? "SoundCloud")
                        .font(.subheadline)
                        .foregroundStyle(Color.white.opacity(0.72))
                        .lineLimit(1)

                    if let remaining = player.sleepTimerRemainingSeconds {
                        Text("• \(TimeFormatter.formatSeconds(Double(remaining)))")
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(Color.white.opacity(0.76))
                    } else if player.sleepTimerOption == .endOfTrack {
                        Text("• Сон в конце")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.white.opacity(0.76))
                    }
                }

                if let err = player.playbackError {
                    Text(err)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Color(hex: 0xFF8A8A))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            actionCircleButtons
        }
    }

    /// Две круглые стеклянные кнопки 32×32pt (лайк с .symbolEffect(.bounce) и меню `•••`)
    private var actionCircleButtons: some View {
        let track = player.currentTrack
        let isLiked = track.map { api.isTrackLiked($0.id) } ?? false
        let isOffline = track.map { cache.isTrackCached($0.id) } ?? false
        let isReposted = track.map { api.repostedTrackIDs.contains($0.id) } ?? false

        return HStack(spacing: 10) {
            Button {
                guard let track else { return }
                Task { try? await api.toggleLike(for: track) }
            } label: {
                Image(systemName: isLiked ? "heart.fill" : "heart")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isLiked ? theme.accentColor : Color.white)
                    .symbolEffect(.bounce, value: isLiked)
                    .frame(width: 32, height: 32)
                    .glassEffect(.clear.interactive(), in: Circle())
            }
            .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.88, hapticStyle: .medium))

            Menu {
                Button {
                    showEqualizerSheet = true
                } label: {
                    Label("Эквалайзер", systemImage: "slider.vertical.3")
                }

                Button {
                    showSleepTimerDialog = true
                } label: {
                    Label("Таймер сна", systemImage: "moon.zzz")
                }

                if let track {
                    Divider()

                    Button {
                        generateAndPresentShareCard(for: track)
                    } label: {
                        Label("Поделиться карточкой", systemImage: "square.and.arrow.up")
                    }

                    Button {
                        player.startTrackRadio(from: track)
                    } label: {
                        Label("Радио по треку", systemImage: "dot.radiowaves.left.and.right")
                    }

                    if let artist = track.user {
                        Button {
                            selectedArtistForSheet = artist
                        } label: {
                            Label("Перейти к артисту", systemImage: "person.crop.circle")
                        }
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
                        Label(
                            isReposted ? "Репостнуто в поток" : "Репостнуть в поток",
                            systemImage: isReposted ? "checkmark.circle" : "arrow.2.squarepath"
                        )
                    }

                    if let url = track.permalinkURL {
                        Button {
                            UIPasteboard.general.string = url
                            player.showToast("Ссылка скопирована")
                        } label: {
                            Label("Скопировать ссылку", systemImage: "link")
                        }
                    }

                    Divider()

                    if isOffline {
                        Button(role: .destructive) {
                            cache.removeCachedTrack(track.id)
                            player.showToast("Удалено из офлайн-кэша")
                        } label: {
                            Label("Удалить из кэша", systemImage: "trash")
                        }
                    } else {
                        Button {
                            Task {
                                try? await cache.downloadTrack(track)
                                player.showToast("Трек сохранён офлайн")
                            }
                        } label: {
                            Label("Скачать для офлайна", systemImage: "arrow.down.circle")
                        }
                    }
                }

                Menu("Скорость (\(player.speedPreset.shortLabel))") {
                    ForEach(PlaybackSpeedPreset.allCases) { preset in
                        Button {
                            player.speedPreset = preset
                        } label: {
                            HStack {
                                Text(preset.fullTitle)
                                if player.speedPreset == preset {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .glassEffect(.clear.interactive(), in: Circle())
            }
        }
    }

    private func generateAndPresentShareCard(for track: SCTrack) {
        let img = ShareCardRenderer.renderCard(
            track: track,
            artwork: player.currentArtworkImage,
            palette: player.currentPalette
        )
        var items: [Any] = []
        if let img { items.append(img) }
        if let link = track.permalinkURL, let url = URL(string: link) {
            items.append(url)
        }
        if !items.isEmpty {
            shareSheetItem = ShareSheetItem(items: items)
        }
    }

    // MARK: - Секция «Далее» (очередь внутри плеера)

    private var inPlayerQueueSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Далее")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)

                    Text(
                        player.isInfiniteRadioEnabled
                            ? "Бесконечное радио активно"
                            : TimeFormatter.russianTrackCount(player.upcomingTracks.count)
                    )
                    .font(.caption)
                    .foregroundStyle(Color.white.opacity(0.60))
                }

                Spacer()

                HStack(spacing: 8) {
                    queueModeButton(icon: "shuffle", isActive: player.isShuffleEnabled) {
                        player.toggleShuffle()
                    }
                    queueModeButton(icon: player.repeatMode.iconName, isActive: player.repeatMode != .off) {
                        player.cycleRepeatMode()
                    }
                    queueModeButton(icon: "infinity", isActive: player.isInfiniteRadioEnabled) {
                        player.toggleInfiniteRadio()
                    }
                }
            }
            .padding(.horizontal, 24)

            if player.upcomingTracks.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "music.note.list")
                        .font(.system(size: 30))
                        .foregroundStyle(Color.white.opacity(0.42))
                    Text("Очередь пуста")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.white.opacity(0.75))
                    if let current = player.currentTrack {
                        Button {
                            player.startTrackRadio(from: current)
                        } label: {
                            Label("Запустить радио по треку", systemImage: "infinity")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .glassEffect(.clear.interactive(), in: Capsule())
                        }
                        .buttonStyle(AppleMusicButtonStyle())
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 10) {
                        ForEach(Array(player.upcomingTracks.enumerated()), id: \.offset) { offset, nextTrack in
                            let realIndex = player.currentIndex + 1 + offset
                            Button {
                                player.jumpToQueueIndex(realIndex)
                            } label: {
                                HStack(spacing: 12) {
                                    ArtworkImageView(
                                        url: nextTrack.highResArtworkURL,
                                        trackId: nextTrack.id,
                                        cornerRadius: 8
                                    )
                                    .frame(width: 44, height: 44)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(nextTrack.displayTitle)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        Text(nextTrack.artistName)
                                            .font(.footnote)
                                            .foregroundStyle(Color.white.opacity(0.65))
                                            .lineLimit(1)
                                    }

                                    Spacer(minLength: 8)

                                    Menu {
                                        Button {
                                            player.jumpToQueueIndex(realIndex)
                                        } label: {
                                            Label("Включить сейчас", systemImage: "play.fill")
                                        }
                                        Button(role: .destructive) {
                                            withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                                                player.removeFromQueue(at: realIndex)
                                            }
                                        } label: {
                                            Label("Убрать из очереди", systemImage: "trash")
                                        }
                                    } label: {
                                        Image(systemName: "line.3.horizontal")
                                            .font(.system(size: 16, weight: .medium))
                                            .foregroundStyle(Color.white.opacity(0.38))
                                            .frame(width: 30, height: 36)
                                            .contentShape(Rectangle())
                                    }
                                }
                                .padding(.horizontal, 24)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.98, response: 0.22, dampingFraction: 0.80))
                        }
                    }
                    .padding(.vertical, 4)
                }
                .mask(verticalScrollFadeMask)
            }
        }
    }

    private func queueModeButton(icon: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.74)) {
                action()
            }
        } label: {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(isActive ? Color.black : Color.white.opacity(0.85))
                .frame(width: 36, height: 28)
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isActive ? Color.white.opacity(0.92) : Color.white.opacity(0.10))
                }
        }
        .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.88))
    }

    // MARK: - Секция «Текст» | «Комментарии» со стеклянным сегментным переключателем

    private var inPlayerLyricsAndCommentsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Стеклянный сегментный переключатель «Текст» | «Комментарии»
            HStack(spacing: 4) {
                ForEach(LyricsOrCommentsTab.allCases) { tab in
                    let active = (lyricsTab == tab)
                    Button {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                            lyricsTab = tab
                        }
                    } label: {
                        Text(tab.rawValue)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(active ? Color.black : Color.white.opacity(0.82))
                            .frame(maxWidth: .infinity)
                            .frame(height: 30)
                            .background {
                                if active {
                                    Capsule().fill(Color.white.opacity(0.92))
                                }
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .glassEffect(.clear, in: Capsule())
            .padding(.horizontal, 24)

            if lyricsTab == .lyrics {
                LyricsKaraokeContentView(
                    lyrics: cachedLyrics,
                    isLoading: isLoadingLyrics,
                    onManualSearch: {
                        if let t = player.currentTrack {
                            let cleaned = LyricsService.cleanTrackQuery(rawTitle: t.displayTitle, rawArtist: t.artistName)
                            manualLyricsQuery = [cleaned.artist, cleaned.title].filter { !$0.isEmpty }.joined(separator: " - ")
                        }
                        showManualLyricsSearch = true
                    }
                )
            } else {
                commentsFeedView
            }
        }
    }

    private var commentsFeedView: some View {
        Group {
            if isLoadingComments && comments.isEmpty {
                VStack {
                    Spacer()
                    ProgressView("Загружаем комментарии…")
                        .tint(.white)
                        .foregroundStyle(Color.white.opacity(0.75))
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else if comments.isEmpty {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 10) {
                            Image(systemName: "quote.bubble")
                                .font(.system(size: 20))
                                .foregroundStyle(Color.white.opacity(0.5))
                            Text("Комментариев к этому треку пока нет.")
                                .font(.subheadline)
                                .foregroundStyle(Color.white.opacity(0.65))
                        }

                        if let desc = player.currentTrack?.description?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !desc.isEmpty {
                            Divider().overlay(Color.white.opacity(0.18))
                            Text("Описание трека")
                                .font(.footnote.weight(.bold))
                                .foregroundStyle(Color.white.opacity(0.75))
                            Text(desc)
                                .font(.subheadline)
                                .foregroundStyle(Color.white.opacity(0.88))
                                .lineSpacing(4)
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 10)
                }
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(comments) { comment in
                            HStack(alignment: .top, spacing: 10) {
                                ArtistAvatarView(
                                    url: comment.user?.highResAvatarURL,
                                    name: comment.user?.username ?? "SC",
                                    size: 34
                                )

                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(comment.user?.username ?? "Слушатель")
                                            .font(.footnote.weight(.semibold))
                                            .foregroundStyle(Color.white.opacity(0.85))
                                            .lineLimit(1)

                                        if comment.hasTimestamp {
                                            Button {
                                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                                player.seek(to: comment.timestampSeconds)
                                            } label: {
                                                Text(comment.formattedTimestamp)
                                                    .font(.caption2.weight(.bold))
                                                    .monospacedDigit()
                                                    .foregroundStyle(.white)
                                                    .padding(.horizontal, 7)
                                                    .padding(.vertical, 2)
                                                    .background(
                                                        Capsule().fill(theme.accentColor.opacity(0.78))
                                                    )
                                            }
                                            .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.90))
                                        }

                                        Spacer()

                                        if !comment.relativeDateText.isEmpty {
                                            Text(comment.relativeDateText)
                                                .font(.caption2)
                                                .foregroundStyle(Color.white.opacity(0.45))
                                        }
                                    }

                                    Text(comment.text)
                                        .font(.subheadline)
                                        .foregroundStyle(.white.opacity(0.95))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .padding(.horizontal, 24)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .mask(verticalScrollFadeMask)
            }
        }
    }

    private var verticalScrollFadeMask: some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0.0),
                .init(color: .black, location: 0.04),
                .init(color: .black, location: 0.90),
                .init(color: .clear, location: 1.0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    // MARK: - Кнопки управления с морфингом .replace.downUp

    private var transportControlsRow: some View {
        HStack(spacing: 48) {
            Button {
                player.playPreviousTrack()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 56, height: 56)
                    .contentShape(Circle())
            }
            .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.88))

            Button {
                player.togglePlayPause()
            } label: {
                ZStack {
                    if player.isBuffering {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(1.35)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 42, weight: .bold))
                            .foregroundStyle(.white)
                            .contentTransition(.symbolEffect(.replace.downUp))
                    }
                }
                .frame(width: 68, height: 68)
                .contentShape(Circle())
            }
            .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.88, hapticStyle: .medium))

            Button {
                player.playNextTrack()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 56, height: 56)
                    .contentShape(Circle())
            }
            .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.88))
        }
    }

    // MARK: - Эластичный ползунок громкости с плавной анимацией аппаратных кнопок iPhone

    private var elasticVolumeRow: some View {
        let isHighlighted = volumeController.isUserDragging || volumeController.isHardwareButtonPulsing

        return HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isHighlighted ? Color.white : Color.white.opacity(0.55))
                .symbolEffect(.bounce, value: minSpeakerBounce)
                .scaleEffect(isHighlighted ? 1.10 : 1.0)
                .animation(.interactiveSpring(response: 0.26, dampingFraction: 0.74), value: isHighlighted)

            ElasticBarSlider(
                value: Binding(
                    get: { Double(volumeController.volume) },
                    set: { volumeController.setSystemVolume(Float($0)) }
                ),
                range: 0...1,
                fillColor: .white,
                trackColor: Color.white.opacity(0.24),
                restHeight: 7,
                activeHeight: 12,
                externalExpanded: volumeController.isHardwareButtonPulsing,
                externalExpandedHeight: 10,
                externalOvershoot: volumeController.hardwareEdgeOvershoot,
                onEditingChanged: { dragging in
                    volumeController.isUserDragging = dragging
                },
                onEdgeBounce: { isMax in
                    if isMax { maxSpeakerBounce += 1 } else { minSpeakerBounce += 1 }
                }
            )
            .animation(.interactiveSpring(response: 0.30, dampingFraction: 0.78), value: volumeController.volume)

            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isHighlighted ? Color.white : Color.white.opacity(0.55))
                .symbolEffect(.bounce, value: maxSpeakerBounce)
                .scaleEffect(isHighlighted ? 1.10 : 1.0)
                .animation(.interactiveSpring(response: 0.26, dampingFraction: 0.74), value: isHighlighted)
        }
        .onChange(of: volumeController.hardwareEdgeBounceTick) { _, _ in
            if volumeController.hardwareEdgeOvershoot < 0 {
                minSpeakerBounce += 1
            } else if volumeController.hardwareEdgeOvershoot > 0 {
                maxSpeakerBounce += 1
            }
        }
    }

    // MARK: - Нижний ряд из 3 кнопок (Текст/Комментарии | AirPlay + имя аудиовыхода | Очередь)

    private var bottomUtilityRow: some View {
        HStack(alignment: .top) {
            Button {
                withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                    centerMode = (centerMode == .lyricsAndComments) ? .artwork : .lyricsAndComments
                }
            } label: {
                Image(systemName: centerMode == .lyricsAndComments ? "quote.bubble.fill" : "quote.bubble")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(centerMode == .lyricsAndComments ? Color.white : Color.white.opacity(0.72))
                    .frame(width: 46, height: 34)
                    .background {
                        if centerMode == .lyricsAndComments {
                            Capsule()
                                .fill(Color.white.opacity(0.24))
                                .glassEffect(.clear, in: Capsule())
                        }
                    }
            }
            .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.88))

            Spacer()

            VStack(spacing: 3) {
                AirPlayRoutePicker()
                    .frame(width: 36, height: 34)

                Text(player.currentOutputRouteName)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Color.white.opacity(0.68))
                    .lineLimit(1)
                    .frame(maxWidth: 160)
            }

            Spacer()

            Button {
                withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                    centerMode = (centerMode == .queue) ? .artwork : .queue
                }
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(centerMode == .queue ? Color.white : Color.white.opacity(0.72))
                        .frame(width: 46, height: 34)
                        .background {
                            if centerMode == .queue {
                                Capsule()
                                    .fill(Color.white.opacity(0.24))
                                    .glassEffect(.clear, in: Capsule())
                            }
                        }

                    if (player.isShuffleEnabled || player.repeatMode != .off || player.isInfiniteRadioEnabled) && centerMode != .queue {
                        Circle()
                            .fill(Color.white.opacity(0.9))
                            .frame(width: 4.5, height: 4.5)
                            .offset(x: -7, y: 5)
                    }
                }
            }
            .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.88))
        }
    }
}

// MARK: - Изолированный скраббер (подписан ТОЛЬКО на PlaybackProgressTicker — 0 перерисовок списков!)

private struct PlayerScrubberContainer: View {
    @ObservedObject private var ticker = AudioPlayerManager.shared.progressTicker

    let scrubberStyle: PlayerScrubberStyle
    let waveformBars: [CGFloat]?
    let combinedBadge: String

    @State private var isScrubbing: Bool = false
    @State private var scrubFraction: Double = 0

    var body: some View {
        let activeFraction = isScrubbing ? scrubFraction : ticker.progressFraction
        let displayedElapsed = isScrubbing ? (ticker.duration * scrubFraction) : ticker.currentTime
        let displayedRemaining = max(0, ticker.duration - displayedElapsed)

        let fractionBinding = Binding<Double>(
            get: { activeFraction },
            set: { newVal in
                scrubFraction = newVal
                AudioPlayerManager.shared.updateScrubPreview(fraction: newVal)
            }
        )

        VStack(spacing: 6) {
            if scrubberStyle == .soundcloudWaveform, let bars = waveformBars, !bars.isEmpty {
                SoundCloudWaveformScrubber(
                    bars: bars,
                    fraction: fractionBinding
                ) { editing in
                    handleEditingChanged(editing)
                }
            } else {
                ElasticBarSlider(
                    value: fractionBinding,
                    range: 0...1,
                    fillColor: .white,
                    trackColor: Color.white.opacity(0.24),
                    restHeight: 7,
                    activeHeight: 12,
                    onEditingChanged: { editing in
                        handleEditingChanged(editing)
                    }
                )
            }

            HStack {
                Text(TimeFormatter.formatSeconds(displayedElapsed))
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(isScrubbing ? Color.white : Color.white.opacity(0.58))
                    .animation(.easeInOut(duration: 0.16), value: isScrubbing)

                Spacer()

                if !combinedBadge.isEmpty {
                    Text(combinedBadge)
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(Color.white.opacity(0.75))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                }

                Spacer()

                Text(TimeFormatter.formatSeconds(displayedRemaining, prefixMinus: true))
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(isScrubbing ? Color.white : Color.white.opacity(0.58))
                    .animation(.easeInOut(duration: 0.16), value: isScrubbing)
            }
        }
    }

    private func handleEditingChanged(_ editing: Bool) {
        if editing {
            isScrubbing = true
            AudioPlayerManager.shared.beginScrubbing()
        } else {
            AudioPlayerManager.shared.endScrubbing(atFraction: scrubFraction)
            isScrubbing = false
        }
    }
}

// MARK: - Изолированный экран караоке / текста песни (подписан ТОЛЬКО на progressTicker!)

private struct LyricsKaraokeContentView: View {
    @ObservedObject private var ticker = AudioPlayerManager.shared.progressTicker

    let lyrics: CachedLyrics?
    let isLoading: Bool
    let onManualSearch: () -> Void

    private func activeLineIndex(in lines: [LyricLine]) -> Int? {
        guard !lines.isEmpty else { return nil }
        let now = ticker.currentTime + 0.15
        var result: Int?
        for (idx, line) in lines.enumerated() {
            if line.time <= now {
                result = idx
            } else {
                break
            }
        }
        return result ?? 0
    }

    var body: some View {
        if isLoading && lyrics == nil {
            VStack(spacing: 10) {
                Spacer()
                ProgressView("Ищем текст песни…")
                    .tint(.white)
                    .foregroundStyle(Color.white.opacity(0.78))
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else if let lyrics, lyrics.isSynced {
            // Синхронизированное караоке Apple Music (.lrc)
            let activeIdx = activeLineIndex(in: lyrics.syncedLines)
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        ForEach(Array(lyrics.syncedLines.enumerated()), id: \.element.id) { idx, line in
                            let isActive = (idx == activeIdx)
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                AudioPlayerManager.shared.seek(to: line.time)
                            } label: {
                                Text(line.text)
                                    .font(.title2.weight(.bold))
                                    .foregroundStyle(isActive ? Color.white : Color.white.opacity(0.42))
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .scaleEffect(isActive ? 1.02 : 1.0, anchor: .leading)
                                    .blur(radius: isActive ? 0 : 1.4)
                                    .animation(.spring(response: 0.36, dampingFraction: 0.82), value: isActive)
                            }
                            .buttonStyle(.plain)
                            .id(line.id)
                        }

                        HStack {
                            Text(lyrics.source.displayTitle)
                                .font(.caption2)
                                .foregroundStyle(Color.white.opacity(0.45))
                            Spacer()
                            Button("Найти вручную", action: onManualSearch)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.white.opacity(0.75))
                        }
                        .padding(.top, 14)
                        .padding(.bottom, 40)
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 28)
                }
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .black, location: 0.08),
                            .init(color: .black, location: 0.86),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .onChange(of: activeIdx) { _, newIdx in
                    if let newIdx, lyrics.syncedLines.indices.contains(newIdx) {
                        withAnimation(.spring(response: 0.48, dampingFraction: 0.84)) {
                            proxy.scrollTo(lyrics.syncedLines[newIdx].id, anchor: .center)
                        }
                    }
                }
            }
        } else if let lyrics, let plain = lyrics.plainText, !plain.isEmpty {
            // Обычный текст песни (Genius или несинхронизированный LRCLIB)
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text(lyrics.source.displayTitle)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.white.opacity(0.62))
                        Spacer()
                        Button(action: onManualSearch) {
                            Label("Найти вручную", systemImage: "magnifyingglass")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .glassEffect(.clear.interactive(), in: Capsule())
                        }
                        .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.92))
                    }

                    Text(plain)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .lineSpacing(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
            }
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .black, location: 0.04),
                        .init(color: .black, location: 0.90),
                        .init(color: .clear, location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        } else {
            VStack(spacing: 12) {
                Spacer()
                Image(systemName: "text.quote")
                    .font(.system(size: 32))
                    .foregroundStyle(Color.white.opacity(0.42))
                Text("Текст для этого трека не найден")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.white.opacity(0.75))
                Button(action: onManualSearch) {
                    Label("Найти вручную", systemImage: "magnifyingglass")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .glassEffect(.clear.interactive(), in: Capsule())
                }
                .buttonStyle(AppleMusicButtonStyle())
                Spacer()
            }
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Живой насыщенный MeshGradient + «дыхание» пятен с кроссфейдом 0.8s

private struct AnimatedMeshPlayerBackground: View {
    let palette: ExtractedPalette
    let isPlaying: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: !isPlaying)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let dx1 = Float(sin(t * 0.24) * 0.14)
            let dy1 = Float(cos(t * 0.19) * 0.12)
            let dx2 = Float(cos(t * 0.21) * 0.14)
            let dy2 = Float(sin(t * 0.17) * 0.12)
            let breathe = 1.0 + CGFloat(sin(t * 0.35)) * 0.08

            ZStack {
                MeshGradient(
                    width: 3,
                    height: 3,
                    points: [
                        SIMD2(0.0, 0.0), SIMD2(0.5 + dx1 * 0.5, 0.0), SIMD2(1.0, 0.0),
                        SIMD2(0.0, 0.5 + dy1 * 0.5), SIMD2(0.5 + dx2, 0.5 + dy2), SIMD2(1.0, 0.5 - dy1 * 0.5),
                        SIMD2(0.0, 1.0), SIMD2(0.5 - dx1 * 0.5, 1.0), SIMD2(1.0, 1.0)
                    ],
                    colors: [
                        palette.primary, palette.accent, palette.secondary,
                        palette.secondary, palette.primary, palette.deep,
                        palette.deep, palette.secondary, palette.deep
                    ]
                )

                GeometryReader { geo in
                    ZStack {
                        Circle()
                            .fill(palette.accent.opacity(0.50))
                            .frame(width: geo.size.width * 0.94 * breathe, height: geo.size.width * 0.94 * breathe)
                            .offset(
                                x: CGFloat(dx1) * geo.size.width * 0.78 - geo.size.width * 0.15,
                                y: CGFloat(dy1) * geo.size.height * 0.48 - geo.size.height * 0.14
                            )

                        Circle()
                            .fill(palette.primary.opacity(0.46))
                            .frame(width: geo.size.width * 0.88 * (2.0 - breathe), height: geo.size.width * 0.88 * (2.0 - breathe))
                            .offset(
                                x: CGFloat(dx2) * geo.size.width * 0.68 + geo.size.width * 0.20,
                                y: CGFloat(dy2) * geo.size.height * 0.48 + geo.size.height * 0.16
                            )
                    }
                    .blur(radius: 78)
                }

                LinearGradient(
                    colors: [
                        Color.black.opacity(0.18),
                        Color.black.opacity(0.30),
                        Color.black.opacity(0.44)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .animation(.easeInOut(duration: 0.8), value: palette)
        }
    }
}

// MARK: - Контроллер системной громкости с плавной реакцией на физические кнопки iPhone

@MainActor
final class SystemVolumeController: ObservableObject {
    @Published var volume: Float = AVAudioSession.sharedInstance().outputVolume
    @Published var isHardwareButtonPulsing: Bool = false
    @Published var hardwareEdgeOvershoot: CGFloat = 0
    @Published var hardwareEdgeBounceTick: Int = 0

    var isUserDragging: Bool = false
    weak var systemSlider: UISlider?

    private var cancellable: AnyCancellable?
    private var pulseResetTask: Task<Void, Never>?

    init() {
        cancellable = AVAudioSession.sharedInstance()
            .publisher(for: \.outputVolume)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newVolume in
                guard let self else { return }
                self.volume = newVolume
                if !self.isUserDragging {
                    self.triggerHardwareButtonPulse(newVolume: newVolume)
                }
            }
    }

    func setSystemVolume(_ value: Float) {
        let clamped = min(1.0, max(0.0, value))
        volume = clamped
        systemSlider?.setValue(clamped, animated: false)
        systemSlider?.sendActions(for: .valueChanged)
    }

    private func triggerHardwareButtonPulse(newVolume: Float) {
        pulseResetTask?.cancel()
        withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 0.74)) {
            isHardwareButtonPulsing = true
            if newVolume <= 0.005 {
                hardwareEdgeOvershoot = -5.0
                hardwareEdgeBounceTick += 1
            } else if newVolume >= 0.995 {
                hardwareEdgeOvershoot = 5.0
                hardwareEdgeBounceTick += 1
            } else {
                hardwareEdgeOvershoot = 0
            }
        }

        pulseResetTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 450_000_000)
            if !Task.isCancelled {
                await MainActor.run {
                    withAnimation(.interactiveSpring(response: 0.32, dampingFraction: 0.78)) {
                        self?.isHardwareButtonPulsing = false
                        self?.hardwareEdgeOvershoot = 0
                    }
                }
            }
        }
    }
}

private struct HiddenSystemVolumeBridge: UIViewRepresentable {
    let controller: SystemVolumeController

    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        view.alpha = 0.01
        if let slider = view.subviews.first(where: { $0 is UISlider }) as? UISlider {
            Task { @MainActor in
                controller.systemSlider = slider
            }
        }
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {
        if controller.systemSlider == nil,
           let slider = uiView.subviews.first(where: { $0 is UISlider }) as? UISlider {
            Task { @MainActor in
                controller.systemSlider = slider
            }
        }
    }
}

// MARK: - Нативный AirPlay picker (AVRoutePickerView)

struct AirPlayRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView(frame: .zero)
        picker.tintColor = UIColor.white.withAlphaComponent(0.78)
        picker.activeTintColor = UIColor.white
        picker.prioritizesVideoDevices = false
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
