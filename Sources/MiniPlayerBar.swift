import SwiftUI
import UIKit

/// Цельный полупрозрачный мини-плеер Apple Music iOS 26 (Liquid Glass Capsule, 52pt).
/// Не содержит вложенных прямоугольных подложек; поддерживает горизонтальный свайп для смены трека.
struct MiniPlayerBar: View {
    @ObservedObject private var player = AudioPlayerManager.shared

    let onExpand: () -> Void

    @State private var swipeOffset: CGFloat = 0

    var body: some View {
        let hasTrack = player.currentTrack != nil

        HStack(spacing: 10) {
            // Обложка 34×34pt (cornerRadius: 7pt, .continuous)
            Group {
                if let track = player.currentTrack {
                    ArtworkImageView(
                        url: track.highResArtworkURL,
                        trackId: track.id,
                        cornerRadius: 7
                    )
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                        Image(systemName: "music.note")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 34, height: 34)

            // Название трека (14pt .semibold) и артист (13pt .regular .secondary)
            if let track = player.currentTrack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(track.displayTitle)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if let error = player.playbackError {
                        Text(error)
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(.red)
                            .lineLimit(1)
                    } else {
                        Text(track.artistName)
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .offset(x: swipeOffset)
            } else {
                Text("Не исполняется")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            // Кнопки play/pause и forward (19pt .semibold)
            HStack(spacing: 16) {
                Button {
                    player.togglePlayPause()
                } label: {
                    ZStack {
                        if player.isBuffering && hasTrack {
                            ProgressView()
                                .scaleEffect(0.78)
                        } else {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 19, weight: .semibold))
                                .foregroundStyle(hasTrack ? Color.primary : Color.secondary.opacity(0.45))
                                .contentTransition(.symbolEffect(.replace))
                        }
                    }
                    .frame(width: 28, height: 32)
                    .contentShape(Circle())
                }
                .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.86))
                .disabled(!hasTrack)

                Button {
                    player.playNextTrack()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(hasTrack ? Color.primary : Color.secondary.opacity(0.45))
                        .frame(width: 28, height: 32)
                        .contentShape(Circle())
                }
                .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.86))
                .disabled(!hasTrack)
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .frame(height: 52)
        .modifier(MiniPlayerLiquidGlassModifier())
        .clipShape(Capsule())
        .overlay {
            Capsule()
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
        }
        .shadow(color: Color.black.opacity(0.12), radius: 10, y: 3)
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
                        swipeOffset = max(-34, min(34, dx * 0.35))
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

private struct MiniPlayerLiquidGlassModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            content.background(.ultraThinMaterial, in: Capsule())
        }
    }
}
