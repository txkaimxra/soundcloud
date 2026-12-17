import SwiftUI
import UIKit

// MARK: - Режимы оформления, акценты и настройки звука

enum AppThemeMode: String, CaseIterable, Identifiable {
    case light = "light"
    case gray = "gray"
    case dark = "dark"
    case amoled = "amoled"
    case system = "system"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .light: return "Светлая"
        case .gray: return "Серая"
        case .dark: return "Тёмная"
        case .amoled: return "AMOLED Чёрная"
        case .system: return "Как в системе"
        }
    }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .light: return .light
        case .gray, .dark, .amoled: return .dark
        case .system: return nil
        }
    }
}

enum AppAccentColor: String, CaseIterable, Identifiable {
    case scOrange = "scOrange"
    case iosBlue = "iosBlue"
    case appleRed = "appleRed"
    case purple = "purple"
    case emerald = "emerald"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .scOrange: return "Оранжевый"
        case .iosBlue: return "Синий"
        case .appleRed: return "Красный"
        case .purple: return "Фиолетовый"
        case .emerald: return "Изумрудный"
        }
    }

    var hexString: String {
        switch self {
        case .scOrange: return "#FF5500"
        case .iosBlue: return "#007AFF"
        case .appleRed: return "#FA243C"
        case .purple: return "#AF52DE"
        case .emerald: return "#10B981"
        }
    }

    var color: Color {
        Color(hexString: hexString) ?? Color(hex: 0x007AFF)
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
        case .nightcore: return "Sped Up (1.25x)"
        }
    }

    var playerBadge: String? {
        switch self {
        case .slowed: return "0.8x"
        case .normal: return nil
        case .nightcore: return "1.25x"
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

enum CrossfadeDuration: Double, CaseIterable, Identifiable {
    case off = 0
    case two = 2
    case four = 4
    case six = 6

    var id: Double { rawValue }

    var title: String {
        switch self {
        case .off: return "Выкл"
        case .two: return "2 сек"
        case .four: return "4 сек"
        case .six: return "6 сек"
        }
    }
}

enum CacheSizeLimit: Int64, CaseIterable, Identifiable {
    case gb1 = 1_073_741_824
    case gb3 = 3_221_225_472
    case gb5 = 5_368_709_120
    case unlimited = 0

    var id: Int64 { rawValue }

    var title: String {
        switch self {
        case .gb1: return "1 ГБ"
        case .gb3: return "3 ГБ"
        case .gb5: return "5 ГБ"
        case .unlimited: return "Без лимита"
        }
    }
}

enum PlayerArtworkStyle: String, CaseIterable, Identifiable {
    case card = "card"
    case fullBleed = "fullBleed"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .card: return "Карточка Apple Music"
        case .fullBleed: return "На весь верх (Full-Bleed)"
        }
    }
}

enum PlayerScrubberStyle: String, CaseIterable, Identifiable {
    case appleBar = "appleBar"
    case soundcloudWaveform = "soundcloudWaveform"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .appleBar: return "Полоса Apple Music"
        case .soundcloudWaveform: return "Волна SoundCloud"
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

    /// Храним выбранный акцентный цвет в формате HEX (#RRGGBB) через @AppStorage
    @AppStorage("sc.accentHex") var accentHex: String = "#007AFF" {
        willSet { objectWillChange.send() }
    }

    @AppStorage("sc.player.artworkStyle") var artworkStyleRaw: String = PlayerArtworkStyle.card.rawValue {
        willSet { objectWillChange.send() }
    }

    @AppStorage("sc.player.scrubberStyle") var scrubberStyleRaw: String = PlayerScrubberStyle.appleBar.rawValue {
        willSet { objectWillChange.send() }
    }

    var artworkStyle: PlayerArtworkStyle {
        get { PlayerArtworkStyle(rawValue: artworkStyleRaw) ?? .card }
        set { artworkStyleRaw = newValue.rawValue }
    }

    var scrubberStyle: PlayerScrubberStyle {
        get { PlayerScrubberStyle(rawValue: scrubberStyleRaw) ?? .appleBar }
        set { scrubberStyleRaw = newValue.rawValue }
    }

    @Published var qualityPreference: AudioQualityPreference {
        didSet { UserDefaults.standard.set(qualityPreference.rawValue, forKey: Keys.qualityPreference) }
    }

    private enum Keys {
        static let themeMode = "sc.themeMode"
        static let legacyAccentChoice = "sc.accentChoice"
        static let qualityPreference = "sc.qualityPreference"
    }

    private init() {
        let rawTheme = UserDefaults.standard.string(forKey: Keys.themeMode) ?? AppThemeMode.light.rawValue
        self.themeMode = AppThemeMode(rawValue: rawTheme) ?? .light

        // Миграция со старого ключа accentChoice, если hex ещё не был сохранён
        if UserDefaults.standard.string(forKey: "sc.accentHex") == nil,
           let legacy = UserDefaults.standard.string(forKey: Keys.legacyAccentChoice),
           let mapped = AppAccentColor(rawValue: legacy) {
            self.accentHex = mapped.hexString
        }

        let rawQuality = UserDefaults.standard.string(forKey: Keys.qualityPreference) ?? AudioQualityPreference.auto.rawValue
        self.qualityPreference = AudioQualityPreference(rawValue: rawQuality) ?? .auto
    }

    var accentColor: Color {
        Color(hexString: accentHex) ?? Color(hex: 0x007AFF)
    }

    /// Двусторонний биндинг для нативного ColorPicker в настройках
    var customColor: Color {
        get { accentColor }
        set {
            let newHex = newValue.toHexString()
            if newHex.uppercased() != accentHex.uppercased() {
                accentHex = newHex
            }
        }
    }

    func selectSwatch(_ swatch: AppAccentColor) {
        accentHex = swatch.hexString
    }

    func isSwatchSelected(_ swatch: AppAccentColor) -> Bool {
        accentHex.uppercased() == swatch.hexString.uppercased()
    }

    func isDark(in systemScheme: ColorScheme) -> Bool {
        switch themeMode {
        case .light: return false
        case .gray, .dark, .amoled: return true
        case .system: return systemScheme == .dark
        }
    }

    func backgroundColor(in systemScheme: ColorScheme) -> Color {
        switch themeMode {
        case .light: return Color(hex: 0xFFFFFF)
        case .gray: return Color(hex: 0x1B1B1B)
        case .dark: return Color(hex: 0x141416)
        case .amoled: return Color(hex: 0x000000)
        case .system: return systemScheme == .dark ? Color(hex: 0x000000) : Color(hex: 0xFFFFFF)
        }
    }

    func cardBackground(in systemScheme: ColorScheme) -> Color {
        switch themeMode {
        case .light: return Color(hex: 0xF2F2F7)
        case .gray: return Color(hex: 0x252525)
        case .dark: return Color(hex: 0x1E1E22)
        case .amoled: return Color(hex: 0x121212)
        case .system: return systemScheme == .dark ? Color(hex: 0x121212) : Color(hex: 0xF2F2F7)
        }
    }

    func elevatedBackground(in systemScheme: ColorScheme) -> Color {
        switch themeMode {
        case .light: return Color(hex: 0xFFFFFF)
        case .gray: return Color(hex: 0x2C2C2E)
        case .dark: return Color(hex: 0x26262A)
        case .amoled: return Color(hex: 0x1C1C1E)
        case .system: return systemScheme == .dark ? Color(hex: 0x1C1C1E) : Color(hex: 0xFFFFFF)
        }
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

    init?(hexString: String) {
        var cleaned = hexString.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if cleaned.hasPrefix("#") {
            cleaned.removeFirst()
        }
        guard cleaned.count == 6, let value = UInt32(cleaned, radix: 16) else {
            return nil
        }
        self.init(hex: value)
    }

    func toHexString() -> String {
        let ui = UIColor(self)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        if ui.getRed(&r, green: &g, blue: &b, alpha: &a) {
            let ri = Int(round(min(1, max(0, r)) * 255))
            let gi = Int(round(min(1, max(0, g)) * 255))
            let bi = Int(round(min(1, max(0, b)) * 255))
            return String(format: "#%02X%02X%02X", ri, gi, bi)
        }
        if let cg = ui.cgColor.converted(to: CGColorSpaceCreateDeviceRGB(), intent: .defaultIntent, options: nil),
           let comps = cg.components, comps.count >= 3 {
            let ri = Int(round(min(1, max(0, comps[0])) * 255))
            let gi = Int(round(min(1, max(0, comps[1])) * 255))
            let bi = Int(round(min(1, max(0, comps[2])) * 255))
            return String(format: "#%02X%02X%02X", ri, gi, bi)
        }
        return "#007AFF"
    }
}

/// Единый пружинный стиль нажатия Apple Music с лёгким стеклянным бликом и тактильным хаптиком.
struct AppleMusicButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.94
    var hapticStyle: UIImpactFeedbackGenerator.FeedbackStyle = .light
    var response: Double = 0.28
    var dampingFraction: Double = 0.68

    func makeBody(configuration: Configuration) -> some View {
        AppleMusicInteractiveBody(
            configuration: configuration,
            pressedScale: pressedScale,
            hapticStyle: hapticStyle,
            response: response,
            dampingFraction: dampingFraction
        )
    }
}

private struct AppleMusicInteractiveBody: View {
    let configuration: ButtonStyle.Configuration
    let pressedScale: CGFloat
    let hapticStyle: UIImpactFeedbackGenerator.FeedbackStyle
    let response: Double
    let dampingFraction: Double

    var body: some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1.0)
            .brightness(configuration.isPressed ? 0.08 : 0.0)
            .animation(.spring(response: response, dampingFraction: dampingFraction), value: configuration.isPressed)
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
