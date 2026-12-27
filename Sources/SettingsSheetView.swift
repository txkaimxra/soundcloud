import PhotosUI
import SwiftUI
import UIKit
import WebKit

// MARK: - Варианты иконки приложения Cloud X

enum AppIconOption: String, CaseIterable, Identifiable {
    case classic
    case minimal
    case neon
    case anime
    case chrome
    case amber

    var id: String { rawValue }

    var title: String {
        switch self {
        case .classic: return "Классика"
        case .minimal: return "Минимализм"
        case .neon: return "Неон"
        case .anime: return "Аниме"
        case .chrome: return "Хром"
        case .amber: return "Янтарь"
        }
    }

    var alternateIconName: String? {
        switch self {
        case .classic: return nil
        case .minimal: return "AppIconMinimal"
        case .neon: return "AppIconNeon"
        case .anime: return "AppIconAnime"
        case .chrome: return "AppIconChrome"
        case .amber: return "AppIconAmber"
        }
    }

    var previewAssetName: String {
        switch self {
        case .classic: return "IconPreviewClassic"
        case .minimal: return "IconPreviewMinimal"
        case .neon: return "IconPreviewNeon"
        case .anime: return "IconPreviewAnime"
        case .chrome: return "IconPreviewChrome"
        case .amber: return "IconPreviewAmber"
        }
    }

    static func from(alternateIconName: String?) -> AppIconOption {
        allCases.first { $0.alternateIconName == alternateIconName } ?? .classic
    }
}

// MARK: - Главный экран Настроек по категориям (в стиле iOS Settings / Telegram)

struct SettingsSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var systemScheme

    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var proxy = ProxyURLSessionManager.shared
    @ObservedObject private var theme = ThemeManager.shared
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var cache = OfflineCacheManager.shared
    @ObservedObject private var connect = RemoteConnectManager.shared

    @State private var showWebAuthSheet: Bool = false
    @State private var isAuthenticating: Bool = false
    @State private var showConnectSheet: Bool = false

    var body: some View {
        NavigationStack {
            List {
                // Верхняя карточка профиля или быстрый вход
                Section {
                    if let user = api.currentUser {
                        NavigationLink {
                            AccountSettingsSubView(onSignedIn: { dismiss() })
                        } label: {
                            HStack(spacing: 14) {
                                ArtistAvatarView(
                                    url: user.highResAvatarURL,
                                    name: user.displayName,
                                    size: 54
                                )
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(user.displayName)
                                        .font(.system(size: 18, weight: .bold))
                                        .foregroundStyle(.primary)
                                    HStack(spacing: 6) {
                                        Text(user.subscriptionDisplayTitle)
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(user.isGoPlusSubscriber ? Color.white : theme.accentColor)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 2)
                                            .background(
                                                Capsule().fill(
                                                    user.isGoPlusSubscriber ? theme.accentColor : theme.accentColor.opacity(0.14)
                                                )
                                            )
                                        Text("SoundCloud")
                                            .font(.system(size: 12))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 12) {
                                Image(systemName: "cloud.fill")
                                    .font(.system(size: 24, weight: .semibold))
                                    .foregroundStyle(theme.accentColor)
                                    .frame(width: 44, height: 44)
                                    .background(Circle().fill(theme.accentColor.opacity(0.14)))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Войдите в Cloud X")
                                        .font(.system(size: 17, weight: .bold))
                                    Text("Лайки, плейлисты, лента и Explicit-релизы")
                                        .font(.system(size: 13))
                                        .foregroundStyle(.secondary)
                                }
                            }

                            Button {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                showWebAuthSheet = true
                            } label: {
                                HStack(spacing: 8) {
                                    if isAuthenticating {
                                        ProgressView().tint(.white)
                                    } else {
                                        Image(systemName: "arrow.right.circle.fill")
                                            .font(.system(size: 16, weight: .semibold))
                                    }
                                    Text("Войти через SoundCloud")
                                        .font(.system(size: 15, weight: .semibold))
                                }
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 44)
                                .background(
                                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                                        .fill(theme.accentColor)
                                )
                            }
                            .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.96))
                            .disabled(isAuthenticating || showWebAuthSheet)
                        }
                        .padding(.vertical, 4)
                    }
                }
                .listRowBackground(theme.cardBackground(in: systemScheme))

                // Основные категории
                Section {
                    NavigationLink {
                        if api.isAuthenticated {
                            ProfileEditSettingsSubView()
                        } else {
                            AccountSettingsSubView(onSignedIn: { dismiss() })
                        }
                    } label: {
                        SettingsCategoryRow(
                            icon: "person.crop.circle.fill",
                            color: .blue,
                            title: "Аккаунт",
                            subtitle: api.isAuthenticated
                                ? "Ник, аватарка и профиль"
                                : "Не выполнен вход"
                        )
                    }

                    Button {
                        showConnectSheet = true
                    } label: {
                        HStack {
                            SettingsCategoryRow(
                                icon: "laptopcomputer.and.iphone",
                                color: connect.isControllingRemote ? .green : .indigo,
                                title: "Cloud X Connect",
                                subtitle: connect.isControllingRemote
                                    ? "Активно: \(connect.activeDeviceDisplayName ?? "ПК")"
                                    : "Синхронизация с ПК"
                            )
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .foregroundStyle(.primary)

                    NavigationLink {
                        NetworkSettingsSubView()
                    } label: {
                        SettingsCategoryRow(
                            icon: "network",
                            color: .teal,
                            title: "Сеть и прокси",
                            subtitle: proxy.isEnabled ? "\(proxy.proxyType.title) • Вкл" : "Напрямую"
                        )
                    }
                }
                .listRowBackground(theme.cardBackground(in: systemScheme))

                // Оформление, Звук, Память
                Section {
                    NavigationLink {
                        AppearanceSettingsSubView()
                    } label: {
                        SettingsCategoryRow(
                            icon: "paintbrush.fill",
                            color: .pink,
                            title: "Оформление",
                            subtitle: "\(theme.themeMode.title) • Иконка и акценты"
                        )
                    }

                    NavigationLink {
                        AudioSettingsSubView()
                    } label: {
                        SettingsCategoryRow(
                            icon: "slider.vertical.3",
                            color: .orange,
                            title: "Звук и эквалайзер",
                            subtitle: equalizerSummaryText
                        )
                    }

                    NavigationLink {
                        StorageSettingsSubView()
                    } label: {
                        SettingsCategoryRow(
                            icon: "internaldrive.fill",
                            color: .gray,
                            title: "Память и кэш",
                            subtitle: cache.formattedCacheSize
                        )
                    }
                }
                .listRowBackground(theme.cardBackground(in: systemScheme))

                // О приложении (в самом низу)
                Section {
                    NavigationLink {
                        AboutSettingsSubView()
                    } label: {
                        SettingsCategoryRow(
                            icon: "info.circle.fill",
                            color: theme.accentColor,
                            title: "О приложении",
                            subtitle: "Cloud X \(Bundle.main.cloudXVersionString) (билд \(Bundle.main.cloudXBuildString))"
                        )
                    }
                } footer: {
                    Text("Cloud X \(Bundle.main.cloudXVersionString) • Чистый динамический диапазон без нормализации громкости.")
                        .padding(.top, 4)
                }
                .listRowBackground(theme.cardBackground(in: systemScheme))
            }
            .scrollContentBackground(.hidden)
            .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
            .navigationTitle("Настройки")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Готово") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                cache.recalculateCacheSize()
            }
            .sheet(isPresented: $showWebAuthSheet) {
                SoundCloudAuthSheetView { extractedToken in
                    handleQuickSignIn(extractedToken)
                }
                .preferredColorScheme(theme.themeMode.preferredColorScheme)
                .tint(theme.accentColor)
            }
            .sheet(isPresented: $showConnectSheet) {
                ConnectDevicesSheetView()
                    .preferredColorScheme(theme.themeMode.preferredColorScheme)
                    .tint(theme.accentColor)
            }
        }
    }

    private var equalizerSummaryText: String {
        var parts: [String] = []
        if player.isEQEnabled {
            parts.append(player.selectedEQPreset.title)
        }
        if player.preampGainDB > 0.1 {
            parts.append(String(format: "+%.1f дБ", player.preampGainDB))
        }
        return parts.isEmpty ? theme.qualityPreference.title : parts.joined(separator: " • ")
    }

    private func handleQuickSignIn(_ token: String) {
        guard !isAuthenticating else { return }
        isAuthenticating = true
        Task {
            do {
                try await api.updateOAuthToken(token)
                AppRouter.shared.switchToTab(.stream)
                dismiss()
            } catch {}
            isAuthenticating = false
        }
    }
}

// MARK: - Единая строка категории в стиле iOS Settings

private struct SettingsCategoryRow: View {
    let icon: String
    let color: Color
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 13) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(color.gradient)
                    .frame(width: 30, height: 30)
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Подэкран 1: Аккаунт SoundCloud

private struct AccountSettingsSubView: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var theme = ThemeManager.shared

    let onSignedIn: () -> Void

    @State private var showWebAuthSheet: Bool = false
    @State private var isAuthenticating: Bool = false
    @State private var authStatusMessage: String?
    @State private var authStatusIsError: Bool = false

    var body: some View {
        Form {
            Section {
                if let user = api.currentUser {
                    HStack(spacing: 14) {
                        ArtistAvatarView(
                            url: user.highResAvatarURL,
                            name: user.displayName,
                            size: 56
                        )

                        VStack(alignment: .leading, spacing: 4) {
                            Text(user.displayName)
                                .font(.system(size: 18, weight: .bold))

                            HStack(spacing: 6) {
                                Text("Подписка:")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                                Text(user.subscriptionDisplayTitle)
                                    .font(.system(size: 12, weight: .semibold))
                                    .lineLimit(1)
                                    .fixedSize()
                                    .foregroundStyle(user.isGoPlusSubscriber ? Color.white : theme.accentColor)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(
                                        Capsule().fill(
                                            user.isGoPlusSubscriber ? theme.accentColor : theme.accentColor.opacity(0.14)
                                        )
                                    )
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }

                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    authStatusMessage = nil
                    showWebAuthSheet = true
                } label: {
                    HStack(spacing: 10) {
                        if isAuthenticating {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: "cloud.fill")
                                .font(.system(size: 16, weight: .semibold))
                        }
                        Text(api.isAuthenticated ? "Переподключить SoundCloud" : "Войти через SoundCloud")
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(theme.accentColor)
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5)
                            )
                    )
                }
                .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.96))
                .disabled(isAuthenticating || showWebAuthSheet)
                .listRowInsets(EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14))

                if let authStatusMessage {
                    Text(authStatusMessage)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(authStatusIsError ? Color.red : Color.green)
                }

                if api.isAuthenticated {
                    Button {
                        guard !isAuthenticating else { return }
                        isAuthenticating = true
                        authStatusMessage = "Проверяем сессию…"
                        authStatusIsError = false
                        Task {
                            let res = await api.verifySessionDiagnostic()
                            authStatusMessage = res.message
                            authStatusIsError = res.isError
                            isAuthenticating = false
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.shield")
                            Text("Проверить сессию")
                        }
                    }
                    .disabled(isAuthenticating)

                    Button(role: .destructive) {
                        api.logout()
                        authStatusMessage = "Вы вышли из аккаунта. Токен и cookies очищены."
                        authStatusIsError = false
                    } label: {
                        Text("Выйти из аккаунта")
                    }
                }
            } footer: {
                Text("Авторизация проходит напрямую через страницу SoundCloud. Токен хранится в защищённой связке ключей iOS Keychain.")
            }
            .listRowBackground(theme.cardBackground(in: systemScheme))
        }
        .scrollContentBackground(.hidden)
        .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
        .navigationTitle("Вход и сессия")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showWebAuthSheet) {
            SoundCloudAuthSheetView { extractedToken in
                handleToken(extractedToken)
            }
            .preferredColorScheme(theme.themeMode.preferredColorScheme)
            .tint(theme.accentColor)
        }
    }

    private func handleToken(_ rawToken: String) {
        guard !isAuthenticating else { return }
        isAuthenticating = true
        authStatusMessage = nil
        Task {
            do {
                try await api.updateOAuthToken(rawToken)
                if let user = api.currentUser {
                    authStatusMessage = "Успешный вход: \(user.displayName)"
                    authStatusIsError = false
                }
                AppRouter.shared.switchToTab(.stream)
                onSignedIn()
            } catch {
                authStatusMessage = error.localizedDescription
                authStatusIsError = true
            }
            isAuthenticating = false
        }
    }
}

// MARK: - Подэкран 1Б: Редактирование профиля SoundCloud (ник, имя, аватарка, описание)

private struct ProfileEditSettingsSubView: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var theme = ThemeManager.shared

    @State private var username: String = ""
    @State private var fullName: String = ""
    @State private var bio: String = ""
    @State private var city: String = ""
    @State private var selectedPhotoItem: PhotosPickerItem? = nil
    @State private var pickedAvatarImage: UIImage? = nil
    @State private var pickedAvatarJPEGData: Data? = nil
    @State private var isSaving: Bool = false
    @State private var statusMessage: String? = nil
    @State private var statusIsError: Bool = false
    @State private var showWebProfileSheet: Bool = false

    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    Group {
                        if let pickedAvatarImage {
                            Image(uiImage: pickedAvatarImage)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 68, height: 68)
                                .clipShape(Circle())
                        } else if let user = api.currentUser {
                            ArtistAvatarView(
                                url: user.highResAvatarURL,
                                name: user.displayName,
                                size: 68
                            )
                        } else {
                            Image(systemName: "person.crop.circle.fill")
                                .font(.system(size: 56))
                                .foregroundStyle(theme.accentColor)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text(api.currentUser?.displayName ?? "Профиль SoundCloud")
                            .font(.system(size: 17, weight: .bold))
                        Button {
                            showWebProfileSheet = true
                        } label: {
                            Label("Изменить аватарку", systemImage: "photo.on.rectangle.angled")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(theme.accentColor)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            } footer: {
                Text("Аватарка загружается напрямую через встроенную страницу SoundCloud (после закрытия сразу обновится в Cloud X). Ник, имя, город и описание сохраняются кнопкой ниже.")
            }
            .listRowBackground(theme.cardBackground(in: systemScheme))

            Section("Основные данные") {
                HStack {
                    Text("Ник")
                        .foregroundStyle(.secondary)
                        .frame(width: 92, alignment: .leading)
                    TextField("Username", text: $username)
                        .autocorrectionDisabled()
                }
                HStack {
                    Text("Имя")
                        .foregroundStyle(.secondary)
                        .frame(width: 92, alignment: .leading)
                    TextField("Отображаемое имя", text: $fullName)
                }
                HStack {
                    Text("Город")
                        .foregroundStyle(.secondary)
                        .frame(width: 92, alignment: .leading)
                    TextField("Город", text: $city)
                }
            }
            .listRowBackground(theme.cardBackground(in: systemScheme))

            Section("О себе") {
                TextField("Описание профиля…", text: $bio, axis: .vertical)
                    .lineLimit(3...6)
            }
            .listRowBackground(theme.cardBackground(in: systemScheme))

            Section {
                Button {
                    Task { await saveProfile() }
                } label: {
                    HStack(spacing: 10) {
                        if isSaving {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 16, weight: .semibold))
                        }
                        Text(isSaving ? "Сохраняем…" : "Сохранить на SoundCloud")
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(theme.accentColor)
                    )
                }
                .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.96))
                .disabled(isSaving || username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .listRowInsets(EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14))

                if let statusMessage {
                    Text(statusMessage)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(statusIsError ? Color.red : Color.green)
                }

                Button {
                    showWebProfileSheet = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "safari")
                        Text("Загрузить аватар через сайт SoundCloud")
                    }
                    .font(.system(size: 14, weight: .medium))
                }
            }
            .listRowBackground(theme.cardBackground(in: systemScheme))
        }
        .scrollContentBackground(.hidden)
        .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
        .navigationTitle("Аккаунт")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showWebProfileSheet, onDismiss: {
            Task {
                ArtworkMemoryCache.shared.clear()
                if let fresh = try? await api.fetchCurrentUser() {
                    username = fresh.username
                    fullName = fresh.fullName ?? ""
                    bio = fresh.description ?? ""
                    city = fresh.city ?? ""
                    pickedAvatarImage = nil
                    pickedAvatarJPEGData = nil
                }
            }
        }) {
            SoundCloudWebProfileSheet(profileURLString: api.currentUser?.permalinkURL ?? "https://soundcloud.com/you/profile")
                .preferredColorScheme(theme.themeMode.preferredColorScheme)
                .tint(theme.accentColor)
        }
        .onAppear {
            if let user = api.currentUser {
                username = user.username
                fullName = user.fullName ?? ""
                bio = user.description ?? ""
                city = user.city ?? ""
            }
        }
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            Task {
                if let rawData = try? await newItem.loadTransferable(type: Data.self),
                   let uiImg = UIImage(data: rawData) {
                    let resized = Self.resizeAvatar(uiImg, maxSide: 512)
                    pickedAvatarImage = resized
                    pickedAvatarJPEGData = resized.jpegData(compressionQuality: 0.84)
                }
            }
        }
    }

    private func saveProfile() async {
        guard !isSaving else { return }
        isSaving = true
        statusMessage = nil
        do {
            let hadAvatar = (pickedAvatarJPEGData != nil)
            let result = try await api.updateProfile(
                username: username,
                fullName: fullName,
                description: bio,
                city: city,
                avatarJPEGData: pickedAvatarJPEGData
            )
            let updated = result.user
            username = updated.username
            fullName = updated.fullName ?? ""
            bio = updated.description ?? ""
            city = updated.city ?? ""
            pickedAvatarJPEGData = nil
            if hadAvatar && !result.avatarUpdated {
                statusMessage = "Ник и данные сохранены, но SoundCloud отклонил загрузку фото через API. Нажмите «Загрузить аватар через сайт SoundCloud» ниже."
                statusIsError = true
            } else {
                pickedAvatarImage = nil
                statusMessage = "Профиль обновлён на SoundCloud."
                statusIsError = false
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
        } catch {
            statusMessage = "Ошибка сохранения: \(error.localizedDescription)"
            statusIsError = true
        }
        isSaving = false
    }

    private static func resizeAvatar(_ image: UIImage, maxSide: CGFloat) -> UIImage {
        let size = image.size
        let maxDim = max(size.width, size.height)
        guard maxDim > maxSide else { return image }
        let scale = maxSide / maxDim
        let target = CGSize(width: size.width * scale, height: size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: target)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }
}

private struct SoundCloudWebProfileSheet: View {
    @Environment(\.dismiss) private var dismiss
    let profileURLString: String

    var body: some View {
        NavigationStack {
            SoundCloudProfileWebView(urlString: profileURLString)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Профиль SoundCloud")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Готово") { dismiss() }
                            .fontWeight(.semibold)
                    }
                }
        }
    }
}

private struct SoundCloudProfileWebView: UIViewRepresentable {
    let urlString: String

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = WKWebsiteDataStore.default()
        cfg.defaultWebpagePreferences.preferredContentMode = .desktop
        let wv = WKWebView(frame: .zero, configuration: cfg)
        if let url = URL(string: urlString) {
            wv.load(URLRequest(url: url))
        }
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

// MARK: - Подэкран 2: Сеть и Прокси

private struct NetworkSettingsSubView: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var proxy = ProxyURLSessionManager.shared
    @ObservedObject private var theme = ThemeManager.shared

    @State private var isCheckingPing: Bool = false
    @State private var pingResult: ProxyCheckResult?

    var body: some View {
        Form {
            Section {
                Toggle("Использовать встроенный прокси", isOn: $proxy.isEnabled)

                if proxy.isEnabled {
                    Picker("Протокол", selection: $proxy.proxyType) {
                        ForEach(ProxyProtocolType.allCases) { proto in
                            Text(proto.title).tag(proto)
                        }
                    }
                    .pickerStyle(.segmented)

                    HStack {
                        Text("Сервер")
                            .frame(width: 84, alignment: .leading)
                        TextField("127.0.0.1 или proxy.example.com", text: $proxy.host)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                    }

                    HStack {
                        Text("Порт")
                            .frame(width: 84, alignment: .leading)
                        TextField("1080", text: $proxy.portString)
                            .keyboardType(.numberPad)
                            .monospacedDigit()
                    }

                    HStack {
                        Text("Логин")
                            .frame(width: 84, alignment: .leading)
                        TextField("Необязательно", text: $proxy.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }

                    HStack {
                        Text("Пароль")
                            .frame(width: 84, alignment: .leading)
                        SecureField("Необязательно", text: $proxy.password)
                            .textInputAutocapitalization(.never)
                    }
                }

                Button {
                    runPingCheck()
                } label: {
                    HStack(spacing: 10) {
                        if isCheckingPing {
                            ProgressView()
                        } else {
                            Image(systemName: "network")
                        }
                        Text("Проверить подключение")
                            .fontWeight(.semibold)
                    }
                }
                .disabled(isCheckingPing)

                if let pingResult {
                    HStack(spacing: 8) {
                        Image(systemName: pingResult.success ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(pingResult.success ? Color.green : Color.red)
                        Text(pingResult.message)
                            .font(.system(size: 13, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(pingResult.success ? Color.green : Color.red)
                    }
                }
            } footer: {
                Text("Через встроенный прокси работают окно входа SoundCloud, запросы к API, обложки и потоковое воспроизведение аудио.")
            }
            .listRowBackground(theme.cardBackground(in: systemScheme))
        }
        .scrollContentBackground(.hidden)
        .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
        .navigationTitle("Сеть и прокси")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func runPingCheck() {
        isCheckingPing = true
        pingResult = nil
        Task {
            let result = await proxy.checkPingToSoundCloud()
            pingResult = result
            isCheckingPing = false
        }
    }
}

// MARK: - Подэкран 3: Оформление (Тема, Акценты, Иконки 60x60 в 1 строку, Плеер)

private struct AppearanceSettingsSubView: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var theme = ThemeManager.shared

    @State private var selectedAppIcon: AppIconOption = .classic
    @State private var iconChangeError: String?

    var body: some View {
        Form {
            Section("Иконка приложения") {
                VStack(alignment: .leading, spacing: 8) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(AppIconOption.allCases) { option in
                                let isSelected = selectedAppIcon == option
                                Button {
                                    applyAppIcon(option)
                                } label: {
                                    VStack(spacing: 7) {
                                        ZStack(alignment: .bottomTrailing) {
                                            Image(option.previewAssetName)
                                                .resizable()
                                                .scaledToFill()
                                                .frame(width: 60, height: 60)
                                                .clipShape(RoundedRectangle(cornerRadius: 13.5, style: .continuous))
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 13.5, style: .continuous)
                                                        .strokeBorder(
                                                            isSelected ? theme.accentColor : Color.primary.opacity(0.14),
                                                            lineWidth: isSelected ? 2.5 : 0.6
                                                        )
                                                )
                                                .shadow(
                                                    color: Color.black.opacity(isSelected ? 0.24 : 0.10),
                                                    radius: isSelected ? 8 : 3,
                                                    y: 3
                                                )

                                            if isSelected {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .font(.system(size: 17, weight: .bold))
                                                    .foregroundStyle(.white, theme.accentColor)
                                                    .offset(x: 4, y: 4)
                                            }
                                        }
                                        .frame(width: 64, height: 64)

                                        Text(option.title)
                                            .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                                            .foregroundStyle(isSelected ? theme.accentColor : Color.primary)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.82)
                                    }
                                    .frame(width: 78)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.92))
                            }
                        }
                        .padding(.vertical, 6)
                        .padding(.horizontal, 2)
                    }

                    if let iconChangeError {
                        Text(iconChangeError)
                            .font(.system(size: 12))
                            .foregroundStyle(.red)
                    }
                }
            }
            .listRowBackground(theme.cardBackground(in: systemScheme))

            Section("Тема и акцент") {
                Picker("Тема интерфейса", selection: $theme.themeMode) {
                    ForEach(AppThemeMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Быстрые акценты")
                            .font(.system(size: 15))
                        Spacer()
                        Text(theme.accentHex.uppercased())
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 6) {
                        ForEach(AppAccentColor.allCases) { item in
                            let isSelected = theme.isSwatchSelected(item)
                            Button {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
                                    theme.selectSwatch(item)
                                }
                            } label: {
                                VStack(spacing: 6) {
                                    ZStack {
                                        Circle()
                                            .fill(item.color)
                                            .frame(width: 28, height: 28)
                                            .overlay {
                                                if isSelected {
                                                    Image(systemName: "checkmark")
                                                        .font(.system(size: 12, weight: .bold))
                                                        .foregroundStyle(.white)
                                                }
                                            }

                                        if isSelected {
                                            Circle()
                                                .strokeBorder(item.color.opacity(0.45), lineWidth: 2.2)
                                                .frame(width: 36, height: 36)
                                        }
                                    }
                                    .frame(height: 36)

                                    Text(item.title)
                                        .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                                        .foregroundStyle(isSelected ? item.color : Color.primary)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.75)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.90))
                        }
                    }
                }
                .padding(.vertical, 4)

                ColorPicker("Свой цвет акцента", selection: $theme.customColor, supportsOpacity: false)
            }
            .listRowBackground(theme.cardBackground(in: systemScheme))

            Section("Полноэкранный плеер") {
                Picker("Стиль обложки", selection: $theme.artworkStyle) {
                    ForEach(PlayerArtworkStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }

                Picker("Стиль перемотки", selection: $theme.scrubberStyle) {
                    ForEach(PlayerScrubberStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
            }
            .listRowBackground(theme.cardBackground(in: systemScheme))
        }
        .scrollContentBackground(.hidden)
        .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
        .navigationTitle("Оформление")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            selectedAppIcon = AppIconOption.from(alternateIconName: UIApplication.shared.alternateIconName)
        }
    }

    private func applyAppIcon(_ option: AppIconOption) {
        guard UIApplication.shared.supportsAlternateIcons else {
            iconChangeError = "Смена иконки не поддерживается на этом устройстве."
            return
        }
        iconChangeError = nil
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        UIApplication.shared.setAlternateIconName(option.alternateIconName) { error in
            DispatchQueue.main.async {
                if let error {
                    iconChangeError = "Не удалось сменить иконку: \(error.localizedDescription)"
                } else {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
                        selectedAppIcon = option
                    }
                }
            }
        }
    }
}

// MARK: - Подэкран 4: Звук и Эквалайзер

private struct AudioSettingsSubView: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var theme = ThemeManager.shared
    @ObservedObject private var player = AudioPlayerManager.shared

    @State private var showEqualizerSheet: Bool = false

    var body: some View {
        Form {
            Section {
                Button {
                    showEqualizerSheet = true
                } label: {
                    HStack {
                        Label("Эквалайзер и усиление", systemImage: "slider.vertical.3")
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(equalizerSummaryText)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                }

                Picker("Качество потока", selection: $theme.qualityPreference) {
                    ForEach(AudioQualityPreference.allCases) { pref in
                        Text(pref.title)
                            .lineLimit(1)
                            .tag(pref)
                    }
                }

                Picker("Кроссфейд", selection: $player.crossfadeDuration) {
                    ForEach(CrossfadeDuration.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }

                Picker("Скорость и тон", selection: $player.speedPreset) {
                    ForEach(PlaybackSpeedPreset.allCases) { speed in
                        Text(speed.fullTitle).tag(speed)
                    }
                }
            } footer: {
                Text("Нормализация громкости отключена — музыка воспроизводится с полным динамическим диапазоном.")
            }
            .listRowBackground(theme.cardBackground(in: systemScheme))
        }
        .scrollContentBackground(.hidden)
        .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
        .navigationTitle("Звук и эквалайзер")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showEqualizerSheet) {
            EqualizerSheetView()
                .preferredColorScheme(theme.themeMode.preferredColorScheme)
                .tint(theme.accentColor)
        }
    }

    private var equalizerSummaryText: String {
        var parts: [String] = []
        if player.isEQEnabled {
            parts.append(player.selectedEQPreset.title)
        }
        if player.preampGainDB > 0.1 {
            parts.append(String(format: "+%.1f дБ", player.preampGainDB))
        }
        return parts.isEmpty ? "Выкл" : parts.joined(separator: " • ")
    }
}

// MARK: - Подэкран 5: Память и Кэш

private struct StorageSettingsSubView: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var cache = OfflineCacheManager.shared
    @ObservedObject private var theme = ThemeManager.shared

    @State private var showClearCacheConfirmation: Bool = false

    var body: some View {
        Form {
            Section {
                Toggle("Кэшировать прослушанные треки", isOn: $cache.autoCacheEnabled)

                Picker("Лимит кэша", selection: $cache.cacheSizeLimit) {
                    ForEach(CacheSizeLimit.allCases) { limit in
                        Text(limit.title).tag(limit)
                    }
                }

                NavigationLink {
                    CachedTracksListView()
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Закэшированные треки")
                            Text(TimeFormatter.russianTrackCount(cache.cachedRecords.count))
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(cache.formattedCacheSize)
                            .font(.system(size: 15, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }

                Button(role: .destructive) {
                    showClearCacheConfirmation = true
                } label: {
                    Label("Очистить офлайн-кэш", systemImage: "trash")
                }
                .disabled(cache.totalCacheBytes == 0 && cache.cachedRecords.isEmpty)
            }
            .listRowBackground(theme.cardBackground(in: systemScheme))
        }
        .scrollContentBackground(.hidden)
        .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
        .navigationTitle("Память и кэш")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            cache.recalculateCacheSize()
        }
        .confirmationDialog(
            "Очистить весь офлайн-кэш?",
            isPresented: $showClearCacheConfirmation,
            titleVisibility: .visible
        ) {
            Button("Удалить все скачанные треки", role: .destructive) {
                cache.clearAllCache()
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Скачанные и автокэшированные треки будут удалены с устройства. Ваши лайки и плейлисты в SoundCloud сохранятся.")
        }
    }
}

// MARK: - Список закэшированных треков с удалением свайпом

struct CachedTracksListView: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var cache = OfflineCacheManager.shared
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var theme = ThemeManager.shared

    var body: some View {
        let records = cache.sortedCachedRecords

        List {
            if records.isEmpty {
                ContentUnavailableView(
                    "Кэш пуст",
                    systemImage: "arrow.down.circle",
                    description: Text("Прослушанные и скачанные треки появятся здесь для быстрого офлайн-доступа.")
                )
                .listRowSeparator(.hidden)
            } else {
                Section {
                    ForEach(records) { record in
                        Button {
                            player.playTrack(record.track, in: records.map(\.track))
                        } label: {
                            HStack(spacing: 12) {
                                ArtworkImageView(
                                    url: record.track.highResArtworkURL,
                                    trackId: record.track.id,
                                    cornerRadius: 8
                                )
                                .frame(width: 46, height: 46)

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(record.track.displayTitle)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)

                                    HStack(spacing: 6) {
                                        Text(record.track.artistName)
                                            .font(.system(size: 12))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)

                                        if !record.isAutoCached {
                                            Image(systemName: "arrow.down.circle.fill")
                                                .font(.system(size: 11))
                                                .foregroundStyle(theme.accentColor)
                                        }
                                    }
                                }

                                Spacer()

                                Text(ByteCountFormatter.string(fromByteCount: record.fileSizeBytes, countStyle: .file))
                                    .font(.system(size: 12, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                cache.removeCachedTrack(record.id)
                            } label: {
                                Label("Удалить", systemImage: "trash")
                            }
                        }
                    }
                } header: {
                    Text("Всего: \(cache.formattedCacheSize)")
                }
                .listRowBackground(theme.cardBackground(in: systemScheme))
            }
        }
        .scrollContentBackground(.hidden)
        .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
        .navigationTitle("Закэшированные треки")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Вспомогательная плитка метрики прослушивания

private struct StatMetricTile: View {
    let title: String
    let value: String
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 16, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(accent.opacity(0.09))
        )
    }
}

// MARK: - Подэкран 6: О приложении

private struct AboutSettingsSubView: View {
    @Environment(\.colorScheme) private var systemScheme
    @ObservedObject private var theme = ThemeManager.shared
    private let githubURL = URL(string: "https://github.com/txkaimxra/soundcloud")!

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image("IconPreviewClassic")
                        .resizable()
                        .scaledToFill()
                        .frame(width: 60, height: 60)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.6)
                        )

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Cloud X")
                            .font(.system(size: 20, weight: .bold))
                        Text("Кастомный клиент SoundCloud для iOS и Windows")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)

                Text("Минималистичный плеер в стиле Apple Music с чистым динамическим диапазоном (6-полосный EQ, Preamp +12 дБ, Pitch), синхронизированными текстами песен, офлайн-кэшем и Cloud X Connect.")
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 2)
            }
            .listRowBackground(theme.cardBackground(in: systemScheme))

            Section("Сведения о сборке") {
                HStack {
                    Text("Версия")
                    Spacer()
                    Text(Bundle.main.cloudXVersionString)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                HStack {
                    Text("Номер билда")
                    Spacer()
                    Text("#\(Bundle.main.cloudXBuildString)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                HStack {
                    Text("Дата выпуска")
                    Spacer()
                    Text("27 декабря 2026")
                        .foregroundStyle(.secondary)
                }
            }
            .listRowBackground(theme.cardBackground(in: systemScheme))

            Section("Исходный код") {
                Link(destination: githubURL) {
                    HStack {
                        Label("GitHub — txkaimxra/soundcloud", systemImage: "chevron.left.forwardslash.chevron.right")
                            .foregroundStyle(theme.accentColor)
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .listRowBackground(theme.cardBackground(in: systemScheme))
        }
        .scrollContentBackground(.hidden)
        .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
        .navigationTitle("О приложении")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private extension Bundle {
    var cloudXVersionString: String {
        (infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.1.2"
    }

    var cloudXBuildString: String {
        (infoDictionary?["CFBundleVersion"] as? String) ?? "31"
    }
}
