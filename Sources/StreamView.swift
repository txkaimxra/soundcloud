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
            VStack(alignment: .leading, spacing: 16) {
                // Шапка «Поток» 34pt .bold на одной оси со стеклянной капсулой кнопок (36pt)
                HStack(alignment: .center, spacing: 12) {
                    Text("Поток")
                        .font(.system(size: 34, weight: .bold, design: .default))
                        .tracking(-0.4)
                        .foregroundStyle(.primary)

                    Spacer()

                    HStack(spacing: 2) {
                        if api.isAuthenticated {
                            Button {
                                Task { _ = try? await api.fetchStream() }
                            } label: {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    .frame(width: 38, height: 36)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.88))
                            .accessibilityLabel("Обновить поток")
                        }

                        Button(action: onOpenSettings) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.primary)
                                .frame(width: 38, height: 36)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.88))
                        .accessibilityLabel("Настройки")
                    }
                    .padding(.horizontal, 4)
                    .frame(height: 36)
                    .interactiveGlassCapsule()
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                if !api.isAuthenticated {
                    unauthenticatedStreamState
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                } else {
                    // Стеклянные фильтры потока с пружинным AppleMusicButtonStyle
                    HStack(spacing: 8) {
                        ForEach(StreamFilterMode.allCases) { mode in
                            let selected = (filterMode == mode)
                            Button {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                                    filterMode = mode
                                }
                            } label: {
                                Text(mode.rawValue)
                                    .font(.system(size: 14, weight: .semibold))
                                    .lineLimit(1)
                                    .fixedSize()
                                    .foregroundStyle(selected ? Color.white : Color.primary)
                                    .padding(.horizontal, 16)
                                    .frame(height: 34)
                                    .background {
                                        if selected {
                                            Capsule().fill(theme.accentColor)
                                        }
                                    }
                                    .interactiveGlassCapsule(tint: selected ? theme.accentColor : nil)
                            }
                            .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.92))
                        }

                        Spacer()
                    }
                    .padding(.horizontal, 16)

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
                        LazyVStack(spacing: 0) {
                            ForEach(Array(filteredItems.enumerated()), id: \.element.id) { index, item in
                                streamRow(for: item)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 10)

                                if index < filteredItems.count - 1 {
                                    Divider()
                                        .padding(.leading, 76)
                                }
                            }
                        }
                    }
                }
            }
        }
        .contentMargins(.bottom, 130, for: .scrollContent)
        .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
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
            .buttonStyle(AppleMusicButtonStyle())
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
    private func streamRow(for item: SCStreamItem) -> some View {
        let actorName = item.actor?.username ?? "Артист"

        VStack(alignment: .leading, spacing: 8) {
            // Шапка артиста / репоста: аккуратный аватар с градиентом и однострочный бейдж
            HStack(spacing: 8) {
                ArtistAvatarView(
                    url: item.actor?.highResAvatarURL,
                    name: actorName,
                    size: 26
                )

                Text(actorName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                HStack(spacing: 3) {
                    Image(systemName: item.isRepost ? "arrow.2.squarepath" : "sparkles")
                        .font(.system(size: 10, weight: .semibold))
                    Text(item.badgeText)
                        .font(.caption2.weight(.semibold))
                }
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(item.isRepost ? Color.secondary : theme.accentColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule().fill(
                        item.isRepost
                            ? Color.secondary.opacity(0.14)
                            : theme.accentColor.opacity(0.14)
                    )
                )

                Spacer(minLength: 4)

                if !item.relativeDateText.isEmpty {
                    Text(item.relativeDateText)
                        .font(.caption2)
                        .lineLimit(1)
                        .fixedSize()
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
                            cornerRadius: 12,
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
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.98))
            }
        }
    }
}
