import SwiftUI

@main
struct SCMusicApp: App {
    @ObservedObject private var theme = ThemeManager.shared

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .tint(theme.accentColor)
                .preferredColorScheme(theme.themeMode.preferredColorScheme)
        }
    }
}
