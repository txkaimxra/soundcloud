import SwiftUI
import UIKit

/// Экран «Эквалайзер и звук» с единым стилем стеклянных эластичных капсул,
/// плавной пружинной анимацией кривой АЧХ (120Hz) и магнитным щелчком на 0 дБ.
struct EqualizerSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var systemScheme

    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var theme = ThemeManager.shared

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    eqMasterToggleCard
                    preampBoostCard
                    bassBoostCard
                    sixBandEqualizerCard
                    speedAndPitchCard

                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        withAnimation(.spring(response: 0.40, dampingFraction: 0.75)) {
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
                .padding(.bottom, 36)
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

    // MARK: - 2. Усиление громкости (Preamp 0...+12 дБ) — эластичная капсула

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

            ElasticBarSlider(
                value: Binding(
                    get: { Double(player.preampGainDB) },
                    set: { player.preampGainDB = Float(($0 * 2).rounded() / 2) }
                ),
                range: 0...12,
                fillColor: theme.accentColor,
                trackColor: Color.primary.opacity(0.11)
            )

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

    // MARK: - 3. Быстрый Bass Boost (0%...100%) — эластичная капсула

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

            ElasticBarSlider(
                value: Binding(
                    get: { Double(player.bassBoostPercent) },
                    set: { player.setBassBoost(percent: Float($0.rounded())) }
                ),
                range: 0...100,
                fillColor: theme.accentColor,
                trackColor: Color.primary.opacity(0.11)
            )

            Text("Усиливает суббас и нижний бас (60 Гц и 150 Гц)")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .background(cardShape)
    }

    // MARK: - 4. 6-полосный EQ с пружинной АЧХ, едиными стеклянными слайдерами и мягким фейдом пресетов

    private var sixBandEqualizerCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Горизонтальный список пресетов с мягкой маской затухания по правому краю
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(EQPreset.selectablePresets) { preset in
                        let isSelected = player.selectedEQPreset == preset && player.isEQEnabled
                        Button {
                            withAnimation(.spring(response: 0.40, dampingFraction: 0.75)) {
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
                .padding(.trailing, 24)
            }
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0.0),
                        .init(color: .black, location: 0.86),
                        .init(color: .clear, location: 1.0)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )

            // Плавная анимируемая кривая АЧХ сверху (120Hz пружинное перетекание между пресетами)
            AnimatedFrequencyResponseView(
                gains: player.eqBandGains,
                accentColor: player.isEQEnabled ? theme.accentColor : Color.secondary.opacity(0.55)
            )
            .frame(height: 92)
            .padding(.top, 2)
            .animation(.spring(response: 0.40, dampingFraction: 0.75), value: player.eqBandGains)

            // 6 вертикальных эластичных стеклянных капсул с магнитным щелчком на 0 дБ
            HStack(spacing: 6) {
                ForEach(0..<6, id: \.self) { index in
                    ElasticVerticalEQSlider(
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

// MARK: - Анимируемый векторный сплайн АЧХ (гладкая 120Hz интерполяция всех 6 полос при смене пресета)

private struct SixBandAnimatableData: VectorArithmetic {
    var b0: Double
    var b1: Double
    var b2: Double
    var b3: Double
    var b4: Double
    var b5: Double

    init(gains: [Float]) {
        b0 = Double(gains.indices.contains(0) ? gains[0] : 0)
        b1 = Double(gains.indices.contains(1) ? gains[1] : 0)
        b2 = Double(gains.indices.contains(2) ? gains[2] : 0)
        b3 = Double(gains.indices.contains(3) ? gains[3] : 0)
        b4 = Double(gains.indices.contains(4) ? gains[4] : 0)
        b5 = Double(gains.indices.contains(5) ? gains[5] : 0)
    }

    var values: [Double] { [b0, b1, b2, b3, b4, b5] }

    static var zero: SixBandAnimatableData {
        SixBandAnimatableData(gains: [0, 0, 0, 0, 0, 0])
    }

    static func + (lhs: Self, rhs: Self) -> Self {
        var r = lhs
        r.b0 += rhs.b0; r.b1 += rhs.b1; r.b2 += rhs.b2
        r.b3 += rhs.b3; r.b4 += rhs.b4; r.b5 += rhs.b5
        return r
    }

    static func - (lhs: Self, rhs: Self) -> Self {
        var r = lhs
        r.b0 -= rhs.b0; r.b1 -= rhs.b1; r.b2 -= rhs.b2
        r.b3 -= rhs.b3; r.b4 -= rhs.b4; r.b5 -= rhs.b5
        return r
    }

    mutating func scale(by rhs: Double) {
        b0 *= rhs; b1 *= rhs; b2 *= rhs
        b3 *= rhs; b4 *= rhs; b5 *= rhs
    }

    var magnitudeSquared: Double {
        b0 * b0 + b1 * b1 + b2 * b2 + b3 * b3 + b4 * b4 + b5 * b5
    }
}

private struct EQCurveShape: Shape {
    var data: SixBandAnimatableData
    var closedToZero: Bool = false

    var animatableData: SixBandAnimatableData {
        get { data }
        set { data = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let midY = rect.height / 2.0
        let padX: CGFloat = 14
        let usableW = max(1, rect.width - padX * 2)
        let usableH = max(1, rect.height - 20)
        let vals = data.values

        let points: [CGPoint] = vals.enumerated().map { idx, gain in
            let x = padX + (usableW * CGFloat(idx) / 5.0)
            let norm = CGFloat(min(12, max(-12, gain)) / 12.0)
            let y = midY - norm * (usableH / 2.0)
            return CGPoint(x: x, y: y)
        }

        var path = Path()
        guard !points.isEmpty else { return path }
        path.move(to: points[0])

        for i in 0..<(points.count - 1) {
            let p0 = points[max(0, i - 1)]
            let p1 = points[i]
            let p2 = points[i + 1]
            let p3 = points[min(points.count - 1, i + 2)]

            let cp1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6.0, y: p1.y + (p2.y - p0.y) / 6.0)
            let cp2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6.0, y: p2.y - (p3.y - p1.y) / 6.0)
            path.addCurve(to: p2, control1: cp1, control2: cp2)
        }

        if closedToZero, let last = points.last, let first = points.first {
            path.addLine(to: CGPoint(x: last.x, y: midY))
            path.addLine(to: CGPoint(x: first.x, y: midY))
            path.closeSubpath()
        }
        return path
    }
}

private struct AnimatedFrequencyResponseView: View {
    let gains: [Float]
    let accentColor: Color

    var body: some View {
        let animData = SixBandAnimatableData(gains: gains)

        ZStack(alignment: .leading) {
            // Пунктирная линия 0 дБ
            GeometryReader { geo in
                Path { p in
                    p.move(to: CGPoint(x: 0, y: geo.size.height / 2))
                    p.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height / 2))
                }
                .stroke(Color.primary.opacity(0.14), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }

            EQCurveShape(data: animData, closedToZero: true)
                .fill(
                    LinearGradient(
                        colors: [accentColor.opacity(0.32), accentColor.opacity(0.04)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

            EQCurveShape(data: animData, closedToZero: false)
                .stroke(accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))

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
