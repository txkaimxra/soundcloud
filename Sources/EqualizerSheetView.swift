import SwiftUI
import UIKit

/// Экран «Эквалайзер и звук»: 6-полосный параметрический EQ с кривой АЧХ,
/// Preamp / Volume Boost (0...+12 дБ), Bass Boost (0...100%) и настройка тона (Slowed / Sped Up).
struct EqualizerSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var systemScheme

    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var theme = ThemeManager.shared

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    // 1. Тумблер включения эквалайзера
                    eqMasterToggleCard

                    // 2. Усиление громкости (Preamp / Volume Boost 0...+12 дБ)
                    preampBoostCard

                    // 3. Быстрый ползунок Bass Boost (0%...100%)
                    bassBoostCard

                    // 4. 6-полосный эквалайзер с кривой АЧХ и пресетами
                    sixBandEqualizerCard

                    // 5. Скорость и изменение тона (Slowed / Sped Up)
                    speedAndPitchCard

                    // Кнопка сброса
                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) {
                            player.resetEqualizer()
                        }
                    } label: {
                        Label("Сбросить настройки звука", systemImage: "arrow.counterclockwise")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(theme.cardBackground(in: systemScheme))
                            )
                    }
                    .buttonStyle(AppleMusicButtonStyle())
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)
                .padding(.bottom, 32)
            }
            .background(theme.backgroundColor(in: systemScheme).ignoresSafeArea())
            .navigationTitle("Эквалайзер и звук")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Готово") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    // MARK: - 1. Главный переключатель эквалайзера

    private var eqMasterToggleCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $player.isEQEnabled) {
                HStack(spacing: 12) {
                    Image(systemName: "slider.vertical.3")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(theme.accentColor)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(theme.accentColor.opacity(0.14)))

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Эквалайзер")
                            .font(.system(size: 16, weight: .semibold))
                        Text(player.isEQEnabled ? player.selectedEQPreset.title : "Отключён (чистый сигнал)")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .tint(theme.accentColor)

            Text("Без нормализации и компрессии — полный динамический диапазон.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .background(cardShape)
    }

    // MARK: - 2. Усиление громкости (Preamp 0...+12 дБ)

    private var preampBoostCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Усиление громкости", systemImage: "speaker.wave.3.fill")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Text(String(format: "+%.1f дБ", player.preampGainDB))
                    .font(.system(size: 14, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(player.preampGainDB > 0.1 ? theme.accentColor : .secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        Capsule().fill(
                            player.preampGainDB > 0.1 ? theme.accentColor.opacity(0.15) : Color.secondary.opacity(0.12)
                        )
                    )
            }

            Slider(value: $player.preampGainDB, in: 0...12, step: 0.5)
                .tint(theme.accentColor)

            HStack {
                Text("0 дБ")
                Spacer()
                Text("+6 дБ")
                Spacer()
                Text("+12 дБ")
            }
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
        .padding(16)
        .background(cardShape)
    }

    // MARK: - 3. Быстрый Bass Boost (0%...100%)

    private var bassBoostCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Bass Boost", systemImage: "waveform.path.ecg")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Text("\(Int(player.bassBoostPercent.rounded()))%")
                    .font(.system(size: 14, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(player.bassBoostPercent > 1 ? theme.accentColor : .secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        Capsule().fill(
                            player.bassBoostPercent > 1 ? theme.accentColor.opacity(0.15) : Color.secondary.opacity(0.12)
                        )
                    )
            }

            Slider(
                value: Binding(
                    get: { player.bassBoostPercent },
                    set: { player.setBassBoost(percent: $0) }
                ),
                in: 0...100,
                step: 1
            )
            .tint(theme.accentColor)

            Text("Усиливает суббас и нижний бас (60 Гц и 150 Гц)")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .background(cardShape)
    }

    // MARK: - 4. 6-полосный EQ с кривой АЧХ и пресетами

    private var sixBandEqualizerCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Пресеты
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(EQPreset.selectablePresets) { preset in
                        let isSelected = player.selectedEQPreset == preset && player.isEQEnabled
                        Button {
                            withAnimation(.spring(response: 0.30, dampingFraction: 0.76)) {
                                player.applyEQPreset(preset)
                            }
                        } label: {
                            Text(preset.title)
                                .font(.system(size: 13, weight: .semibold))
                                .lineLimit(1)
                                .fixedSize()
                                .foregroundStyle(isSelected ? Color.white : Color.primary)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 7)
                                .background(
                                    Capsule().fill(
                                        isSelected ? theme.accentColor : Color.primary.opacity(0.08)
                                    )
                                )
                        }
                        .buttonStyle(AppleMusicButtonStyle(pressedScale: 0.92))
                    }
                }
            }

            // Плавная кривая АЧХ сверху
            FrequencyResponseCurveView(
                gains: player.eqBandGains,
                accentColor: player.isEQEnabled ? theme.accentColor : Color.secondary.opacity(0.55)
            )
            .frame(height: 92)
            .padding(.top, 2)

            // 6 вертикальных слайдеров частот
            HStack(spacing: 6) {
                ForEach(0..<6, id: \.self) { index in
                    VerticalEQBandSlider(
                        label: AudioPlayerManager.eqLabels[index],
                        gain: Binding(
                            get: { player.eqBandGains[index] },
                            set: { player.setBandGain(index: index, gain: $0) }
                        ),
                        accentColor: player.isEQEnabled ? theme.accentColor : .secondary
                    )
                }
            }
            .frame(height: 186)
            .opacity(player.isEQEnabled ? 1.0 : 0.55)
        }
        .padding(16)
        .background(cardShape)
    }

    // MARK: - 5. Скорость и изменение тона

    private var speedAndPitchCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Скорость и высота тона")
                .font(.system(size: 15, weight: .semibold))

            Picker("Скорость", selection: $player.speedPreset) {
                ForEach(PlaybackSpeedPreset.allCases) { preset in
                    Text(preset.shortLabel).tag(preset)
                }
            }
            .pickerStyle(.segmented)

            Toggle(isOn: $player.pitchShiftsWithSpeed) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Изменять тон при смене скорости")
                        .font(.system(size: 14, weight: .medium))
                    Text("Эффект Slowed (0.8x) и Sped Up / Nightcore (1.25x)")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .tint(theme.accentColor)
        }
        .padding(16)
        .background(cardShape)
    }

    private var cardShape: some View {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
            .fill(theme.cardBackground(in: systemScheme))
    }
}

// MARK: - Плавная кривая АЧХ (Canvas + Catmull-Rom сплайн)

private struct FrequencyResponseCurveView: View {
    let gains: [Float]
    let accentColor: Color

    var body: some View {
        ZStack(alignment: .leading) {
            Canvas { context, size in
                let midY = size.height / 2.0
                let padX: CGFloat = 14
                let usableW = max(1, size.width - padX * 2)
                let usableH = max(1, size.height - 20)

                // Горизонтальная линия 0 дБ (пунктир)
                var zeroLine = Path()
                zeroLine.move(to: CGPoint(x: 0, y: midY))
                zeroLine.addLine(to: CGPoint(x: size.width, y: midY))
                context.stroke(
                    zeroLine,
                    with: .color(Color.primary.opacity(0.14)),
                    style: StrokeStyle(lineWidth: 1, dash: [4, 4])
                )

                guard gains.count == 6 else { return }

                let points: [CGPoint] = gains.enumerated().map { idx, gain in
                    let x = padX + (usableW * CGFloat(idx) / 5.0)
                    let norm = CGFloat(min(12, max(-12, gain)) / 12.0) // -1 ... +1
                    let y = midY - norm * (usableH / 2.0)
                    return CGPoint(x: x, y: y)
                }

                // Сглаженная кубическая кривая через контрольные точки
                var curvePath = Path()
                curvePath.move(to: points[0])
                for i in 0..<(points.count - 1) {
                    let p0 = points[max(0, i - 1)]
                    let p1 = points[i]
                    let p2 = points[i + 1]
                    let p3 = points[min(points.count - 1, i + 2)]

                    let cp1 = CGPoint(
                        x: p1.x + (p2.x - p0.x) / 6.0,
                        y: p1.y + (p2.y - p0.y) / 6.0
                    )
                    let cp2 = CGPoint(
                        x: p2.x - (p3.x - p1.x) / 6.0,
                        y: p2.y - (p3.y - p1.y) / 6.0
                    )
                    curvePath.addCurve(to: p2, control1: cp1, control2: cp2)
                }

                // Градиентная заливка от кривой до линии 0 дБ
                var fillPath = curvePath
                fillPath.addLine(to: CGPoint(x: points.last!.x, y: midY))
                fillPath.addLine(to: CGPoint(x: points.first!.x, y: midY))
                fillPath.closeSubpath()

                context.fill(
                    fillPath,
                    with: .linearGradient(
                        Gradient(colors: [accentColor.opacity(0.32), accentColor.opacity(0.04)]),
                        startPoint: CGPoint(x: 0, y: 0),
                        endPoint: CGPoint(x: 0, y: size.height)
                    )
                )

                context.stroke(
                    curvePath,
                    with: .color(accentColor),
                    style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round)
                )

                // Точки узлов частот
                for pt in points {
                    let dotRect = CGRect(x: pt.x - 3.5, y: pt.y - 3.5, width: 7, height: 7)
                    context.fill(Path(ellipseIn: dotRect), with: .color(accentColor))
                }
            }

            VStack {
                Text("+12")
                Spacer()
                Text("0 дБ")
                Spacer()
                Text("-12")
            }
            .font(.system(size: 9, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(.secondary.opacity(0.75))
            .padding(.vertical, 2)
        }
    }
}

// MARK: - Вертикальный слайдер одной полосы EQ (-12 ... +12 дБ)

private struct VerticalEQBandSlider: View {
    let label: String
    @Binding var gain: Float
    let accentColor: Color

    @State private var isDragging: Bool = false

    var body: some View {
        VStack(spacing: 6) {
            Text(gain >= 0 ? String(format: "+%.0f", gain) : String(format: "%.0f", gain))
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(abs(gain) > 0.4 ? accentColor : .secondary)
                .frame(height: 16)

            GeometryReader { geo in
                let trackHeight = max(1, geo.size.height)
                let normalized = CGFloat((gain + 12.0) / 24.0) // 0 = -12dB (низ), 1 = +12dB (верх)
                let knobY = trackHeight * (1.0 - normalized)
                let centerY = trackHeight / 2.0

                ZStack {
                    // Фоновый трек
                    Capsule()
                        .fill(Color.primary.opacity(0.12))
                        .frame(width: isDragging ? 7 : 5)

                    // Заполнение от центра (0 дБ) к текущему значению
                    Capsule()
                        .fill(accentColor)
                        .frame(
                            width: isDragging ? 7 : 5,
                            height: max(4, abs(centerY - knobY))
                        )
                        .position(
                            x: geo.size.width / 2,
                            y: (centerY + knobY) / 2
                        )

                    // Риска нуля
                    Rectangle()
                        .fill(Color.primary.opacity(0.28))
                        .frame(width: 14, height: 1)
                        .position(x: geo.size.width / 2, y: centerY)

                    // Бегунок
                    Circle()
                        .fill(Color.white)
                        .shadow(color: Color.black.opacity(0.22), radius: 4, y: 2)
                        .overlay(Circle().strokeBorder(accentColor, lineWidth: isDragging ? 2.5 : 1.5))
                        .frame(width: isDragging ? 22 : 18, height: isDragging ? 22 : 18)
                        .position(x: geo.size.width / 2, y: min(trackHeight - 9, max(9, knobY)))
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if !isDragging {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                withAnimation(.spring(response: 0.22, dampingFraction: 0.72)) {
                                    isDragging = true
                                }
                            }
                            let frac = 1.0 - min(1.0, max(0.0, value.location.y / trackHeight))
                            var newGain = Float(frac * 24.0 - 12.0)
                            // Мягкое примагничивание к 0 дБ
                            if abs(newGain) < 0.65 {
                                if abs(gain) >= 0.65 {
                                    UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                                }
                                newGain = 0
                            }
                            gain = (newGain * 2).rounded() / 2
                        }
                        .onEnded { _ in
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.75)) {
                                isDragging = false
                            }
                        }
                )
            }

            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(height: 14)
        }
        .frame(maxWidth: .infinity)
    }
}
