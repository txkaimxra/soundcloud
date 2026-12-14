import SwiftUI

struct SettingsSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var systemScheme

    @ObservedObject private var api = SoundCloudAPI.shared
    @ObservedObject private var proxy = ProxyURLSessionManager.shared
    @ObservedObject private var theme = ThemeManager.shared
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var cache = OfflineCacheManager.shared

    @State private var tokenInput: String = ""
    @State private var isSavingToken: Bool = false
    @State private var tokenStatusMessage: String?
    @State private var tokenStatusIsError: Bool = false
    @State private var showTokenHelp: Bool = false

    @State private var isCheckingPing: Bool = false
    @State private var pingResult: ProxyCheckResult?

    @State private var showClearCacheConfirmation: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                accountSection
                networkAndProxySection
                appearanceSection
                audioAndStorageSection
            }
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
                tokenInput = api.oauthToken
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
                Text("Скачанные треки и обложки будут удалены с устройства. Ваши лайки и плейлисты в SoundCloud сохранятся.")
            }
        }
    }

    // MARK: - 1. Аккаунт SoundCloud

    private var accountSection: some View {
        Section {
            if let user = api.currentUser {
                HStack(spacing: 14) {
                    ArtworkImageView(
                        url: user.highResAvatarURL,
                        cornerRadius: 26,
                        placeholderIcon: "person.fill"
                    )
                    .frame(width: 52, height: 52)
                    .clipShape(Circle())

                    VStack(alignment: .leading, spacing: 4) {
                        Text(user.displayName)
                            .font(.system(size: 17, weight: .bold))

                        HStack(spacing: 6) {
                            Text("Подписка:")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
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
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("OAuth-токен (`oauth_token`)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)

                SecureField("Например: 2-294810-123456789-abcdef...", text: $tokenInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(size: 14, design: .monospaced))
            }

            Button {
                saveTokenAction()
            } label: {
                HStack {
                    if isSavingToken {
                        ProgressView()
                            .padding(.trailing, 6)
                    }
                    Text(api.isAuthenticated ? "Обновить токен и синхронизировать" : "Войти по токену")
                        .fontWeight(.semibold)
                }
            }
            .disabled(isSavingToken || tokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            DisclosureGroup("Как получить oauth_token?", isExpanded: $showTokenHelp) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("1. Откройте soundcloud.com в браузере на компьютере и войдите в свой аккаунт.")
                    Text("2. Нажмите F12 (DevTools) → вкладка «Application» (или «Хранилище») → «Cookies» → `https://soundcloud.com`.")
                    Text("3. Скопируйте значение cookie с именем `oauth_token` (строка вида `2-xxxxxx-...`) и вставьте в поле выше.")
                }
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .padding(.vertical, 4)
            }

            if let tokenStatusMessage {
                Text(tokenStatusMessage)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(tokenStatusIsError ? Color.red : Color.green)
            }

            if api.isAuthenticated {
                Button(role: .destructive) {
                    api.logout()
                    tokenInput = ""
                    tokenStatusMessage = "Вы вышли из аккаунта SoundCloud."
                    tokenStatusIsError = false
                } label: {
                    Text("Выйти из аккаунта")
                }
            }
        } header: {
            Text("Аккаунт SoundCloud")
        } footer: {
            Text("Актуальный client_id обновляется автоматически из бандлов SoundCloud. Токен хранится локально в защищённой связке ключей iOS Keychain.")
        }
    }

    // MARK: - 2. Сеть и Прокси (SOCKS5 / HTTP)

    private var networkAndProxySection: some View {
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
        } header: {
            Text("Сеть и Прокси")
        } footer: {
            Text("Через встроенный прокси работают как запросы к API и загрузка обложек, так и потоковое воспроизведение аудио (через AVAssetResourceLoaderDelegate).")
        }
    }

    // MARK: - 3. Оформление (Тема + Акцентный цвет)

    private var appearanceSection: some View {
        Section("Оформление") {
            Picker("Тема интерфейса", selection: $theme.themeMode) {
                ForEach(AppThemeMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Акцентный цвет")
                    .font(.system(size: 15))

                HStack(spacing: 10) {
                    ForEach(AppAccentColor.allCases) { item in
                        let isSelected = (theme.accentChoice == item)
                        Button {
                            UISelectionFeedbackGenerator().selectionChanged()
                            theme.accentChoice = item
                        } label: {
                            HStack(spacing: 7) {
                                Circle()
                                    .fill(item.color)
                                    .frame(width: 16, height: 16)
                                Text(item.title)
                                    .font(.system(size: 13, weight: isSelected ? .bold : .medium))
                                    .foregroundStyle(isSelected ? item.color : Color.primary)
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 36)
                            .frame(maxWidth: .infinity)
                            .background(
                                Capsule()
                                    .fill(isSelected ? item.color.opacity(0.15) : Color.secondary.opacity(0.12))
                                    .overlay(
                                        Capsule().strokeBorder(isSelected ? item.color : Color.clear, lineWidth: 1)
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - 4. Звук и Память

    private var audioAndStorageSection: some View {
        Section("Звук и Память") {
            Picker("Качество потока", selection: $theme.qualityPreference) {
                ForEach(AudioQualityPreference.allCases) { pref in
                    Text(pref.title).tag(pref)
                }
            }

            Picker("Скорость и тон", selection: $player.speedPreset) {
                ForEach(PlaybackSpeedPreset.allCases) { speed in
                    Text(speed.fullTitle).tag(speed)
                }
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Офлайн-кэш")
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

            Button(role: .destructive) {
                showClearCacheConfirmation = true
            } label: {
                Label("Очистить офлайн-кэш", systemImage: "trash")
            }
            .disabled(cache.totalCacheBytes == 0 && cache.cachedRecords.isEmpty)
        }
    }

    // MARK: - Действия

    private func saveTokenAction() {
        isSavingToken = true
        tokenStatusMessage = nil
        Task {
            do {
                try await api.updateOAuthToken(tokenInput)
                if let user = api.currentUser {
                    tokenStatusMessage = "Успешный вход: \(user.displayName) (\(user.subscriptionDisplayTitle))"
                    tokenStatusIsError = false
                }
            } catch {
                tokenStatusMessage = error.localizedDescription
                tokenStatusIsError = true
            }
            isSavingToken = false
        }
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
