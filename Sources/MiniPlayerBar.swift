import SwiftUI
import UIKit

/// Прозрачное содержимое нативного `.tabViewBottomAccessory` (Apple Music iOS 26).
/// Не добавляет собственных фонов или `.glassEffect` — стеклянную капсулу и сворачивание
/// между двумя круглыми кнопками при скролле вниз рисует сама iOS 26.
struct MiniPlayerBar: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var connect = RemoteConnectManager.shared

    let onExpand: () -> Void

    @State private var swipeOffset: CGFloat = 0

    var body: some View {
        let hasTrack = player.currentTrack != nil
        let isInline = (placement == .inline)
        let coverSize: CGFloat = isInline ? 28 : 34
        let coverRadius: CGFloat = isInline ? 6 : 7

        HStack(spacing: isInline ? 8 : 10) {
            // Обложка трека
            Group {
                if let track = player.currentTrack {
                    ArtworkImageView(
                        url: track.highResArtworkURL,
                        trackId: track.id,
                        cornerRadius: coverRadius
                    )
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: coverRadius, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                        Image(systemName: "music.note")
                            .font(.system(size: isInline ? 12 : 14, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: coverSize, height: coverSize)

            // Название трека и артист
            if let track = player.currentTrack {
                VStack(alignment: .leading, spacing: isInline ? 0 : 1) {
                    Text(track.displayTitle)
                        .font(.system(size: isInline ? 13 : 14, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if let error = player.playbackError {
                        Text(error)
                            .font(.system(size: isInline ? 11 : 12, weight: .regular))
                            .foregroundStyle(.red)
                            .lineLimit(1)
                    } else if connect.isControllingRemote, let pcName = connect.activeDeviceDisplayName {
                        HStack(spacing: 4) {
                            Image(systemName: "desktopcomputer")
                                .font(.system(size: isInline ? 9 : 10, weight: .semibold))
                            Text("\(pcName) • \(track.artistName)")
                                .font(.system(size: isInline ? 11 : 12.5, weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.green)
                    } else {
                        Text(track.artistName)
                            .font(.system(size: isInline ? 11 : 13, weight: .regular))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .offset(x: swipeOffset)
            } else {
                Text("Не исполняется")
                    .font(.system(size: isInline ? 13 : 14, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            // Кнопки управления (в свёрнутом inline-режиме между двумя кружками — только Play/Pause, как в Apple Music)
            HStack(spacing: isInline ? 8 : 16) {
                Button {
                    player.togglePlayPause()
                } label: {
                    ZStack {
                        if player.isBuffering && hasTrack {
                            ProgressView()
                                .scaleEffect(isInline ? 0.70 : 0.78)
                        } else {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: isInline ? 17 : 19, weight: .semibold))
                                .foregroundStyle(hasTrack ? Color.primary : Color.secondary.opacity(0.45))
                                .contentTransition(.symbolEffect(.replace))
                        }
                    }
                    .frame(width: isInline ? 26 : 28, height: 32)
                    .contentShape(Circle())
                }
                .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.86))
                .disabled(!hasTrack)

                if !isInline {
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
        }
        .padding(.horizontal, isInline ? 10 : 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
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
