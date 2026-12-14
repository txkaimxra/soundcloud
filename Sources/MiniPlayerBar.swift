import SwiftUI
import UIKit

/// Нативный мини-плеер внутри `.tabViewBottomAccessory` (iOS 26 Liquid Glass).
/// Поддерживает горизонтальный свайп влево/вправо для переключения треков с тактильным откликом.
struct MiniPlayerBar: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var theme = ThemeManager.shared

    let onExpand: () -> Void

    @State private var swipeOffset: CGFloat = 0

    private var isInline: Bool {
        placement == .inline
    }

    var body: some View {
        let hasTrack = player.currentTrack != nil

        HStack(spacing: isInline ? 9 : 11) {
            // Обложка трека или заглушка в простое
            Group {
                if let track = player.currentTrack {
                    ArtworkImageView(
                        url: track.highResArtworkURL,
                        trackId: track.id,
                        cornerRadius: isInline ? 6 : 8
                    )
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: isInline ? 6 : 8, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                        Image(systemName: "music.note")
                            .font(.system(size: isInline ? 13 : 15, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: isInline ? 30 : 38, height: isInline ? 30 : 38)

            // Название трека и артист (или «Не исполняется»)
            if let track = player.currentTrack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(track.displayTitle)
                        .font(.system(size: isInline ? 13 : 15, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if !isInline {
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
                .offset(x: swipeOffset)
            } else {
                Text("Не исполняется")
                    .font(.system(size: isInline ? 13 : 15, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            // Кнопки управления воспроизведением с пружинным AppleMusicButtonStyle
            HStack(spacing: isInline ? 2 : 4) {
                Button {
                    player.togglePlayPause()
                } label: {
                    ZStack {
                        if player.isBuffering && hasTrack {
                            ProgressView()
                                .scaleEffect(0.8)
                        } else {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: isInline ? 16 : 19, weight: .semibold))
                                .foregroundStyle(hasTrack ? Color.primary : Color.secondary.opacity(0.4))
                                .contentTransition(.symbolEffect(.replace))
                        }
                    }
                    .frame(width: isInline ? 32 : 36, height: 36)
                    .contentShape(Circle())
                }
                .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.86))
                .disabled(!hasTrack)

                if !isInline {
                    Button {
                        player.playNextTrack()
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(hasTrack ? Color.primary : Color.secondary.opacity(0.4))
                            .frame(width: 34, height: 36)
                            .contentShape(Circle())
                    }
                    .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.86))
                    .disabled(!hasTrack)
                }
            }
        }
        .padding(.horizontal, isInline ? 10 : 14)
        .padding(.vertical, isInline ? 4 : 6)
        .frame(maxWidth: .infinity)
        .background {
            Capsule()
                .fill(Color(.systemBackground).opacity(isInline ? 0.34 : 0.48))
        }
        .glassEffect(.regular.interactive(), in: Capsule())
        .shadow(color: Color.black.opacity(0.16), radius: 10, y: 4)
        .contentShape(Capsule())
        .onTapGesture {
            guard hasTrack else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onExpand()
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 20)
                .onChanged { value in
                    guard hasTrack else { return }
                    let dx = value.translation.width
                    let dy = value.translation.height
                    if abs(dx) > abs(dy) * 1.3 {
                        swipeOffset = max(-36, min(36, dx * 0.35))
                    }
                }
                .onEnded { value in
                    guard hasTrack else {
                        swipeOffset = 0
                        return
                    }
                    let dx = value.translation.width
                    let dy = value.translation.height
                    if abs(dx) > abs(dy) * 1.3 && abs(dx) > 44 {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        if dx < 0 {
                            player.playNextTrack()
                        } else {
                            player.playPreviousTrack()
                        }
                    }
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
                        swipeOffset = 0
                    }
                }
        )
    }
}
