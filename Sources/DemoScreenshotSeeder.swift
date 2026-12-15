import CoreGraphics
import Foundation
import SwiftUI
import UIKit

enum DemoScreenshotScene: String {
    case home
    case stream
    case library
    case search
    case player
    case lyrics
    case settings
    case equalizer
}

/// Наполняет приложение реалистичными русскоязычными демо-данными и обложками ТОЛЬКО при запуске
/// с флагом `--ui-screenshot-scene <scene>` в iOS Simulator на CI для автоматической визуальной проверки всех экранов.
@MainActor
enum DemoScreenshotSeeder {
    static let demoLyrics = CachedLyrics(
        syncedLines: [
            LyricLine(id: 0, time: 12, text: "Огни ночного города плывут по стеклу"),
            LyricLine(id: 1, time: 28, text: "Холодный синтезатор держит ритм на весу"),
            LyricLine(id: 2, time: 46, text: "Stay with me — не отпускай этот звук до утра"),
            LyricLine(id: 3, time: 64, text: "Мы растворяемся в неоновых волнах"),
            LyricLine(id: 4, time: 82, text: "Чистый импульс летит сквозь тишину"),
            LyricLine(id: 5, time: 102, text: "Каждый такт бьётся прямо внутри")
        ],
        plainText: nil,
        source: .lrclib,
        matchedQuery: "kai angel - STAY WITH ME"
    )

    static var activeScene: DemoScreenshotScene? {
        let args = CommandLine.arguments
        guard let idx = args.firstIndex(of: "--ui-screenshot-scene"),
              idx + 1 < args.count else {
            return nil
        }
        return DemoScreenshotScene(rawValue: args[idx + 1].lowercased())
    }

    static var requestedTheme: AppThemeMode? {
        let args = CommandLine.arguments
        guard let idx = args.firstIndex(of: "--ui-theme"),
              idx + 1 < args.count else {
            return nil
        }
        switch args[idx + 1].lowercased() {
        case "dark", "amoled": return .amoled
        case "light": return .light
        default: return .system
        }
    }

    static func seedAll() {
        if let themeOverride = requestedTheme {
            ThemeManager.shared.themeMode = themeOverride
        }

        let user = SCUser(
            id: 1675660964,
            username: "kissmecute",
            fullName: "kissmecute",
            avatarURL: nil,
            followersCount: 128,
            trackCount: 14,
            city: "Москва",
            countryCode: "RU",
            consumerSubscriptions: [SCConsumerSubscription(product: SCSubscriptionProduct(id: "sc-go-plus"))]
        )

        let artist1 = SCUser(id: 101, username: "Hans Zimmer", fullName: "Hans Zimmer", avatarURL: nil, followersCount: 1_840_000, trackCount: 210, city: nil, countryCode: nil, consumerSubscriptions: nil)
        let artist2 = SCUser(id: 102, username: "kai angel", fullName: "kai angel", avatarURL: nil, followersCount: 342_000, trackCount: 48, city: nil, countryCode: nil, consumerSubscriptions: nil)
        let artist3 = SCUser(id: 103, username: "Homixide Gvng", fullName: "Homixide Gang", avatarURL: nil, followersCount: 518_000, trackCount: 64, city: nil, countryCode: nil, consumerSubscriptions: nil)
        let artist4 = SCUser(id: 104, username: "9mice", fullName: "9mice", avatarURL: nil, followersCount: 295_000, trackCount: 39, city: nil, countryCode: nil, consumerSubscriptions: nil)
        let artist5 = SCUser(id: 105, username: "Yves Tumor", fullName: "Yves Tumor", avatarURL: nil, followersCount: 190_000, trackCount: 52, city: nil, countryCode: nil, consumerSubscriptions: nil)

        // Генерируем стильные векторные обложки 600x600 в RAM, чтобы карточки и плеер выглядели реалистично без ожидания сети
        let artURL1 = "https://demo.scmusic.local/art_1-t500x500.jpg"
        let artURL2 = "https://demo.scmusic.local/art_2-t500x500.jpg"
        let artURL3 = "https://demo.scmusic.local/art_3-t500x500.jpg"
        let artURL4 = "https://demo.scmusic.local/art_4-t500x500.jpg"
        let artURL5 = "https://demo.scmusic.local/art_5-t500x500.jpg"

        let img1 = renderDemoCover(top: UIColor(red: 0.16, green: 0.27, blue: 0.42, alpha: 1), bottom: UIColor(red: 0.06, green: 0.10, blue: 0.18, alpha: 1), accent: UIColor(red: 0.48, green: 0.72, blue: 0.96, alpha: 1), title: "INTERSTELLAR", subtitle: "HANS ZIMMER")
        let img2 = renderDemoCover(top: UIColor(red: 0.36, green: 0.12, blue: 0.28, alpha: 1), bottom: UIColor(red: 0.10, green: 0.05, blue: 0.14, alpha: 1), accent: UIColor(red: 0.96, green: 0.32, blue: 0.54, alpha: 1), title: "STAY WITH ME", subtitle: "KAI ANGEL")
        let img3 = renderDemoCover(top: UIColor(red: 0.55, green: 0.14, blue: 0.12, alpha: 1), bottom: UIColor(red: 0.12, green: 0.04, blue: 0.05, alpha: 1), accent: UIColor(red: 1.0, green: 0.38, blue: 0.18, alpha: 1), title: "DEATHLOK", subtitle: "HOMIXIDE GVNG")
        let img4 = renderDemoCover(top: UIColor(red: 0.12, green: 0.34, blue: 0.36, alpha: 1), bottom: UIColor(red: 0.04, green: 0.11, blue: 0.14, alpha: 1), accent: UIColor(red: 0.24, green: 0.86, blue: 0.76, alpha: 1), title: "RIOT MUZIK", subtitle: "9MICE")
        let img5 = renderDemoCover(top: UIColor(red: 0.28, green: 0.18, blue: 0.52, alpha: 1), bottom: UIColor(red: 0.08, green: 0.06, blue: 0.18, alpha: 1), accent: UIColor(red: 0.68, green: 0.44, blue: 1.0, alpha: 1), title: "ECHOLALIA", subtitle: "YVES TUMOR")

        for (raw, img) in [(artURL1, img1), (artURL2, img2), (artURL3, img3), (artURL4, img4), (artURL5, img5)] {
            if let u = URL(string: raw) {
                ArtworkMemoryCache.shared.insert(img, for: u)
            }
        }

        let t1 = SCTrack(id: 5001, title: "No Time for Caution", duration: 246_000, fullDuration: 246_000, artworkURL: artURL1, description: "Original Motion Picture Soundtrack", genre: "Soundtrack", createdAt: "2026-12-10T18:00:00Z", playbackCount: 4_200_000, likesCount: 192_000, permalinkURL: "https://soundcloud.com/hanszimmer/no-time-for-caution", waveformURL: nil, streamable: true, policy: "ALLOW", trackAuthorization: nil, user: artist1, media: SCMedia(transcodings: []))
        let t2 = SCTrack(id: 5002, title: "STAY WITH ME", duration: 158_000, fullDuration: 158_000, artworkURL: artURL2, description: nil, genre: "Electronic", createdAt: "2026-12-13T21:15:00Z", playbackCount: 840_000, likesCount: 49_000, permalinkURL: "https://soundcloud.com/kaiangel/stay-with-me", waveformURL: nil, streamable: true, policy: "ALLOW", trackAuthorization: nil, user: artist2, media: SCMedia(transcodings: []))
        let t3 = SCTrack(id: 5003, title: "DeathLOK", duration: 138_000, fullDuration: 138_000, artworkURL: artURL3, description: nil, genre: "Hip-Hop & Rap", createdAt: "2026-12-12T15:30:00Z", playbackCount: 1_120_000, likesCount: 64_000, permalinkURL: "https://soundcloud.com/homixidegvng/deathlok", waveformURL: nil, streamable: true, policy: "ALLOW", trackAuthorization: nil, user: artist3, media: SCMedia(transcodings: []))
        let t4 = SCTrack(id: 5004, title: "RIOT MUZIK", duration: 144_000, fullDuration: 144_000, artworkURL: artURL4, description: nil, genre: "Hyperpop", createdAt: "2026-12-14T11:00:00Z", playbackCount: 620_000, likesCount: 38_000, permalinkURL: "https://soundcloud.com/9mice/riot-muzik", waveformURL: nil, streamable: true, policy: "ALLOW", trackAuthorization: nil, user: artist4, media: SCMedia(transcodings: []))
        let t5 = SCTrack(id: 5005, title: "Echolalia", duration: 184_000, fullDuration: 184_000, artworkURL: artURL5, description: nil, genre: "Alternative", createdAt: "2026-12-11T09:40:00Z", playbackCount: 510_000, likesCount: 29_000, permalinkURL: "https://soundcloud.com/yvestumor/echolalia", waveformURL: nil, streamable: true, policy: "ALLOW", trackAuthorization: nil, user: artist5, media: SCMedia(transcodings: []))

        let tracks = [t1, t2, t3, t4, t5]

        let playlists = [
            SCPlaylist(id: 701, title: "Ночной драйв", description: nil, artworkURL: artURL2, trackCount: 24, duration: 4_200_000, isAlbum: false, createdAt: "2026-12-12T12:00:00Z", user: user, tracks: tracks),
            SCPlaylist(id: 702, title: "Phonk & Opium 2026", description: nil, artworkURL: artURL3, trackCount: 18, duration: 3_100_000, isAlbum: false, createdAt: "2026-12-10T12:00:00Z", user: user, tracks: tracks),
            SCPlaylist(id: 703, title: "Кинематограф", description: nil, artworkURL: artURL1, trackCount: 15, duration: 3_800_000, isAlbum: true, createdAt: "2026-12-08T12:00:00Z", user: artist1, tracks: tracks),
            SCPlaylist(id: 704, title: "Электроника и Инди", description: nil, artworkURL: artURL5, trackCount: 31, duration: 5_400_000, isAlbum: false, createdAt: "2026-12-05T12:00:00Z", user: user, tracks: tracks)
        ]

        let streamItems = [
            SCStreamItem(id: "s1", type: "track", createdAt: Date().addingTimeInterval(-3600 * 3), actor: artist2, track: t2, playlist: nil),
            SCStreamItem(id: "s2", type: "track-repost", createdAt: Date().addingTimeInterval(-3600 * 7), actor: artist4, track: t4, playlist: nil),
            SCStreamItem(id: "s3", type: "track", createdAt: Date().addingTimeInterval(-3600 * 16), actor: artist3, track: t3, playlist: nil),
            SCStreamItem(id: "s4", type: "playlist", createdAt: Date().addingTimeInterval(-3600 * 26), actor: artist5, track: nil, playlist: playlists[3])
        ]

        SoundCloudAPI.shared.applyDemoScreenshotData(
            user: user,
            playlists: playlists,
            likedTracks: tracks,
            followedArtists: [artist1, artist2, artist3, artist4, artist5],
            streamItems: streamItems,
            recommendedTracks: tracks
        )

        // Для экрана караоке («05_lyrics.png») подготавливаем синхронизированный .lrc текст
        let activeTrack = (activeScene == .lyrics) ? t2 : t1
        let activeArt = (activeScene == .lyrics) ? img2 : img1
        let activePalette = ColorExtractor.extractPalette(from: activeArt, cacheKey: activeTrack.highResArtworkURL?.absoluteString)

        AudioPlayerManager.shared.applyDemoScreenshotState(
            tracks: tracks,
            activeTrack: activeTrack,
            artwork: activeArt,
            palette: activePalette
        )

        // Настраиваем выразительный пресет EQ для скриншота эквалайзера
        if activeScene == .equalizer || activeScene == .settings {
            AudioPlayerManager.shared.applyEQPreset(.phonkTrap)
            AudioPlayerManager.shared.preampGainDB = 4.5
        }

        let seeded = demoLyrics
        Task {
            await LyricsService.shared.seedDemoLyrics(seeded, forTrackID: t2.id)
            await LyricsService.shared.seedDemoLyrics(seeded, forTrackID: t1.id)
        }
    }

    private static func renderDemoCover(top: UIColor, bottom: UIColor, accent: UIColor, title: String, subtitle: String) -> UIImage {
        let size = CGSize(width: 600, height: 600)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            let space = CGColorSpaceCreateDeviceRGB()
            if let grad = CGGradient(
                colorsSpace: space,
                colors: [top.cgColor, bottom.cgColor] as CFArray,
                locations: [0.0, 1.0]
            ) {
                cg.drawLinearGradient(grad, start: .zero, end: CGPoint(x: 600, y: 600), options: [])
            }

            // Мягкое декоративное световое пятно
            cg.saveGState()
            cg.setFillColor(accent.withAlphaComponent(0.32).cgColor)
            cg.fillEllipse(in: CGRect(x: 140, y: 90, width: 360, height: 360))
            cg.setFillColor(UIColor.white.withAlphaComponent(0.10).cgColor)
            cg.fillEllipse(in: CGRect(x: -60, y: 320, width: 320, height: 320))
            cg.restoreGState()

            let pStyle = NSMutableParagraphStyle()
            pStyle.alignment = .left

            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 22, weight: .semibold),
                .foregroundColor: UIColor.white.withAlphaComponent(0.75),
                .kern: 2.2,
                .paragraphStyle: pStyle
            ]
            (subtitle as NSString).draw(in: CGRect(x: 44, y: 454, width: 512, height: 32), withAttributes: subAttrs)

            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 44, weight: .heavy),
                .foregroundColor: UIColor.white,
                .kern: -0.6,
                .paragraphStyle: pStyle
            ]
            (title as NSString).draw(in: CGRect(x: 44, y: 486, width: 512, height: 64), withAttributes: titleAttrs)
        }
    }
}
