import SwiftUI

// MARK: - Полноценная страница «Статистика» в стиле Spotify Wrapped / Apple Music Replay

struct ListeningStatsView: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var stats = ListeningStatsManager.shared
    @ObservedObject private var theme = ThemeManager.shared
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var player = AudioPlayerManager.shared

    @State private var selectedPeriod: ListeningStatsPeriod = .week
    @State private var showResetConfirm: Bool = false

    var body: some View {
        let _ = stats.revision
        let snap = stats.snapshot(for: selectedPeriod)

        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Переключатель периода: Неделя / Месяц / Всё время
                periodPicker

                // Hero-карточка главного трека (Wrapped / Replay)
                if let top = snap.favoriteTrack {
                    heroFavoriteTrackCard(top: top, period: selectedPeriod)
                } else {
                    emptyWrappedCard(period: selectedPeriod)
                }

                // Главные цифры за период
                metricsGrid(snap: snap)

                // График активности за последние 7 дней
                dailyActivityCard(bars: snap.dailyBars)

                // Топ-5 треков за выбранный период
                if !snap.topTracks.isEmpty {
                    topTracksSection(tracks: snap.topTracks)
                }

                // Топ-артисты за выбранный период
                if !snap.topArtists.isEmpty {
                    topArtistsSection(artists: snap.topArtists)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
        }
        .contentMargins(.bottom, 145, for: .scrollContent)
        .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
        .navigationTitle("Статистика")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button(role: .destructive) {
                        showResetConfirm = true
                    } label: {
                        Label("Сбросить статистику", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 16, weight: .semibold))
                }
            }
        }
        .onAppear {
            stats.refreshForUI()
        }
        .confirmationDialog("Сбросить всю статистику прослушивания?", isPresented: $showResetConfirm, titleVisibility: .visible) {
            Button("Сбросить", role: .destructive) {
                stats.resetAll()
            }
            Button("Отмена", role: .cancel) {}
        }
    }

    // MARK: - Переключатель периода

    private var periodPicker: some View {
        HStack(spacing: 4) {
            ForEach(ListeningStatsPeriod.allCases) { period in
                let isSelected = (selectedPeriod == period)
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.80)) {
                        selectedPeriod = period
                    }
                } label: {
                    Text(period.title)
                        .font(.system(size: 14, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background {
                            if isSelected {
                                Capsule().fill(theme.accentColor)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(
            Capsule().fill(theme.cardBackground(in: systemScheme))
        )
    }

    // MARK: - Hero-карточка «Главный трек» (Wrapped)

    private func heroFavoriteTrackCard(top: PeriodTrackStat, period: ListeningStatsPeriod) -> some View {
        ZStack(alignment: .bottomLeading) {
            // Размытая подложка обложки + глубокий градиент
            ZStack {
                if let urlStr = top.artworkURL, let url = URL(string: urlStr) {
                    ArtworkImageView(url: url, trackId: top.id, cornerRadius: 0)
                        .scaledToFill()
                        .blur(radius: 34)
                        .scaleEffect(1.25)
                        .overlay(Color.black.opacity(0.46))
                } else {
                    LinearGradient(
                        colors: [theme.accentColor, theme.accentColor.opacity(0.45), Color.black.opacity(0.85)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                }

                LinearGradient(
                    colors: [Color.clear, Color.black.opacity(0.68)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .clipped()

            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label("#1 НА РЕПИТЕ • \(period.title.uppercased())", systemImage: "flame.fill")
                        .font(.system(size: 11, weight: .bold))
                        .tracking(0.6)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(theme.accentColor))
                    Spacer()
                }

                HStack(spacing: 16) {
                    ArtworkImageView(
                        url: top.artworkURL.flatMap(URL.init(string:)),
                        trackId: top.id,
                        cornerRadius: 14
                    )
                    .frame(width: 102, height: 102)
                    .shadow(color: .black.opacity(0.45), radius: 14, y: 6)

                    VStack(alignment: .leading, spacing: 6) {
                        Text(top.title)
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)

                        Text(top.artist)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.78))
                            .lineLimit(1)

                        HStack(spacing: 8) {
                            Text(ListeningStatsManager.russianPlays(max(1, top.playCount)))
                                .font(.system(size: 12.5, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(Color.white.opacity(0.20)))

                            Text(ListeningStatsManager.formatListeningTime(top.secondsListened))
                                .font(.system(size: 12.5, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(Color.white.opacity(0.85))
                        }
                    }
                    Spacer(minLength: 0)
                }

                if let playable = findTrackInLibrary(id: top.id) {
                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        player.playTrack(playable, in: [playable])
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 13, weight: .bold))
                            Text("Включить трек")
                                .font(.system(size: 14, weight: .semibold))
                        }
                        .foregroundStyle(.black)
                        .padding(.horizontal, 18)
                        .frame(height: 38)
                        .background(Capsule().fill(Color.white))
                    }
                    .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.94))
                }
            }
            .padding(18)
        }
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
    }

    private func emptyWrappedCard(period: ListeningStatsPeriod) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(theme.accentColor)
            Text("Твои итоги — \(period.title.lowercased())")
                .font(.system(size: 19, weight: .bold))
            Text("Включай любимые треки в Cloud X — здесь появятся твой главный трек на репите, минуты музыки и Топ-5.")
                .font(.system(size: 13.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
        .padding(.horizontal, 20)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(theme.cardBackground(in: systemScheme))
        )
    }

    // MARK: - Главные цифры за период

    private func metricsGrid(snap: PeriodStatsSnapshot) -> some View {
        VStack(spacing: 12) {
            // Крупная карточка минут
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(snap.period.subtitle.uppercased())
                        .font(.system(size: 11, weight: .bold))
                        .tracking(0.5)
                        .foregroundStyle(.secondary)

                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(snap.totalMinutes)")
                            .font(.system(size: 44, weight: .heavy, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(theme.accentColor)
                        Text(ListeningStatsManager.russianMinutes(snap.totalMinutes))
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(.primary)
                    }

                    if snap.totalMinutes >= 60 {
                        Text("Это \(ListeningStatsManager.formatListeningTime(snap.totalSeconds)) чистой музыки")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Image(systemName: "headphones")
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(theme.accentColor.opacity(0.28))
            }
            .padding(18)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(theme.cardBackground(in: systemScheme))
            )

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Прослушиваний")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("\(snap.totalPlays)")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .monospacedDigit()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(theme.cardBackground(in: systemScheme))
                )

                VStack(alignment: .leading, spacing: 4) {
                    Text("Разных треков")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("\(snap.uniqueTracks)")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .monospacedDigit()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(theme.cardBackground(in: systemScheme))
                )
            }
        }
    }

    // MARK: - График активности по дням

    private func dailyActivityCard(bars: [DailyActivityBar]) -> some View {
        let maxSec = max(60.0, bars.map(\.seconds).max() ?? 60.0)

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Активность за 7 дней")
                    .font(.system(size: 16, weight: .bold))
                Spacer()
                Text("мин/день")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .bottom, spacing: 10) {
                ForEach(bars) { bar in
                    let mins = Int(bar.seconds / 60.0)
                    let ratio = CGFloat(min(1.0, max(0.08, bar.seconds / maxSec)))
                    VStack(spacing: 6) {
                        Text(mins > 0 ? "\(mins)" : "")
                            .font(.system(size: 10, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(height: 14)

                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(bar.isToday || bar.seconds >= maxSec * 0.99
                                  ? theme.accentColor
                                  : theme.accentColor.opacity(0.32))
                            .frame(height: max(8, 86 * ratio))

                        Text(bar.label)
                            .font(.system(size: 11, weight: bar.isToday ? .bold : .medium))
                            .foregroundStyle(bar.isToday ? .primary : .secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 126, alignment: .bottom)
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(theme.cardBackground(in: systemScheme))
        )
    }

    // MARK: - Топ-5 треков

    private func topTracksSection(tracks: [PeriodTrackStat]) -> some View {
        let maxMetric = max(1.0, tracks.first.map { Double(max(1, $0.playCount)) * 100 + $0.secondsListened } ?? 1.0)

        return VStack(alignment: .leading, spacing: 12) {
            Text("Топ треков")
                .font(.system(size: 20, weight: .bold))

            VStack(spacing: 0) {
                ForEach(Array(tracks.enumerated()), id: \.element.id) { idx, item in
                    let score = Double(max(1, item.playCount)) * 100 + item.secondsListened
                    let frac = min(1.0, max(0.12, score / maxMetric))

                    Button {
                        if let playable = findTrackInLibrary(id: item.id) {
                            player.playTrack(playable, in: [playable])
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Text("\(idx + 1)")
                                .font(.system(size: 16, weight: .heavy, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(idx == 0 ? theme.accentColor : .secondary)
                                .frame(width: 22)

                            ArtworkImageView(
                                url: item.artworkURL.flatMap(URL.init(string:)),
                                trackId: item.id,
                                cornerRadius: 8
                            )
                            .frame(width: 48, height: 48)

                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)

                                Text(item.artist)
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)

                                GeometryReader { geo in
                                    Capsule()
                                        .fill(theme.accentColor.opacity(0.18))
                                        .overlay(alignment: .leading) {
                                            Capsule()
                                                .fill(theme.accentColor)
                                                .frame(width: geo.size.width * frac)
                                        }
                                }
                                .frame(height: 4)
                            }

                            VStack(alignment: .trailing, spacing: 2) {
                                Text("×\(max(1, item.playCount))")
                                    .font(.system(size: 13, weight: .bold))
                                    .monospacedDigit()
                                    .foregroundStyle(.primary)
                                Text(ListeningStatsManager.formatListeningTime(item.secondsListened))
                                    .font(.system(size: 11))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if idx < tracks.count - 1 {
                        Divider().padding(.leading, 84)
                    }
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(theme.cardBackground(in: systemScheme))
            )
        }
    }

    // MARK: - Топ-артисты

    private func topArtistsSection(artists: [PeriodArtistStat]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Топ артистов")
                .font(.system(size: 20, weight: .bold))

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(Array(artists.enumerated()), id: \.element.id) { idx, artist in
                    HStack(spacing: 10) {
                        ArtistAvatarView(
                            url: artist.artworkURL.flatMap(URL.init(string:)),
                            name: artist.name,
                            size: 44
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            Text("#\(idx + 1) \(artist.name)")
                                .font(.system(size: 14, weight: .semibold))
                                .lineLimit(1)
                            Text(ListeningStatsManager.formatListeningTime(artist.secondsListened))
                                .font(.system(size: 12))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(theme.cardBackground(in: systemScheme))
                    )
                }
            }
        }
    }

    private func findTrackInLibrary(id: Int) -> SCTrack? {
        if let t = api.likedTracks.first(where: { $0.id == id }) { return t }
        if let t = OfflineCacheManager.shared.cachedRecords.first(where: { $0.track.id == id })?.track { return t }
        if let t = player.queue.first(where: { $0.id == id }) { return t }
        return nil
    }
}
