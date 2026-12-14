import AVFoundation
import AVKit
import Combine
import MediaPlayer
import SwiftUI
import UIKit

enum PlayerCenterMode: Equatable {
    case artwork
    case comments
    case queue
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
    @State private var isScrubbingBar: Bool = false
    @State private var scrubFraction: Double = 0
    @State private var isDraggingVolume: Bool = false
    @State private var showSleepTimerDialog: Bool = false
    @State private var showEqualizerSheet: Bool = false
    @State private var selectedArtistForSheet: SCUser?
    @State private var likeBounce: Bool = false
    @State private var dismissDragOffset: CGFloat = 0

    // Комментарии SoundCloud с таймкодами
    @State private var comments: [SCComment] = []
    @State private var isLoadingComments: Bool = false
    @State private var loadedCommentsTrackID: Int?

    var body: some View {
        GeometryReader { geo in
            let safeTop = geo.safeAreaInsets.top
            let safeBottom = geo.safeAreaInsets.bottom
            let artworkSide = min(geo.size.width - 48, geo.size.height * 0.43)

            ZStack(alignment: .top) {
                // Живой насыщенный размытый меш-фон из 4 цветов обложки
                AnimatedMeshPlayerBackground(
                    palette: player.currentPalette,
                    isPlaying: player.isPlaying
                )
                .ignoresSafeArea()

                // Скрытый мост MPVolumeView для управления аппаратной громкостью iPhone
                HiddenSystemVolumeBridge(controller: volumeController)
                    .frame(width: 1, height: 1)
                    .opacity(0.01)
                    .allowsHitTesting(false)

                VStack(spacing: 0) {
                    // Нативный верхний граббер по центру под safeArea (без chevron.down и без заголовка)
                    grabberHandle
                        .padding(.top, max(10, safeTop + 4))
                        .padding(.bottom, centerMode == .artwork ? 10 : 8)

                    if centerMode == .artwork {
                        // РЕЖИМ 1: Основной полноэкранный вид Apple Music
                        Spacer(minLength: 4)

                        artworkHeroSection(side: artworkSide)
                            .padding(.horizontal, 24)

                        Spacer(minLength: 16)

                        titleAndActionsRow
                            .padding(.horizontal, 24)

                        elasticProgressScrubber
                            .padding(.horizontal, 24)
                            .padding(.top, 18)

                        Spacer(minLength: 14)
                    } else {
                        // РЕЖИМ 2: Компактная шапка (48x48 обложка + название + кнопки) + Очередь / Комментарии
                        compactHeaderRow
                            .padding(.horizontal, 24)
                            .padding(.bottom, 14)

                        Group {
                            if centerMode == .queue {
                                inPlayerQueueSection
                            } else {
                                inPlayerCommentsSection
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }

                    // Фиксированная нижняя секция: Транспорт + Громкость + 3 нижние кнопки
                    transportControlsRow
                        .padding(.horizontal, 24)
                        .padding(.top, centerMode == .artwork ? 0 : 10)

                    elasticVolumeBar
                        .padding(.horizontal, 24)
                        .padding(.top, centerMode == .artwork ? 24 : 16)

                    bottomUtilityRow
                        .padding(.horizontal, 32)
                        .padding(.top, 16)
                        .padding(.bottom, max(14, safeBottom + 6))
                }
                .offset(y: max(0, dismissDragOffset))

                // Плавающий стеклянный тост обратной связи (репост, радио, ссылка, автопропуск)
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
        }
        .onChange(of: player.currentTrack?.id) { _, newID in
            if centerMode == .comments, let id = newID {
                Task { await loadComments(for: id, force: true) }
            }
        }
        .onChange(of: centerMode) { _, newMode in
            if newMode == .comments, let id = player.currentTrack?.id {
                Task { await loadComments(for: id, force: false) }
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
                            Button("Готово") {
                                selectedArtistForSheet = nil
                            }
                            .fontWeight(.semibold)
                        }
                    }
            }
            .preferredColorScheme(theme.themeMode.preferredColorScheme)
            .tint(theme.accentColor)
        }
    }

    // MARK: - Нативный верхний Grabber (36x5pt, white 0.35) со свайпом вниз

    private var grabberHandle: some View {
        Capsule()
            .fill(Color.white.opacity(0.35))
            .frame(width: 36, height: 5)
            .padding(.vertical, 8)
            .padding(.horizontal, 44)
            .contentShape(Rectangle())
            .onTapGesture {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onDismiss()
            }
            .gesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { value in
                        if value.translation.height > 0 {
                            dismissDragOffset = value.translation.height * 0.55
                        }
                    }
                    .onEnded { value in
                        if value.translation.height > 85 || value.predictedEndTranslation.height > 180 {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            onDismiss()
                        } else {
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) {
                                dismissDragOffset = 0
                            }
                        }
                    }
            )
    }

    // MARK: - Крупная обложка (24pt поля, 14pt .continuous, 0.82 на паузе / 1.0 при игре)

    private func artworkHeroSection(side: CGFloat) -> some View {
        let track = player.currentTrack
        return ZStack {
            ArtworkImageView(
                url: track?.highResArtworkURL,
                trackId: track?.id,
                cornerRadius: 14
            )
            .matchedGeometryEffect(id: "playerCover", in: morphNS)
            .frame(width: side, height: side)
            .scaleEffect(player.isPlaying ? 1.0 : 0.82)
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
        }
        .frame(height: side)
    }

    // MARK: - Компактная шапка для режимов «Далее» и «Комментарии» (48x48 + инфо + кнопки)

    private var compactHeaderRow: some View {
        let track = player.currentTrack
        return HStack(spacing: 12) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) {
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

    // MARK: - Инфо-ряд основного режима: Название + Артист + две стеклянные кнопки 32×32

    private var titleAndActionsRow: some View {
        let track = player.currentTrack
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(track?.displayTitle ?? "Не исполняется")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(track?.artistName ?? "SoundCloud")
                        .font(.subheadline)
                        .foregroundStyle(Color.white.opacity(0.70))
                        .lineLimit(1)

                    if let remaining = player.sleepTimerRemainingSeconds {
                        Text("• \(TimeFormatter.formatSeconds(Double(remaining)))")
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(Color.white.opacity(0.75))
                    } else if player.sleepTimerOption == .endOfTrack {
                        Text("• Сон в конце")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.white.opacity(0.75))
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

    /// Две круглые стеклянные кнопки 32×32pt (лайк и меню `•••`)
    private var actionCircleButtons: some View {
        let track = player.currentTrack
        let isLiked = track.map { api.isTrackLiked($0.id) } ?? false
        let isOffline = track.map { cache.isTrackCached($0.id) } ?? false
        let isReposted = track.map { api.repostedTrackIDs.contains($0.id) } ?? false

        return HStack(spacing: 10) {
            Button {
                guard let track else { return }
                withAnimation(.spring(response: 0.28, dampingFraction: 0.48)) {
                    likeBounce = true
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.72)) {
                        likeBounce = false
                    }
                }
                Task { try? await api.toggleLike(for: track) }
            } label: {
                Image(systemName: isLiked ? "heart.fill" : "heart")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isLiked ? theme.accentColor : Color.white)
                    .scaleEffect(likeBounce ? 1.28 : 1.0)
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

    // MARK: - Секция «Далее» прямо внутри плеера (как на 2-м референсе)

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

                // 3 кнопки управления очередью: Shuffle, Repeat, Бесконечное радио (infinity)
                HStack(spacing: 8) {
                    queueModeButton(
                        icon: "shuffle",
                        isActive: player.isShuffleEnabled
                    ) {
                        player.toggleShuffle()
                    }

                    queueModeButton(
                        icon: player.repeatMode.iconName,
                        isActive: player.repeatMode != .off
                    ) {
                        player.cycleRepeatMode()
                    }

                    queueModeButton(
                        icon: "infinity",
                        isActive: player.isInfiniteRadioEnabled
                    ) {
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
                            .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.97))
                        }
                    }
                    .padding(.vertical, 4)
                }
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .black, location: 0.03),
                            .init(color: .black, location: 0.90),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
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
                    if isActive {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.white.opacity(0.92))
                    } else {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.white.opacity(0.10))
                    }
                }
        }
        .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.88))
    }

    // MARK: - Лента таймкод-комментариев SoundCloud внутри плеера

    private var inPlayerCommentsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Комментарии")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                    Text(comments.isEmpty ? "SoundCloud таймкоды" : "\(comments.count) комментариев")
                        .font(.caption)
                        .foregroundStyle(Color.white.opacity(0.60))
                }
                Spacer()
                if isLoadingComments {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(0.85)
                } else if let trackID = player.currentTrack?.id {
                    Button {
                        Task { await loadComments(for: trackID, force: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.80))
                            .frame(width: 32, height: 32)
                            .glassEffect(.clear.interactive(), in: Circle())
                    }
                    .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.88))
                }
            }
            .padding(.horizontal, 24)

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
                    .padding(.top, 12)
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
                                                        Capsule().fill(theme.accentColor.opacity(0.75))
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
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .black, location: 0.03),
                            .init(color: .black, location: 0.90),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }
        }
    }

    private func loadComments(for trackID: Int, force: Bool) async {
        if !force && loadedCommentsTrackID == trackID { return }
        isLoadingComments = true
        defer { isLoadingComments = false }
        if let fetched = try? await api.fetchTrackComments(trackID: trackID) {
            comments = fetched
            loadedCommentsTrackID = trackID
        }
    }

    // MARK: - Скраббер прогресса (7pt -> 11pt, без белого кружка, .caption2.monospacedDigit())

    private var elasticProgressScrubber: some View {
        let activeFraction = isScrubbingBar ? scrubFraction : player.progressFraction
        let displayedElapsed = isScrubbingBar ? (player.duration * scrubFraction) : player.currentTime
        let displayedRemaining = max(0, player.duration - displayedElapsed)

        return VStack(spacing: 7) {
            GeometryReader { geo in
                let barHeight: CGFloat = isScrubbingBar ? 11 : 7
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.24))
                        .frame(height: barHeight)

                    Capsule()
                        .fill(Color.white.opacity(isScrubbingBar ? 1.0 : 0.85))
                        .frame(width: max(barHeight, geo.size.width * activeFraction), height: barHeight)
                }
                .frame(height: 24)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if !isScrubbingBar {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                withAnimation(.spring(response: 0.24, dampingFraction: 0.72)) {
                                    isScrubbingBar = true
                                }
                                player.beginScrubbing()
                            }
                            let frac = min(1.0, max(0.0, Double(value.location.x / max(1, geo.size.width))))
                            scrubFraction = frac
                            player.updateScrubPreview(fraction: frac)
                        }
                        .onEnded { value in
                            let frac = min(1.0, max(0.0, Double(value.location.x / max(1, geo.size.width))))
                            player.endScrubbing(atFraction: frac)
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            withAnimation(.spring(response: 0.26, dampingFraction: 0.76)) {
                                isScrubbingBar = false
                            }
                        }
                )
            }
            .frame(height: 24)

            HStack {
                Text(TimeFormatter.formatSeconds(displayedElapsed))
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(isScrubbingBar ? Color.white : Color.white.opacity(0.58))
                    .animation(.easeInOut(duration: 0.16), value: isScrubbingBar)

                Spacer()

                if !player.combinedQualityBadge.isEmpty {
                    Text(player.combinedQualityBadge)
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
                    .foregroundStyle(isScrubbingBar ? Color.white : Color.white.opacity(0.58))
                    .animation(.easeInOut(duration: 0.16), value: isScrubbingBar)
            }
        }
    }

    // MARK: - Крупные кнопки управления (34pt / 42pt, без кругов, scaleEffect 0.88 + хаптик)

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
                            .contentTransition(.symbolEffect(.replace))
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

    // MARK: - Ползунок громкости (7pt -> 11pt, без кружка)

    private var elasticVolumeBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isDraggingVolume ? Color.white : Color.white.opacity(0.55))
                .scaleEffect(isDraggingVolume ? 1.12 : 1.0)
                .animation(.spring(response: 0.24, dampingFraction: 0.72), value: isDraggingVolume)

            GeometryReader { geo in
                let barHeight: CGFloat = isDraggingVolume ? 11 : 7
                let fraction = Double(min(1.0, max(0.0, volumeController.volume)))

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.24))
                        .frame(height: barHeight)

                    Capsule()
                        .fill(Color.white.opacity(isDraggingVolume ? 1.0 : 0.85))
                        .frame(width: max(barHeight, geo.size.width * fraction), height: barHeight)
                }
                .frame(height: 24)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if !isDraggingVolume {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                withAnimation(.spring(response: 0.24, dampingFraction: 0.72)) {
                                    isDraggingVolume = true
                                }
                            }
                            let frac = Float(min(1.0, max(0.0, value.location.x / max(1, geo.size.width))))
                            volumeController.setSystemVolume(frac)
                        }
                        .onEnded { _ in
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            withAnimation(.spring(response: 0.26, dampingFraction: 0.76)) {
                                isDraggingVolume = false
                            }
                        }
                )
            }
            .frame(height: 24)

            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isDraggingVolume ? Color.white : Color.white.opacity(0.55))
                .scaleEffect(isDraggingVolume ? 1.12 : 1.0)
                .animation(.spring(response: 0.24, dampingFraction: 0.72), value: isDraggingVolume)
        }
    }

    // MARK: - Нижний ряд из 3 кнопок (Комментарии | AirPlay + имя аудиовыхода | Очередь)

    private var bottomUtilityRow: some View {
        HStack(alignment: .top) {
            // 1. Слева: Таймкод-комментарии SoundCloud
            Button {
                withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) {
                    centerMode = (centerMode == .comments) ? .artwork : .comments
                }
            } label: {
                Image(systemName: centerMode == .comments ? "quote.bubble.fill" : "quote.bubble")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(centerMode == .comments ? Color.white : Color.white.opacity(0.72))
                    .frame(width: 46, height: 34)
                    .background {
                        if centerMode == .comments {
                            Capsule()
                                .fill(Color.white.opacity(0.24))
                                .glassEffect(.clear, in: Capsule())
                        }
                    }
            }
            .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.88))

            Spacer()

            // 2. По центру: Системный AVRoutePickerView + подпись текущего аудиовыхода (.caption2)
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

            // 3. Справа: Очередь воспроизведения
            Button {
                withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) {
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

// MARK: - Живой насыщенный MeshGradient + размытые цветовые пятна из обложки

private struct AnimatedMeshPlayerBackground: View {
    let palette: ExtractedPalette
    let isPlaying: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: !isPlaying)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let dx1 = Float(sin(t * 0.26) * 0.14)
            let dy1 = Float(cos(t * 0.21) * 0.12)
            let dx2 = Float(cos(t * 0.23) * 0.14)
            let dy2 = Float(sin(t * 0.18) * 0.12)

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
                            .fill(palette.accent.opacity(0.52))
                            .frame(width: geo.size.width * 0.96, height: geo.size.width * 0.96)
                            .offset(
                                x: CGFloat(dx1) * geo.size.width * 0.8 - geo.size.width * 0.15,
                                y: CGFloat(dy1) * geo.size.height * 0.5 - geo.size.height * 0.14
                            )

                        Circle()
                            .fill(palette.primary.opacity(0.46))
                            .frame(width: geo.size.width * 0.90, height: geo.size.width * 0.90)
                            .offset(
                                x: CGFloat(dx2) * geo.size.width * 0.7 + geo.size.width * 0.20,
                                y: CGFloat(dy2) * geo.size.height * 0.5 + geo.size.height * 0.16
                            )
                    }
                    .blur(radius: 78)
                }

                // Глубокая затемняющая вуаль для контрастности белых элементов управления без серой мути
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

// MARK: - Синхронизация эластичной полосы громкости с аппаратным уровнем громкости iOS

@MainActor
final class SystemVolumeController: ObservableObject {
    @Published var volume: Float = AVAudioSession.sharedInstance().outputVolume

    weak var systemSlider: UISlider?
    private var cancellable: AnyCancellable?

    init() {
        cancellable = AVAudioSession.sharedInstance()
            .publisher(for: \.outputVolume)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newVolume in
                self?.volume = newVolume
            }
    }

    func setSystemVolume(_ value: Float) {
        let clamped = min(1.0, max(0.0, value))
        volume = clamped
        systemSlider?.setValue(clamped, animated: false)
        systemSlider?.sendActions(for: .valueChanged)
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
