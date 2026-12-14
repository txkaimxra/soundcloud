import SwiftUI

struct MiniPlayerBar: View {
    @ObservedObject var player = AudioPlayerManager.shared
    @ObservedObject var theme = ThemeManager.shared

    let namespace: Namespace.ID
    let isExpanded: Bool
    let onExpand: () -> Void

    var body: some View {
        let hasTrack = player.currentTrack != nil

        HStack(spacing: 12) {
            // Миниатюра обложки 40x40 со скруглением 10pt
            Group {
                if let track = player.currentTrack {
                    if !isExpanded {
                        ArtworkImageView(
                            url: track.highResArtworkURL,
                            trackId: track.id,
                            cornerRadius: 10
                        )
                        .matchedGeometryEffect(id: "playerArtwork", in: namespace)
                    } else {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.secondary.opacity(0.15))
                    }
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.secondary.opacity(0.14))
                        Image(systemName: "music.note")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 40, height: 40)

            // Название трека / «Не исполняется»
            if let track = player.currentTrack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(track.displayTitle)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    HStack(spacing: 5) {
                        if let error = player.playbackError {
                            Text(error)
                                .font(.system(size: 12))
                                .foregroundStyle(.red)
                                .lineLimit(1)
                        } else {
                            Text(track.artistName)
                                .font(.system(size: 12, weight: .regular))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            } else {
                Text("Не исполняется")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            // Кнопки управления воспроизведением
            HStack(spacing: 4) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    player.togglePlayPause()
                } label: {
                    ZStack {
                        if player.isBuffering && hasTrack {
                            ProgressView()
                                .scaleEffect(0.85)
                        } else {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 19, weight: .bold))
                                .foregroundStyle(hasTrack ? Color.primary : Color.secondary.opacity(0.38))
                                .contentTransition(.symbolEffect(.replace))
                        }
                    }
                    .frame(width: 38, height: 38)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(!hasTrack)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    player.playNextTrack()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(hasTrack ? Color.primary : Color.secondary.opacity(0.38))
                        .frame(width: 36, height: 38)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(!hasTrack)
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .frame(height: 56)
        .overlay(alignment: .bottom) {
            if hasTrack && player.duration > 0 {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Color.primary.opacity(0.06)
                        theme.accentColor
                            .frame(width: max(0, geo.size.width * player.progressFraction))
                    }
                }
                .frame(height: 2)
                .padding(.horizontal, 20)
            }
        }
        .clipShape(Capsule())
        .liquidGlassCapsule(regular: true)
        .contentShape(Capsule())
        .onTapGesture {
            guard hasTrack else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onExpand()
        }
        .gesture(
            DragGesture(minimumDistance: 16)
                .onEnded { value in
                    if value.translation.height < -24 && hasTrack {
                        onExpand()
                    }
                }
        )
    }
}
