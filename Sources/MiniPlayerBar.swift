import SwiftUI
import UIKit

/// Нативный мини-плеер внутри `.tabViewBottomAccessory` (iOS 26 Liquid Glass).
/// Поддерживает горизонтальный свайп влево/вправо для переключения треков с тактильным откликом.
struct MiniPlayerBar: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var theme = ThemeManager.shared

    let onExpand: () -> Void

    @State private var swipeOffset: CGFloat = 0

    private var isInline: Bool {
        placement == .inline
    }

    var body: some View {
        let hasTrack = player.currentTrack != nil
        let isDark = theme.isDark(in: colorScheme)

        HStack(spacing: isInline ? 9 : 10) {
            // Обложка трека 36×36pt (cornerRadius: 8pt) или заглушка в простое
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
            .frame(width: isInline ? 30 : 36, height: isInline ? 30 : 36)

            // Название трека (14pt .semibold) и артист (13pt .regular)
            if let track = player.currentTrack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(track.displayTitle)
                        .font(.system(size: isInline ? 13 : 14, weight: .semibold))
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
                                .font(.system(size: 13, weight: .regular))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .offset(x: swipeOffset)
            } else {
                Text("Не исполняется")
                    .font(.system(size: isInline ? 13 : 14, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            // Кнопки play/pause и forward (20pt .semibold, интервал 18pt)
            HStack(spacing: isInline ? 10 : 18) {
                Button {
                    player.togglePlayPause()
                } label: {
                    ZStack {
                        if player.isBuffering && hasTrack {
                            ProgressView()
                                .scaleEffect(0.8)
                        } else {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: isInline ? 17 : 20, weight: .semibold))
                                .foregroundStyle(hasTrack ? Color.primary : Color.secondary.opacity(0.4))
                                .contentTransition(.symbolEffect(.replace))
                        }
                    }
                    .frame(width: 28, height: 32)
                    .contentShape(Circle())
                }
                .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.86))
                .disabled(!hasTrack)

                if !isInline {
                    Button {
                        player.playNextTrack()
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(hasTrack ? Color.primary : Color.secondary.opacity(0.4))
                            .frame(width: 28, height: 32)
                            .contentShape(Circle())
                    }
                    .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.86))
                    .disabled(!hasTrack)
                }
            }
        }
        .padding(.horizontal, isInline ? 10 : 12)
        .frame(maxWidth: .infinity)
        .frame(height: isInline ? 40 : 52)
        .background {
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay {
                    Capsule()
                        .fill(
                            isDark
                                ? Color(red: 0.10, green: 0.10, blue: 0.12).opacity(0.90)
                                : Color.white.opacity(0.92)
                        )
                }
                .overlay {
                    Capsule()
                        .strokeBorder(
                            isDark
                                ? Color.white.opacity(0.16)
                                : Color.black.opacity(0.08),
                            lineWidth: 0.5
                        )
                }
        }
        .clipShape(Capsule())
        .shadow(color: Color.black.opacity(isDark ? 0.36 : 0.12), radius: 12, y: 4)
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
