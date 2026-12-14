import SwiftUI

enum StreamFilterMode: String, CaseIterable, Identifiable {
    case all = "Все"
    case releases = "Релизы"
    case reposts = "Репосты"

    var id: String { rawValue }
}

struct StreamView: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var theme = ThemeManager.shared

    let onOpenSettings: () -> Void
    @State private var filterMode: StreamFilterMode = .all

    private var filteredItems: [SCStreamItem] {
        switch filterMode {
        case .all:
            return api.streamItems
        case .releases:
            return api.streamItems.filter { !$0.isRepost }
        case .reposts:
            return api.streamItems.filter { $0.isRepost }
        }
    }

    private var streamPlayableTracks: [SCTrack] {
        filteredItems.compactMap(\.track)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Крупный заголовок «Поток»
                HStack {
                    Text("Поток")
                        .font(.system(size: 34, weight: .bold))
                        .tracking(-0.4)

                    Spacer()

                    if api.isAuthenticated {
                        Button {
                            Task { try? await api.fetchStream() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(theme.accentColor)
                                .frame(width: 36, height: 36)
                                .background(Circle().fill(theme.cardBackground(in: systemScheme)))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)

                if !api.isAuthenticated {
                    unauthenticatedStreamState
                        .padding(.horizontal, 20)
                        .padding(.top, 24)
                } else {
                    // Переключатель фильтров потока
                    HStack(spacing: 8) {
                        ForEach(StreamFilterMode.allCases) { mode in
                            let selected = (filterMode == mode)
                            Button {
                                UISelectionFeedbackGenerator().selectionChanged()
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                                    filterMode = mode
                                }
                            } label: {
                                Text(mode.rawValue)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(selected ? Color.white : Color.primary)
                                    .padding(.horizontal, 16)
                                    .frame(height: 34)
                                    .background(
                                        Capsule().fill(selected ? theme.accentColor : theme.cardBackground(in: systemScheme))
                                    )
                            }
                            .buttonStyle(.plain)
                        }

                        Spacer()
                    }
                    .padding(.horizontal, 20)

                    if api.isLoadingStream && api.streamItems.isEmpty {
                        VStack(spacing: 12) {
                            ProgressView()
                            Text("Загружаем свежие релизы…")
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 56)
                    } else if filteredItems.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "waveform.badge.magnifyingglass")
                                .font(.system(size: 36))
                                .foregroundStyle(.secondary)
                            Text("В потоке пока пусто")
                                .font(.system(size: 17, weight: .semibold))
                            Text("Подпишитесь на любимых артистов в SoundCloud, чтобы видеть их новые треки и репосты.")
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 32)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                    } else {
                        LazyVStack(spacing: 14) {
                            ForEach(filteredItems) { item in
                                streamCard(for: item)
                            }
                        }
                        .padding(.horizontal, 20)
                    }
                }

                FloatingBarsBottomSpacer()
            }
        }
        .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
        .navigationBarHidden(true)
        .refreshable {
            if api.isAuthenticated {
                _ = try? await api.fetchStream()
            }
        }
    }

    private var unauthenticatedStreamState: some View {
        VStack(spacing: 14) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: 42, weight: .medium))
                .foregroundStyle(theme.accentColor)

            Text("Лента ваших подписок")
                .font(.system(size: 20, weight: .bold))

            Text("Войдите по oauth_token в настройках, чтобы слушать свежие релизы и репосты от артистов, на которых вы подписаны.")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Button(action: onOpenSettings) {
                Text("Открыть настройки аккаунта")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 22)
                    .frame(height: 44)
                    .background(Capsule().fill(theme.accentColor))
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(theme.cardBackground(in: systemScheme))
        )
    }

    @ViewBuilder
    private func streamCard(for item: SCStreamItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            // Шапка автора / репоста
            HStack(spacing: 8) {
                ArtworkImageView(
                    url: item.actor?.highResAvatarURL,
                    cornerRadius: 12,
                    placeholderIcon: "person.fill"
                )
                .frame(width: 24, height: 24)
                .clipShape(Circle())

                Text(item.actor?.username ?? "Артист")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Label(item.badgeText, systemImage: item.isRepost ? "arrow.2.squarepath" : "sparkles")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(item.isRepost ? Color.secondary : theme.accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(
                        Capsule().fill(
                            item.isRepost
                                ? Color.secondary.opacity(0.14)
                                : theme.accentColor.opacity(0.14)
                        )
                    )

                Spacer()

                if !item.relativeDateText.isEmpty {
                    Text(item.relativeDateText)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }

            if let track = item.track {
                TrackRowView(track: track, contextQueue: streamPlayableTracks)
            } else if let playlist = item.playlist {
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
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text("\(playlist.authorName) • \(TimeFormatter.russianTrackCount(playlist.resolvedTrackCount))")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer()

                        Image(systemName: "chevron.right")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(theme.cardBackground(in: systemScheme))
        )
    }
}
