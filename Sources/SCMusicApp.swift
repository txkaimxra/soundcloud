import SwiftUI

@main
struct SCMusicApp: App {
    @ObservedObject private var theme = ThemeManager.shared

    init() {
        if DemoScreenshotSeeder.activeScene != nil {
            DemoScreenshotSeeder.seedAll()
        }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                switch DemoScreenshotSeeder.activeScene {
                case .player:
                    FullPlayerView(
                        initialCenterMode: .artwork,
                        onDismiss: {}
                    )
                case .lyrics:
                    FullPlayerView(
                        initialCenterMode: .lyricsAndComments,
                        initialDemoLyrics: DemoScreenshotSeeder.demoLyrics,
                        onDismiss: {}
                    )
                case .settings:
                    SettingsSheetView()
                case .equalizer:
                    EqualizerSheetView()
                default:
                    MainTabView()
                }
            }
            .tint(theme.accentColor)
            .preferredColorScheme(theme.themeMode.preferredColorScheme)
        }
    }
}
