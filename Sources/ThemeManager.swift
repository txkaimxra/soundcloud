import SwiftUI
import UIKit

// MARK: - Режимы оформления, акценты и настройки звука

enum AppThemeMode: String, CaseIterable, Identifiable {
    case light = "light"
    case amoled = "amoled"
    case system = "system"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .light: return "Светлая"
        case .amoled: return "AMOLED Чёрная"
        case .system: return "Как в системе"
        }
    }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .light: return .light
        case .amoled: return .dark
        case .system: return nil
        }
    }
}

enum AppAccentColor: String, CaseIterable, Identifiable {
    case iosBlue = "iosBlue"
    case appleRed = "appleRed"
    case scOrange = "scOrange"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .iosBlue: return "Синий"
        case .appleRed: return "Красный"
        case .scOrange: return "Оранжевый"
        }
    }

    var color: Color {
        switch self {
        case .iosBlue: return Color(hex: 0x007AFF)
        case .appleRed: return Color(hex: 0xFA243C)
        case .scOrange: return Color(hex: 0xFF5500)
        }
    }
}

enum AudioQualityPreference: String, CaseIterable, Identifiable {
    case auto = "auto"
    case high256AAC = "high256AAC"
    case economy64Opus = "economy64Opus"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "Авто"
        case .high256AAC: return "Высокое (256 AAC)"
        case .economy64Opus: return "Экономия (64 Opus)"
        }
    }
}

enum PlaybackSpeedPreset: Double, CaseIterable, Identifiable {
    case slowed = 0.8
    case normal = 1.0
    case nightcore = 1.25

    var id: Double { rawValue }

    var shortLabel: String {
        switch self {
        case .slowed: return "0.8x"
        case .normal: return "1.0x"
        case .nightcore: return "1.25x"
        }
    }

    var fullTitle: String {
        switch self {
        case .slowed: return "Slowed (0.8x)"
        case .normal: return "Обычная (1.0x)"
        case .nightcore: return "Nightcore (1.25x)"
        }
    }

    var playerBadge: String? {
        switch self {
        case .slowed: return "0.8x SLOWED"
        case .normal: return nil
        case .nightcore: return "1.25x NIGHTCORE"
        }
    }

    var nextPreset: PlaybackSpeedPreset {
        switch self {
        case .normal: return .nightcore
        case .nightcore: return .slowed
        case .slowed: return .normal
        }
    }
}

// MARK: - Менеджер темы и визуальных токенов

@MainActor
final class ThemeManager: ObservableObject {
    static let shared = ThemeManager()

    @Published var themeMode: AppThemeMode {
        didSet { UserDefaults.standard.set(themeMode.rawValue, forKey: Keys.themeMode) }
    }

    @Published var accentChoice: AppAccentColor {
        didSet { UserDefaults.standard.set(accentChoice.rawValue, forKey: Keys.accentChoice) }
    }

    @Published var qualityPreference: AudioQualityPreference {
        didSet { UserDefaults.standard.set(qualityPreference.rawValue, forKey: Keys.qualityPreference) }
    }

    private enum Keys {
        static let themeMode = "sc.themeMode"
        static let accentChoice = "sc.accentChoice"
        static let qualityPreference = "sc.qualityPreference"
    }

    private init() {
        let rawTheme = UserDefaults.standard.string(forKey: Keys.themeMode) ?? AppThemeMode.light.rawValue
        self.themeMode = AppThemeMode(rawValue: rawTheme) ?? .light

        let rawAccent = UserDefaults.standard.string(forKey: Keys.accentChoice) ?? AppAccentColor.iosBlue.rawValue
        self.accentChoice = AppAccentColor(rawValue: rawAccent) ?? .iosBlue

        let rawQuality = UserDefaults.standard.string(forKey: Keys.qualityPreference) ?? AudioQualityPreference.auto.rawValue
        self.qualityPreference = AudioQualityPreference(rawValue: rawQuality) ?? .auto
    }

    var accentColor: Color {
        accentChoice.color
    }

    func isDark(in systemScheme: ColorScheme) -> Bool {
        switch themeMode {
        case .light: return false
        case .amoled: return true
        case .system: return systemScheme == .dark
        }
    }

    func backgroundColor(in systemScheme: ColorScheme) -> Color {
        isDark(in: systemScheme) ? Color(hex: 0x000000) : Color(hex: 0xFFFFFF)
    }

    func cardBackground(in systemScheme: ColorScheme) -> Color {
        isDark(in: systemScheme) ? Color(hex: 0x121212) : Color(hex: 0xF2F2F7)
    }

    func elevatedBackground(in systemScheme: ColorScheme) -> Color {
        isDark(in: systemScheme) ? Color(hex: 0x1C1C1E) : Color(hex: 0xFFFFFF)
    }
}

// MARK: - Расширения Color и нативные пружинные стили Apple Music (iOS 26 Liquid Glass)

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

/// Единый пружинный стиль нажатия Apple Music с лёгким стеклянным бликом и тактильным хаптиком.
struct AppleMusicButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.94
    var hapticStyle: UIImpactFeedbackGenerator.FeedbackStyle = .light

    func makeBody(configuration: Configuration) -> some View {
        AppleMusicInteractiveBody(
            configuration: configuration,
            pressedScale: pressedScale,
            hapticStyle: hapticStyle
        )
    }
}

private struct AppleMusicInteractiveBody: View {
    let configuration: ButtonStyle.Configuration
    let pressedScale: CGFloat
    let hapticStyle: UIImpactFeedbackGenerator.FeedbackStyle

    var body: some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1.0)
            .brightness(configuration.isPressed ? 0.08 : 0.0)
            .animation(.spring(response: 0.28, dampingFraction: 0.68), value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, isPressed in
                if isPressed {
                    UIImpactFeedbackGenerator(style: hapticStyle).impactOccurred()
                }
            }
    }
}

extension View {
    /// Применяет нативный iOS 26 Liquid Glass эффект с интерактивным откликом.
    func interactiveGlassCapsule(tint: Color? = nil) -> some View {
        Group {
            if let tint {
                self.glassEffect(.regular.tint(tint).interactive(), in: Capsule())
            } else {
                self.glassEffect(.regular.interactive(), in: Capsule())
            }
        }
    }

    func interactiveGlassCircle(tint: Color? = nil) -> some View {
        Group {
            if let tint {
                self.glassEffect(.regular.tint(tint).interactive(), in: Circle())
            } else {
                self.glassEffect(.regular.interactive(), in: Circle())
            }
        }
    }

    func interactiveGlassRect(cornerRadius: CGFloat = 18, tint: Color? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return Group {
            if let tint {
                self.glassEffect(.regular.tint(tint).interactive(), in: shape)
            } else {
                self.glassEffect(.regular.interactive(), in: shape)
            }
        }
    }
}
