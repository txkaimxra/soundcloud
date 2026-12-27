import SwiftUI
import UIKit

/// Шторка выбора устройства воспроизведения в стиле Spotify Connect + Apple Music iOS 26 (Liquid Glass)
struct ConnectDevicesSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var systemScheme

    @ObservedObject private var connect = RemoteConnectManager.shared
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var theme = ThemeManager.shared
    @ObservedObject private var api = SoundCloudAPI.shared

    @State private var codeInput: String = ""
    @State private var ipInput: String = ""
    @State private var showManualSection: Bool = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    currentActiveHeader

                    devicesListSection

                    if connect.isControllingRemote {
                        remotePCVolumeCard
                    }

                    airPlaySection

                    manualPairingSection
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
            .navigationTitle("Устройства")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        connect.refreshDiscovery()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("Обновить список устройств")
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button("Готово") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                codeInput = connect.manualPairingCode
                ipInput = connect.manualLANHost
                connect.refreshDiscovery()
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    // MARK: - Шапка активного устройства

    private var currentActiveHeader: some View {
        let isRemote = connect.isControllingRemote
        let activeName = isRemote ? (connect.activeDevice?.name ?? "ПК Windows") : player.currentOutputRouteName

        return HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill((isRemote ? Color.green : theme.accentColor).opacity(0.16))
                    .frame(width: 48, height: 48)

                Image(systemName: isRemote ? "desktopcomputer" : "iphone")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(isRemote ? Color.green : theme.accentColor)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("СЕЙЧАС ЗВУЧИТ НА")
                    .font(.system(size: 11, weight: .bold))
                    .tracking(0.4)
                    .foregroundStyle(.secondary)

                Text(activeName)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.primary)

                if isRemote, let dev = connect.activeDevice {
                    Text(dev.connectionTypeLabel)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.green)

                    if api.isAuthenticated {
                        Button {
                            if connect.sendAuthHandoffToActivePC() {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                player.showToast("Аккаунт передан на ПК", icon: "person.badge.key.fill")
                            }
                        } label: {
                            Label("Передать вход в SoundCloud на ПК", systemImage: "key.radiowaves.forward.fill")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(theme.accentColor))
                        }
                        .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.94))
                        .padding(.top, 4)
                    }
                } else {
                    Text(api.isAuthenticated ? "Автопоиск вашего ПК по аккаунту и Wi-Fi активен" : "Войдите в аккаунт или введите код с ПК")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(theme.cardBackground(in: systemScheme))
        )
    }

    // MARK: - Список доступных устройств (Этот iPhone + найденные ПК SoundCloud+)

    private var devicesListSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Cloud X Connect")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                // 1. Этот iPhone
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    if connect.isControllingRemote {
                        connect.transferPlaybackToIPhone()
                    }
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "iphone")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(!connect.isControllingRemote ? theme.accentColor : .primary)
                            .frame(width: 30)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Этот iPhone")
                                .font(.system(size: 16, weight: !connect.isControllingRemote ? .semibold : .regular))
                                .foregroundStyle(!connect.isControllingRemote ? theme.accentColor : .primary)

                            Text(connect.isControllingRemote ? "Нажмите, чтобы перенести музыку сюда" : player.currentOutputRouteName)
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if !connect.isControllingRemote {
                            Image(systemName: "waveform")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(theme.accentColor)
                                .symbolEffect(.variableColor.iterative, isActive: player.isPlaying)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 13)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                let onlinePCs = connect.availableDevices.filter(\.isOnline)
                if onlinePCs.isEmpty {
                    Divider().padding(.leading, 60)
                    HStack(spacing: 12) {
                        ProgressView()
                            .scaleEffect(0.85)
                            .frame(width: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Ищем запущенный Cloud X на ПК…")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.primary)
                            Text("Откройте клиент на компьютере (работает по Wi-Fi и через мобильный интернет)")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                } else {
                    ForEach(onlinePCs) { dev in
                        Divider().padding(.leading, 60)
                        pcDeviceRow(dev)
                    }
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(theme.cardBackground(in: systemScheme))
            )
        }
    }

    private func pcDeviceRow(_ dev: RemotePCDevice) -> some View {
        let isSelected = connect.isControllingRemote && connect.activeDeviceID == dev.id

        return VStack(alignment: .leading, spacing: 10) {
            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                if isSelected {
                    connect.disconnectRemoteControl()
                } else {
                    // Если на ПК уже играет свой трек, подключаемся как пульт; иначе перекидываем текущий трек с iPhone
                    let shouldHandoff = (dev.currentTrack == nil && player.currentTrack != nil)
                    connect.connectToDevice(dev, handoffCurrentTrack: shouldHandoff)
                }
            } label: {
                HStack(spacing: 14) {
                    ZStack(alignment: .bottomTrailing) {
                        Image(systemName: "desktopcomputer")
                            .font(.system(size: 21, weight: .medium))
                            .foregroundStyle(isSelected ? Color.green : .primary)
                            .frame(width: 30)

                        Circle()
                            .fill(Color.green)
                            .frame(width: 8, height: 8)
                            .offset(x: 1, y: 2)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(dev.name)
                                .font(.system(size: 16, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? Color.green : .primary)

                            Text(dev.isDirectLANConnected ? "Wi-Fi" : "Облако")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(dev.isDirectLANConnected ? Color.green : theme.accentColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule().fill((dev.isDirectLANConnected ? Color.green : theme.accentColor).opacity(0.14))
                                )
                        }

                        if let tr = dev.currentTrack {
                            Text("\(dev.isPlaying ? "▶ " : "⏸ ")\(tr.displayTitle) — \(tr.artistName)")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } else {
                            Text("Готов к воспроизведению")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer()

                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(.green)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Кнопка явного переноса текущего трека с iPhone на ПК с сохранением секунды
            if !isSelected, let localTrack = player.currentTrack {
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    connect.connectToDevice(dev, handoffCurrentTrack: true)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.right.circle.fill")
                            .font(.system(size: 14, weight: .semibold))
                        Text("Перенести «\(localTrack.displayTitle)» на этот ПК")
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .background(Capsule().fill(theme.accentColor))
                }
                .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.96))
                .padding(.leading, 44)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }

    // MARK: - Громкость удалённого ПК

    private var remotePCVolumeCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Громкость ПК", systemImage: "speaker.wave.2.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer()
                Text("\(Int(round(connect.remoteVolume * 100)))%")
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            ElasticBarSlider(
                value: Binding(
                    get: { connect.remoteVolume },
                    set: { connect.setRemoteVolume($0, live: true) }
                ),
                range: 0...1,
                fillColor: theme.accentColor,
                trackColor: Color.primary.opacity(0.14),
                restHeight: 7,
                activeHeight: 12,
                onEditingChanged: { dragging in
                    connect.isDraggingRemoteVolume = dragging
                },
                onCommit: { finalVal in
                    connect.setRemoteVolume(finalVal, live: false)
                }
            )
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(theme.cardBackground(in: systemScheme))
        )
    }

    // MARK: - Системный AirPlay / Bluetooth

    private var airPlaySection: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.08))
                    .frame(width: 38, height: 38)
                AirPlayRoutePicker(useAdaptiveTint: true)
                    .frame(width: 32, height: 32)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("AirPlay и Bluetooth")
                    .font(.system(size: 15, weight: .medium))
                Text("Наушники, колонки и Apple TV")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(theme.cardBackground(in: systemScheme))
        )
    }

    // MARK: - Ручная привязка по 6-значному коду или IP

    private var manualPairingSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.80)) {
                    showManualSection.toggle()
                }
            } label: {
                HStack {
                    Label("Подключить по коду или IP", systemImage: "number.circle")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: showManualSection ? "chevron.up" : "chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(.plain)

            if showManualSection {
                Text("Если на ПК и iPhone один аккаунт SoundCloud, они находят друг друга автоматически. Для привязки другого устройства введите 6-значный код из окна Connect на ПК (работает даже через мобильный интернет) или локальный IP.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)

                TextField("6-значный код с ПК (например 482915)", text: $codeInput)
                    .keyboardType(.numberPad)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 15, weight: .medium, design: .monospaced))

                TextField("Локальный IP ПК (необязательно, 192.168.1.X)", text: $ipInput)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 14, design: .monospaced))

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    connect.applyManualPairing(code: codeInput, lanHost: ipInput)
                } label: {
                    Text("Сохранить и найти ПК")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(Capsule().fill(theme.accentColor))
                }
                .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.96))
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(theme.cardBackground(in: systemScheme))
        )
    }
}
