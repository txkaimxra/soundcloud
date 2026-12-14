import AVFoundation
import AVKit
import Combine
import MediaPlayer
import SwiftUI
import UIKit

enum PlayerCenterMode {
    case artwork
    case lyricsInfo
    case queue
}

struct FullPlayerView: View {
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var cache = OfflineCacheManager.shared
    @ObservedObject private var theme = ThemeManager.shared
    @StateObject private var volumeController = SystemVolumeController()

    let onDismiss: () -> Void

    @State private var centerMode: PlayerCenterMode = .artwork
    @State private var isScrubbingBar: Bool = false
    @State private var scrubFraction: Double = 0
    @State private var isDraggingVolume: Bool = false
    @State private var showSleepTimerDialog: Bool = false
    @State private var likeBounce: Bool = false

    var body: some View {
        GeometryReader { geo in
            let safeTop = geo.safeAreaInsets.top
            let safeBottom = geo.safeAreaInsets.bottom
            let artworkSide = min(geo.size.width - 56, geo.size.height * 0.42)

            ZStack {
                // Живой анимированный MeshGradient + размытый фон из доминирующих цветов обложки
                AnimatedMeshPlayerBackground(
                    palette: player.currentPalette,
                    isPlaying: player.isPlaying
                )
                .ignoresSafeArea()

                // Скрытый мост MPVolumeView для синхронизации эластичного ползунка с аппаратной громкостью iPhone
                HiddenSystemVolumeBridge(controller: volumeController)
                    .frame(width: 1, height: 1)
                    .opacity(0.01)
                    .allowsHitTesting(false)

                VStack(spacing: 0) {
                    // Верхний индикатор свайпа вниз (Grabber)
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onDismiss()
                    } label: {
                        Capsule()
                            .fill(Color.white.opacity(0.40))
                            .frame(width: 38, height: 5)
                            .padding(.vertical, 8)
                            .padding(.horizontal, 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, max(8, safeTop + 2))
                    .padding(.bottom, 6)

                    // Центральная область: Обложка / Описание трека / Очередь
                    Group {
                        switch centerMode {
                        case .artwork:
                            artworkHeroSection(side: artworkSide)
                        case .lyricsInfo:
                            trackInfoGlassCard(height: artworkSide + 20)
                        case .queue:
                            upNextQueueCard(height: artworkSide + 20)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .animation(.spring(response: 0.40, dampingFraction: 0.82), value: centerMode)

                    Spacer(minLength: 14)

                    // Название, артист, кнопка лайка и кнопка •••
                    titleAndActionsRow
                        .padding(.horizontal, 28)

                    // Эластичный Apple Music скраббер прогресса (6pt -> 11pt, без белого шарика)
                    elasticProgressScrubber
                        .padding(.horizontal, 28)
                        .padding(.top, 18)

                    Spacer(minLength: 12)

                    // Крупные транспортные кнопки управления
                    transportControlsRow
                        .padding(.horizontal, 28)

                    Spacer(minLength: 12)

                    // Эластичный Apple Music ползунок громкости (6pt -> 11pt, без шарика)
                    elasticVolumeBar
                        .padding(.horizontal, 28)

                    // Чистая нижняя панель: SF Symbols 20pt .medium, стеклянная капсула только у активного режима
                    bottomUtilityRow
                        .padding(.horizontal, 34)
                        .padding(.top, 18)
                        .padding(.bottom, max(16, safeBottom + 10))
                }
            }
        }
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .confirmationDialog("Таймер сна", isPresented: $showSleepTimerDialog, titleVisibility: .visible) {
            ForEach(SleepTimerOption.allPresets) { preset in
                Button(preset.title) {
                    player.setSleepTimer(preset)
                }
            }
            Button("Отмена", role: .cancel) {}
        }
    }

    // MARK: - Обложка трека (0.84 на паузе / 1.0 при воспроизведении с цветной тенью и пружинной физикой)

    private func artworkHeroSection(side: CGFloat) -> some View {
        let track = player.currentTrack
        let corner: CGFloat = player.isPlaying ? 20 : 16

        return ZStack {
            ArtworkImageView(
                url: track?.highResArtworkURL,
                trackId: track?.id,
                cornerRadius: corner
            )
            .frame(width: side, height: side)
            .scaleEffect(player.isPlaying ? 1.0 : 0.84)
            .shadow(
                color: player.isPlaying
                    ? player.currentPalette.primary.opacity(0.45)
                    : Color.black.opacity(0.18),
                radius: player.isPlaying ? 28 : 10,
                x: 0,
                y: player.isPlaying ? 14 : 5
            )
            .shadow(
                color: Color.black.opacity(player.isPlaying ? 0.30 : 0.08),
                radius: player.isPlaying ? 16 : 6,
                x: 0,
                y: player.isPlaying ? 10 : 3
            )
            .animation(.spring(response: 0.45, dampingFraction: 0.72), value: player.isPlaying)
        }
        .frame(height: side + 16)
    }

    // MARK: - Стеклянная карточка Инфо / Описание трека

    private func trackInfoGlassCard(height: CGFloat) -> some View {
        let track = player.currentTrack
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("О треке", systemImage: "quote.bubble.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                Spacer()
                if let genre = track?.genre, !genre.isEmpty {
                    Text(genre)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.white.opacity(0.16)))
                        .foregroundStyle(.white)
                }
            }

            HStack(spacing: 16) {
                Label("\(TimeFormatter.compactCount(track?.playbackCount)) просл.", systemImage: "play.fill")
                Label("\(TimeFormatter.compactCount(track?.likesCount)) лайков", systemImage: "heart.fill")
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Color.white.opacity(0.75))

            Divider().overlay(Color.white.opacity(0.18))

            ScrollView(showsIndicators: false) {
                let desc = (track?.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                Text(desc.isEmpty ? "Автор не добавил описание или текст к этому треку." : desc)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(desc.isEmpty ? Color.white.opacity(0.55) : Color.white.opacity(0.92))
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(18)
        .frame(height: height)
        .glassEffect(.clear, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .padding(.horizontal, 24)
    }

    // MARK: - Очередь воспроизведения «Далее»

    private func upNextQueueCard(height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("Далее в очереди")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)

                Spacer()

                Button {
                    player.toggleShuffle()
                } label: {
                    Image(systemName: "shuffle")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(player.isShuffleEnabled ? Color.black : Color.white)
                        .frame(width: 36, height: 30)
                        .background(
                            Capsule().fill(player.isShuffleEnabled ? Color.white : Color.white.opacity(0.16))
                        )
                }
                .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.90))

                Button {
                    player.cycleRepeatMode()
                } label: {
                    Image(systemName: player.repeatMode.iconName)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(player.repeatMode != .off ? Color.black : Color.white)
                        .frame(width: 36, height: 30)
                        .background(
                            Capsule().fill(player.repeatMode != .off ? Color.white : Color.white.opacity(0.16))
                        )
                }
                .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.90))
            }

            if player.upcomingTracks.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "music.note.list")
                        .font(.system(size: 28))
                        .foregroundStyle(Color.white.opacity(0.45))
                    Text("В очереди больше нет треков")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.60))
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 8) {
                        ForEach(Array(player.upcomingTracks.enumerated()), id: \.offset) { offset, nextTrack in
                            let realIndex = player.currentIndex + 1 + offset
                            Button {
                                player.jumpToQueueIndex(realIndex)
                            } label: {
                                HStack(spacing: 10) {
                                    ArtworkImageView(
                                        url: nextTrack.highResArtworkURL,
                                        trackId: nextTrack.id,
                                        cornerRadius: 8
                                    )
                                    .frame(width: 42, height: 42)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(nextTrack.displayTitle)
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        Text(nextTrack.artistName)
                                            .font(.system(size: 12))
                                            .foregroundStyle(Color.white.opacity(0.68))
                                            .lineLimit(1)
                                    }

                                    Spacer()

                                    Text(nextTrack.formattedDuration)
                                        .font(.system(size: 11, weight: .semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(Color.white.opacity(0.55))

                                    Button {
                                        player.removeFromQueue(at: realIndex)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 16))
                                            .foregroundStyle(Color.white.opacity(0.45))
                                    }
                                    .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.88))
                                }
                                .padding(.vertical, 3)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.97))
                        }
                    }
                }
            }
        }
        .padding(16)
        .frame(height: height)
        .glassEffect(.clear, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .padding(.horizontal, 24)
    }

    // MARK: - Строка названия, артиста, лайка и круглой стеклянной кнопки •••

    private var titleAndActionsRow: some View {
        let track = player.currentTrack
        let isLiked = track.map { api.isTrackLiked($0.id) } ?? false
        let isOffline = track.map { cache.isTrackCached($0.id) } ?? false

        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(track?.displayTitle ?? "Не исполняется")
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(track?.artistName ?? "SoundCloud")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.76))
                        .lineLimit(1)

                    if let remaining = player.sleepTimerRemainingSeconds {
                        Text("• Сон \(TimeFormatter.formatSeconds(Double(remaining)))")
                            .font(.system(size: 12, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(Color.white.opacity(0.70))
                    } else if player.sleepTimerOption == .endOfTrack {
                        Text("• Сон в конце трека")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.70))
                    }
                }

                if let err = player.playbackError {
                    Text(err)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color(hex: 0xFF7B7B))
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 6)

            Button {
                guard let track else { return }
                withAnimation(.spring(response: 0.28, dampingFraction: 0.50)) {
                    likeBounce = true
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.70)) {
                        likeBounce = false
                    }
                }
                Task { try? await api.toggleLike(for: track) }
            } label: {
                Image(systemName: isLiked ? "heart.fill" : "heart")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isLiked ? Color(hex: 0xFA243C) : Color.white)
                    .scaleEffect(likeBounce ? 1.28 : 1.0)
                    .frame(width: 34, height: 34)
                    .glassEffect(.clear.interactive(), in: Circle())
            }
            .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.88, hapticStyle: .medium))

            Menu {
                if let track {
                    if isOffline {
                        Button(role: .destructive) {
                            cache.removeCachedTrack(track.id)
                        } label: {
                            Label("Удалить из офлайн-кэша", systemImage: "trash")
                        }
                    } else {
                        Button {
                            Task { try? await cache.downloadTrack(track) }
                        } label: {
                            Label("Скачать для офлайна", systemImage: "arrow.down.circle")
                        }
                    }
                }

                Menu("Скорость и тон") {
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

                Button {
                    showSleepTimerDialog = true
                } label: {
                    Label("Таймер сна", systemImage: "moon.zzz")
                }

                Button {
                    player.toggleShuffle()
                } label: {
                    Label(
                        player.isShuffleEnabled ? "Выключить перемешивание" : "Перемешать очередь",
                        systemImage: "shuffle"
                    )
                }

                Button {
                    player.cycleRepeatMode()
                } label: {
                    Label(player.repeatMode.title, systemImage: player.repeatMode.iconName)
                }

                if let url = track?.permalinkURL {
                    Button {
                        UIPasteboard.general.string = url
                    } label: {
                        Label("Скопировать ссылку на трек", systemImage: "link")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .glassEffect(.clear.interactive(), in: Circle())
            }
        }
    }

    // MARK: - Эластичный скраббер прогресса Apple Music (6pt -> 11pt, без белого шарика)

    private var elasticProgressScrubber: some View {
        let activeFraction = isScrubbingBar ? scrubFraction : player.progressFraction
        let displayedElapsed = isScrubbingBar ? (player.duration * scrubFraction) : player.currentTime
        let displayedRemaining = max(0, player.duration - displayedElapsed)

        return VStack(spacing: 7) {
            GeometryReader { geo in
                let barHeight: CGFloat = isScrubbingBar ? 11 : 6
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.24))
                        .frame(height: barHeight)

                    Capsule()
                        .fill(Color.white.opacity(isScrubbingBar ? 1.0 : 0.86))
                        .frame(width: max(barHeight, geo.size.width * activeFraction), height: barHeight)
                }
                .frame(height: 24)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if !isScrubbingBar {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                withAnimation(.spring(response: 0.26, dampingFraction: 0.72)) {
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
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.76)) {
                                isScrubbingBar = false
                            }
                        }
                )
            }
            .frame(height: 24)

            HStack {
                Text(TimeFormatter.formatSeconds(displayedElapsed))
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(isScrubbingBar ? Color.white : Color.white.opacity(0.60))
                    .animation(.easeInOut(duration: 0.16), value: isScrubbingBar)

                Spacer()

                if !player.combinedQualityBadge.isEmpty {
                    Text(player.combinedQualityBadge)
                        .font(.system(size: 10, weight: .bold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(Color.white.opacity(0.84))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(Color.white.opacity(0.14)))
                }

                Spacer()

                Text(TimeFormatter.formatSeconds(displayedRemaining, prefixMinus: true))
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(isScrubbingBar ? Color.white : Color.white.opacity(0.60))
                    .animation(.easeInOut(duration: 0.16), value: isScrubbingBar)
            }
        }
    }

    // MARK: - Крупные транспортные кнопки управления (Назад, Play/Pause, Вперёд)

    private var transportControlsRow: some View {
        HStack(spacing: 52) {
            Button {
                player.playPreviousTrack()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 56, height: 56)
                    .contentShape(Circle())
            }
            .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.86))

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
                            .font(.system(size: 44, weight: .bold))
                            .foregroundStyle(.white)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(width: 72, height: 72)
                .contentShape(Circle())
            }
            .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.86, hapticStyle: .medium))

            Button {
                player.playNextTrack()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 56, height: 56)
                    .contentShape(Circle())
            }
            .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.86))
        }
    }

    // MARK: - Эластичный ползунок громкости Apple Music (6pt -> 11pt, без белого шарика)

    private var elasticVolumeBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isDraggingVolume ? Color.white : Color.white.opacity(0.58))
                .scaleEffect(isDraggingVolume ? 1.12 : 1.0)
                .animation(.spring(response: 0.24, dampingFraction: 0.72), value: isDraggingVolume)

            GeometryReader { geo in
                let barHeight: CGFloat = isDraggingVolume ? 11 : 6
                let fraction = Double(min(1.0, max(0.0, volumeController.volume)))

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.24))
                        .frame(height: barHeight)

                    Capsule()
                        .fill(Color.white.opacity(isDraggingVolume ? 1.0 : 0.86))
                        .frame(width: max(barHeight, geo.size.width * fraction), height: barHeight)
                }
                .frame(height: 24)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if !isDraggingVolume {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                withAnimation(.spring(response: 0.26, dampingFraction: 0.72)) {
                                    isDraggingVolume = true
                                }
                            }
                            let frac = Float(min(1.0, max(0.0, value.location.x / max(1, geo.size.width))))
                            volumeController.setSystemVolume(frac)
                        }
                        .onEnded { _ in
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.76)) {
                                isDraggingVolume = false
                            }
                        }
                )
            }
            .frame(height: 24)

            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isDraggingVolume ? Color.white : Color.white.opacity(0.58))
                .scaleEffect(isDraggingVolume ? 1.12 : 1.0)
                .animation(.spring(response: 0.24, dampingFraction: 0.72), value: isDraggingVolume)
        }
    }

    // MARK: - Чистая нижняя панель SF Symbols (20pt, .medium; активная стеклянная капсула только у включённого режима)

    private var bottomUtilityRow: some View {
        HStack {
            // 1. Инфо / Комментарии
            Button {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                    centerMode = (centerMode == .lyricsInfo) ? .artwork : .lyricsInfo
                }
            } label: {
                Image(systemName: centerMode == .lyricsInfo ? "quote.bubble.fill" : "quote.bubble")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(centerMode == .lyricsInfo ? Color.white : Color.white.opacity(0.72))
                    .frame(width: 44, height: 34)
                    .background {
                        if centerMode == .lyricsInfo {
                            Capsule()
                                .fill(Color.white.opacity(0.22))
                                .glassEffect(.clear, in: Capsule())
                        }
                    }
            }
            .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.88))

            Spacer()

            // 2. Скорость (1.0x / 0.8x / 1.25x) — без серого кружка в обычном режиме
            Button {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                    player.cycleSpeedPreset()
                }
            } label: {
                let isCustomSpeed = player.speedPreset != .normal
                Text(player.speedPreset.shortLabel)
                    .font(.system(size: 15, weight: .medium))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(isCustomSpeed ? Color.white : Color.white.opacity(0.72))
                    .padding(.horizontal, isCustomSpeed ? 11 : 8)
                    .frame(height: 34)
                    .background {
                        if isCustomSpeed {
                            Capsule()
                                .fill(Color.white.opacity(0.22))
                                .glassEffect(.clear, in: Capsule())
                        }
                    }
            }
            .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.88))

            Spacer()

            // 3. AirPlay (AVRoutePickerView) — чистый символ без рамки
            AirPlayRoutePicker()
                .frame(width: 38, height: 34)

            Spacer()

            // 4. Очередь воспроизведения
            Button {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                    centerMode = (centerMode == .queue) ? .artwork : .queue
                }
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(centerMode == .queue ? Color.white : Color.white.opacity(0.72))
                        .frame(width: 44, height: 34)
                        .background {
                            if centerMode == .queue {
                                Capsule()
                                    .fill(Color.white.opacity(0.22))
                                    .glassEffect(.clear, in: Capsule())
                            }
                        }

                    if (player.isShuffleEnabled || player.repeatMode != .off) && centerMode != .queue {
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

// MARK: - Живой анимированный MeshGradient + размытые цветовые сферы из обложки

private struct AnimatedMeshPlayerBackground: View {
    let palette: ExtractedPalette
    let isPlaying: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: !isPlaying)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let dx1 = Float(sin(t * 0.28) * 0.14)
            let dy1 = Float(cos(t * 0.22) * 0.12)
            let dx2 = Float(cos(t * 0.24) * 0.14)
            let dy2 = Float(sin(t * 0.19) * 0.12)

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

                // Дополнительные мягко плавающие световые пятна для глубины как в Apple Music
                GeometryReader { geo in
                    ZStack {
                        Circle()
                            .fill(palette.accent.opacity(0.45))
                            .frame(width: geo.size.width * 0.95, height: geo.size.width * 0.95)
                            .offset(
                                x: CGFloat(dx1) * geo.size.width * 0.8 - geo.size.width * 0.15,
                                y: CGFloat(dy1) * geo.size.height * 0.5 - geo.size.height * 0.14
                            )

                        Circle()
                            .fill(palette.primary.opacity(0.42))
                            .frame(width: geo.size.width * 0.88, height: geo.size.width * 0.88)
                            .offset(
                                x: CGFloat(dx2) * geo.size.width * 0.7 + geo.size.width * 0.20,
                                y: CGFloat(dy2) * geo.size.height * 0.5 + geo.size.height * 0.16
                            )
                    }
                    .blur(radius: 76)
                }

                // Контрастная вуаль для идеальной читаемости белых элементов управления
                Color.black.opacity(0.26)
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
        picker.tintColor = UIColor.white.withAlphaComponent(0.72)
        picker.activeTintColor = UIColor.white
        picker.prioritizesVideoDevices = false
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
