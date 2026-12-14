import SwiftUI
import UIKit

/// Генератор карточки 9:16 (1080×1920) для Stories / «Поделиться карточкой» через SwiftUI ImageRenderer.
struct TrackShareCardView: View {
    let track: SCTrack
    let artwork: UIImage?
    let palette: ExtractedPalette

    private let decorativeBars: [CGFloat] = [
        0.28, 0.45, 0.72, 0.52, 0.90, 0.64, 0.85, 0.40, 0.68, 0.96,
        0.74, 0.55, 0.82, 0.48, 0.62, 0.35, 0.78, 0.92, 0.60, 0.42,
        0.70, 0.50, 0.30, 0.46, 0.66
    ]

    var body: some View {
        ZStack {
            // Глубокий размытый фон из обложки и палитры
            LinearGradient(
                colors: [palette.primary, palette.secondary, palette.deep],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            if let artwork {
                Image(uiImage: artwork)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 1080, height: 1920)
                    .blur(radius: 110)
                    .opacity(0.62)
            }

            LinearGradient(
                colors: [
                    Color.black.opacity(0.22),
                    Color.black.opacity(0.38),
                    Color.black.opacity(0.62)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(spacing: 0) {
                Spacer(minLength: 210)

                // Обложка с глубокой тенью и скруглением 44pt
                Group {
                    if let artwork {
                        Image(uiImage: artwork)
                            .resizable()
                            .scaledToFill()
                    } else {
                        ZStack {
                            RoundedRectangle(cornerRadius: 44, style: .continuous)
                                .fill(Color.white.opacity(0.14))
                            Image(systemName: "music.note")
                                .font(.system(size: 180, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.65))
                        }
                    }
                }
                .frame(width: 780, height: 780)
                .clipShape(RoundedRectangle(cornerRadius: 44, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 44, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 2)
                }
                .shadow(color: palette.primary.opacity(0.55), radius: 64, x: 0, y: 30)
                .shadow(color: Color.black.opacity(0.50), radius: 48, x: 0, y: 26)

                Spacer(minLength: 76)

                // Название и артист
                VStack(spacing: 18) {
                    Text(track.displayTitle)
                        .font(.system(size: 56, weight: .bold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)

                    Text(track.artistName)
                        .font(.system(size: 38, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.76))
                        .lineLimit(1)
                }
                .padding(.horizontal, 96)

                Spacer(minLength: 64)

                // Декоративная волна
                HStack(spacing: 12) {
                    ForEach(0..<decorativeBars.count, id: \.self) { idx in
                        Capsule()
                            .fill(idx < 14 ? Color.white : Color.white.opacity(0.32))
                            .frame(width: 14, height: 84 * decorativeBars[idx])
                    }
                }
                .frame(height: 90)

                Spacer(minLength: 140)

                // Подпись приложения снизу
                HStack(spacing: 14) {
                    Image(systemName: "waveform")
                        .font(.system(size: 30, weight: .bold))
                    Text("SoundCloud+")
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                }
                .foregroundStyle(Color.white.opacity(0.86))
                .padding(.horizontal, 36)
                .padding(.vertical, 18)
                .background(Capsule().fill(Color.white.opacity(0.14)))
                .padding(.bottom, 120)
            }
        }
        .frame(width: 1080, height: 1920)
        .clipped()
    }
}

@MainActor
enum ShareCardRenderer {
    static func renderCard(
        track: SCTrack,
        artwork: UIImage?,
        palette: ExtractedPalette
    ) -> UIImage? {
        let view = TrackShareCardView(track: track, artwork: artwork, palette: palette)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1.0
        renderer.proposedSize = ProposedViewSize(width: 1080, height: 1920)
        return renderer.uiImage
    }
}

struct ShareSheetItem: Identifiable {
    let id = UUID()
    let items: [Any]
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
