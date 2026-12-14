import SwiftUI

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
        case .iosBlue: return "Синий iOS"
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
    case highGoPlus = "highGoPlus"
    case standard = "standard"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .highGoPlus: return "Высокое (Go+ 256 кбит/с)"
        case .standard: return "Стандартное (160 кбит/с)"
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

// MARK: - Менеджер темы и визуальных токенов DESIGN_SPEC.md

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

        let rawQuality = UserDefaults.standard.string(forKey: Keys.qualityPreference) ?? AudioQualityPreference.highGoPlus.rawValue
        self.qualityPreference = AudioQualityPreference(rawValue: rawQuality) ?? .highGoPlus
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

    func glassStrokeGradient(in systemScheme: ColorScheme) -> LinearGradient {
        if isDark(in: systemScheme) {
            return LinearGradient(
                colors: [Color.white.opacity(0.34), Color.white.opacity(0.10)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        } else {
            return LinearGradient(
                colors: [Color.white.opacity(0.85), Color.black.opacity(0.10)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }
}

// MARK: - Расширения Color и модификаторы Liquid Glass (iOS 26 Style)

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

struct LiquidGlassCapsuleModifier: ViewModifier {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var theme = ThemeManager.shared
    var useRegularMaterial: Bool = false

    func body(content: Content) -> some View {
        let dark = theme.isDark(in: systemScheme)
        content
            .background {
                ZStack {
                    if useRegularMaterial {
                        Capsule()
                            .fill(.regularMaterial)
                    } else {
                        Capsule()
                            .fill(.ultraThinMaterial)
                    }
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(dark ? 0.08 : 0.42),
                                    Color.clear
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                }
            }
            .overlay {
                Capsule()
                    .strokeBorder(theme.glassStrokeGradient(in: systemScheme), lineWidth: 0.5)
            }
            .shadow(color: Color.black.opacity(dark ? 0.42 : 0.12), radius: 16, x: 0, y: 6)
    }
}

struct LiquidGlassCircleModifier: ViewModifier {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var theme = ThemeManager.shared

    func body(content: Content) -> some View {
        let dark = theme.isDark(in: systemScheme)
        content
            .background {
                ZStack {
                    Circle().fill(.ultraThinMaterial)
                    Circle().fill(
                        LinearGradient(
                            colors: [Color.white.opacity(dark ? 0.09 : 0.45), Color.clear],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                }
            }
            .overlay {
                Circle()
                    .strokeBorder(theme.glassStrokeGradient(in: systemScheme), lineWidth: 0.5)
            }
            .shadow(color: Color.black.opacity(dark ? 0.42 : 0.12), radius: 16, x: 0, y: 6)
    }
}

extension View {
    func liquidGlassCapsule(regular: Bool = false) -> some View {
        modifier(LiquidGlassCapsuleModifier(useRegularMaterial: regular))
    }

    func liquidGlassCircle() -> some View {
        modifier(LiquidGlassCircleModifier())
    }
}
