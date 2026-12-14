import AVKit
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

    let namespace: Namespace.ID
    let onDismiss: () -> Void

    @State private var centerMode: PlayerCenterMode = .artwork
    @State private var dragOffsetY: CGFloat = 0
    @State private var isScrubbingBar: Bool = false
    @State private var scrubFraction: Double = 0
    @State private var showSleepTimerDialog: Bool = false
    @State private var likeBounce: Bool = false

    var body: some View {
        GeometryReader { geo in
            let safeTop = geo.safeAreaInsets.top
            let safeBottom = geo.safeAreaInsets.bottom
            let artworkSide = min(geo.size.width - 56, geo.size.height * 0.42)

            ZStack {
                // Размытый многослойный динамический фон из доминирующих цветов обложки
                dynamicLiquidBackground
                    .ignoresSafeArea()

                VStack(spacing: 0) {
                    // Верхний индикатор свайпа вниз (Grabber)
                    Capsule()
                        .fill(Color.white.opacity(0.38))
                        .frame(width: 38, height: 5)
                        .padding(.top, max(10, safeTop + 6))
                        .padding(.bottom, 12)
                        .onTapGesture {
                            onDismiss()
                        }

                    // Центральная область: Обложка / Описание трека / Очередь
                    Group {
                        switch centerMode {
                        case .artwork:
                            artworkHeroSection(side: artworkSide)
                        case .lyricsInfo:
                            trackInfoGlassCard(height: artworkSide + 24)
                        case .queue:
                            upNextQueueCard(height: artworkSide + 24)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .animation(.spring(response: 0.40, dampingFraction: 0.82), value: centerMode)

                    Spacer(minLength: 14)

                    // Блок названия, артиста, лайка и кнопки •••
                    titleAndActionsRow
                        .padding(.horizontal, 28)

                    // Интерактивный утолщающийся слайдер прогресса Apple Music
                    elasticProgressScrubber
                        .padding(.horizontal, 28)
                        .padding(.top, 18)

                    Spacer(minLength: 12)

                    // Крупные транспортные кнопки управления
                    transportControlsRow
                        .padding(.horizontal, 28)

                    Spacer(minLength: 12)

                    // Системный ползунок громкости (MPVolumeView)
                    volumeControlRow
                        .padding(.horizontal, 28)

                    // Нижний ряд кнопок: Инфо/Текст, Скорость, AirPlay (AVRoutePickerView), Очередь
                    bottomUtilityRow
                        .padding(.horizontal, 32)
                        .padding(.top, 18)
                        .padding(.bottom, max(16, safeBottom + 10))
                }
            }
            .clipShape(
                RoundedRectangle(
                    cornerRadius: dragOffsetY > 4 ? 36 : 0,
                    style: .continuous
                )
            )
            .offset(y: max(0, dragOffsetY))
            .gesture(
                DragGesture(minimumDistance: 14, coordinateSpace: .global)
                    .onChanged { value in
                        // Не перехватываем горизонтальный скраббинг и скролл очереди
                        guard centerMode == .artwork || value.startLocation.y < 140 else { return }
                        if value.translation.height > 0 && abs(value.translation.height) > abs(value.translation.width) {
                            dragOffsetY = value.translation.height * 0.88
                        }
                    }
                    .onEnded { value in
                        let predicted = value.predictedEndTranslation.height
                        if dragOffsetY > 115 || predicted > 240 {
                            dragOffsetY = 0
                            onDismiss()
                        } else {
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.80)) {
                                dragOffsetY = 0
                            }
                        }
                    }
            )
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

    // MARK: - Динамический размытый фон Liquid Glass

    private var dynamicLiquidBackground: some View {
        ZStack {
            Color(hex: 0x0A0B10)

            LinearGradient(
                colors: [
                    player.currentPalette.primary,
                    player.currentPalette.secondary,
                    Color(hex: 0x09090D)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .opacity(0.92)

            GeometryReader { geo in
                ZStack {
                    Circle()
                        .fill(player.currentPalette.accent.opacity(0.65))
                        .frame(width: geo.size.width * 0.95, height: geo.size.width * 0.95)
                        .offset(
                            x: player.isPlaying ? -geo.size.width * 0.18 : -geo.size.width * 0.05,
                            y: -geo.size.height * 0.12
                        )

                    Circle()
                        .fill(player.currentPalette.primary.opacity(0.70))
                        .frame(width: geo.size.width * 0.90, height: geo.size.width * 0.90)
                        .offset(
                            x: player.isPlaying ? geo.size.width * 0.22 : geo.size.width * 0.10,
                            y: geo.size.height * 0.18
                        )
                }
                .blur(radius: 74)
                .animation(.easeInOut(duration: 2.2), value: player.isPlaying)
            }

            // Контрастная стеклянная вуаль
            Color.black.opacity(0.30)
        }
    }

    // MARK: - Центральная обложка (масштаб 0.82 на паузе / 1.0 при воспроизведении с пружинной физикой)

    private func artworkHeroSection(side: CGFloat) -> some View {
        let track = player.currentTrack
        let corner: CGFloat = player.isPlaying ? 20 : 16

        return ZStack {
            ArtworkImageView(
                url: track?.highResArtworkURL,
                trackId: track?.id,
                cornerRadius: corner
            )
            .matchedGeometryEffect(id: "playerArtwork", in: namespace)
            .frame(width: side, height: side)
            .scaleEffect(player.isPlaying ? 1.0 : 0.82)
            .shadow(
                color: Color.black.opacity(player.isPlaying ? 0.48 : 0.24),
                radius: player.isPlaying ? 28 : 12,
                x: 0,
                y: player.isPlaying ? 16 : 6
            )
            .animation(.spring(response: 0.45, dampingFraction: 0.72, blendDuration: 0.1), value: player.isPlaying)
        }
        .frame(height: side + 16)
    }

    // MARK: - Стеклянная карточка Инфо / Текст трека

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
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.5)
                )
        )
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

                // Кнопка Шаффл
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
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
                .buttonStyle(.plain)

                // Кнопка Повтор (Выкл / Все / Один)
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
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
                .buttonStyle(.plain)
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
                            HStack(spacing: 10) {
                                ArtworkImageView(
                                    url: nextTrack.highResArtworkURL,
                                    trackId: nextTrack.id,
                                    cornerRadius: 7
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
                                .buttonStyle(.plain)
                            }
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                player.jumpToQueueIndex(realIndex)
                            }
                        }
                    }
                }
            }
        }
        .padding(16)
        .frame(height: height)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.5)
                )
        )
        .padding(.horizontal, 24)
    }

    // MARK: - Строка названия, артиста, лайка и круглой кнопки •••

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
                            .foregroundStyle(Color.white.opacity(0.7))
                    } else if player.sleepTimerOption == .endOfTrack {
                        Text("• Сон в конце трека")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.7))
                    }
                }

                if let err = player.playbackError {
                    Text(err)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color(hex: 0xFF6B6B))
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 6)

            // Круглая стеклянная кнопка лайка
            Button {
                guard let track else { return }
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                withAnimation(.spring(response: 0.28, dampingFraction: 0.52)) {
                    likeBounce = true
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                        likeBounce = false
                    }
                }
                Task { try? await api.toggleLike(for: track) }
            } label: {
                Image(systemName: isLiked ? "heart.fill" : "heart")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(isLiked ? Color(hex: 0xFA243C) : Color.white)
                    .scaleEffect(likeBounce ? 1.28 : 1.0)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.white.opacity(0.15)))
            }
            .buttonStyle(.plain)

            // Круглая стеклянная кнопка •••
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
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.white.opacity(0.15)))
            }
        }
    }

    // MARK: - Интерактивный слайдер прогресса (утолщается с 7pt до 14pt при касании)

    private var elasticProgressScrubber: some View {
        let activeFraction = isScrubbingBar ? scrubFraction : player.progressFraction
        let displayedElapsed = isScrubbingBar ? (player.duration * scrubFraction) : player.currentTime
        let displayedRemaining = max(0, player.duration - displayedElapsed)

        return VStack(spacing: 8) {
            GeometryReader { geo in
                let barHeight: CGFloat = isScrubbingBar ? 14 : 7
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.24))
                        .frame(height: barHeight)

                    Capsule()
                        .fill(Color.white.opacity(isScrubbingBar ? 1.0 : 0.90))
                        .frame(width: max(barHeight, geo.size.width * activeFraction), height: barHeight)
                }
                .frame(height: 24)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if !isScrubbingBar {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                withAnimation(.spring(response: 0.26, dampingFraction: 0.75)) {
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
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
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
                    .foregroundStyle(Color.white.opacity(isScrubbingBar ? 0.95 : 0.65))

                Spacer()

                if !player.combinedQualityBadge.isEmpty {
                    Text(player.combinedQualityBadge)
                        .font(.system(size: 10, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.white.opacity(0.88))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule().fill(Color.white.opacity(0.16))
                        )
                }

                Spacer()

                Text(TimeFormatter.formatSeconds(displayedRemaining, prefixMinus: true))
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(isScrubbingBar ? 0.95 : 0.65))
            }
        }
    }

    // MARK: - Крупные транспортные кнопки (Назад, Play/Pause, Вперёд)

    private var transportControlsRow: some View {
        HStack(spacing: 52) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.playPreviousTrack()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 56, height: 56)
                    .contentShape(Circle())
            }
            .buttonStyle(PlayerSpringButtonStyle())

            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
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
            .buttonStyle(PlayerSpringButtonStyle())

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.playNextTrack()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 56, height: 56)
                    .contentShape(Circle())
            }
            .buttonStyle(PlayerSpringButtonStyle())
        }
    }

    // MARK: - Системный ползунок громкости (MPVolumeView)

    private var volumeControlRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.65))

            SystemVolumeSlider()
                .frame(height: 24)

            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.65))
        }
    }

    // MARK: - Нижний ряд кнопок (Инфо/Текст, Скорость, AirPlay, Очередь)

    private var bottomUtilityRow: some View {
        HStack {
            // 1. Инфо / Текст трека
            Button {
                UISelectionFeedbackGenerator().selectionChanged()
                centerMode = (centerMode == .lyricsInfo) ? .artwork : .lyricsInfo
            } label: {
                Image(systemName: "quote.bubble")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(centerMode == .lyricsInfo ? Color.black : Color.white.opacity(0.78))
                    .frame(width: 40, height: 34)
                    .background(
                        Capsule().fill(centerMode == .lyricsInfo ? Color.white : Color.clear)
                    )
            }
            .buttonStyle(.plain)

            Spacer()

            // 2. Переключатель скорости (Slowed 0.8x / 1.0x / Nightcore 1.25x)
            Button {
                UISelectionFeedbackGenerator().selectionChanged()
                player.cycleSpeedPreset()
            } label: {
                Text(player.speedPreset.shortLabel)
                    .font(.system(size: 13, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(player.speedPreset != .normal ? Color.black : Color.white.opacity(0.80))
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(
                        Capsule().fill(player.speedPreset != .normal ? Color.white : Color.white.opacity(0.14))
                    )
            }
            .buttonStyle(.plain)

            Spacer()

            // 3. AirPlay (AVRoutePickerView)
            AirPlayRoutePicker()
                .frame(width: 36, height: 34)

            Spacer()

            // 4. Очередь
            Button {
                UISelectionFeedbackGenerator().selectionChanged()
                centerMode = (centerMode == .queue) ? .artwork : .queue
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(centerMode == .queue ? Color.black : Color.white.opacity(0.78))
                        .frame(width: 40, height: 34)
                        .background(
                            Capsule().fill(centerMode == .queue ? Color.white : Color.clear)
                        )

                    if player.isShuffleEnabled || player.repeatMode != .off {
                        Circle()
                            .fill(Color.white)
                            .frame(width: 5, height: 5)
                            .offset(x: -4, y: 4)
                    }
                }
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - Нативный MPVolumeView и AVRoutePickerView (UIKit мосты)

struct SystemVolumeSlider: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let volumeView = MPVolumeView(frame: .zero)
        volumeView.showsVolumeSlider = true
        // Начиная с iOS 13 выбор AirPlay вынесен в отдельный AVRoutePickerView
        if let slider = volumeView.subviews.first(where: { $0 is UISlider }) as? UISlider {
            slider.minimumTrackTintColor = UIColor.white.withAlphaComponent(0.92)
            slider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.24)
            slider.setThumbImage(UIImage(), for: .normal)
            slider.setThumbImage(UIImage(), for: .highlighted)
        }
        return volumeView
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}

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

struct PlayerSpringButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.86 : 1.0)
            .opacity(configuration.isPressed ? 0.78 : 1.0)
            .animation(.spring(response: 0.24, dampingFraction: 0.68), value: configuration.isPressed)
    }
}
