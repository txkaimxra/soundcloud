import AVFoundation
import Combine
import MediaPlayer
import SwiftUI
import UIKit

// MARK: - Единый эластичный горизонтальный ползунок Apple Music iOS 26 (без белой точки в покое)

struct ElasticBarSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...1
    var fillColor: Color = .white
    var trackColor: Color = Color.white.opacity(0.24)
    var restHeight: CGFloat = 7
    var activeHeight: CGFloat = 12
    var externalExpanded: Bool = false
    var externalExpandedHeight: CGFloat = 10
    var externalOvershoot: CGFloat = 0
    var animateValueChanges: Bool = false
    var onEditingChanged: ((Bool) -> Void)? = nil
    var onCommit: ((Double) -> Void)? = nil
    var onEdgeBounce: ((Bool) -> Void)? = nil // false = левый край (0%), true = правый край (100%)

    @State private var isDragging: Bool = false
    @State private var dragOvershoot: CGFloat = 0
    @State private var hitMinEdge: Bool = false
    @State private var hitMaxEdge: Bool = false

    private var span: Double {
        max(0.0001, range.upperBound - range.lowerBound)
    }

    private var normalizedFraction: Double {
        min(1.0, max(0.0, (value - range.lowerBound) / span))
    }

    private var currentBarHeight: CGFloat {
        if isDragging { return activeHeight }
        if externalExpanded { return externalExpandedHeight }
        return restHeight
    }

    private var totalOvershoot: CGFloat {
        isDragging ? dragOvershoot : externalOvershoot
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let overshootStretch = abs(totalOvershoot)
            let stretchOffset: CGFloat = totalOvershoot < 0 ? totalOvershoot * 0.5 : totalOvershoot * 0.5
            let effectiveWidth = width + overshootStretch

            ZStack(alignment: .leading) {
                // Чистая цельная стеклянная капсула без белой круглой точки/ручки
                Capsule()
                    .fill(trackColor)
                    .frame(width: effectiveWidth, height: currentBarHeight)
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(fillColor.opacity((isDragging || externalExpanded) ? 1.0 : 0.88))
                            .frame(
                                width: min(effectiveWidth, max(0, effectiveWidth * normalizedFraction)),
                                height: currentBarHeight
                            )
                    }
                    .clipShape(Capsule())
            }
            .frame(width: width, height: 26, alignment: totalOvershoot < 0 ? .trailing : .leading)
            .offset(x: stretchOffset)
            .contentShape(Rectangle())
            .animation(.interactiveSpring(response: 0.25, dampingFraction: 0.72), value: isDragging)
            .animation(.interactiveSpring(response: 0.28, dampingFraction: 0.76), value: externalExpanded)
            .animation(.interactiveSpring(response: 0.28, dampingFraction: 0.74), value: totalOvershoot)
            .animation(
                animateValueChanges && !isDragging
                    ? .interactiveSpring(response: 0.28, dampingFraction: 0.78)
                    : nil,
                value: normalizedFraction
            )
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        if !isDragging {
                            isDragging = true
                            hitMinEdge = false
                            hitMaxEdge = false
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            onEditingChanged?(true)
                        }

                        let rawX = gesture.location.x
                        let clampedFrac = min(1.0, max(0.0, Double(rawX / width)))
                        let newVal = range.lowerBound + clampedFrac * span
                        value = newVal

                        // Эффект rubber-band overshoot на краях 0% и 100% (4...6pt)
                        if rawX < 0 {
                            let excess = -rawX
                            dragOvershoot = -min(6.0, pow(excess, 0.65) * 0.85)
                            if !hitMinEdge {
                                hitMinEdge = true
                                hitMaxEdge = false
                                UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                                onEdgeBounce?(false)
                            }
                        } else if rawX > width {
                            let excess = rawX - width
                            dragOvershoot = min(6.0, pow(excess, 0.65) * 0.85)
                            if !hitMaxEdge {
                                hitMaxEdge = true
                                hitMinEdge = false
                                UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                                onEdgeBounce?(true)
                            }
                        } else {
                            dragOvershoot = 0
                            hitMinEdge = false
                            hitMaxEdge = false
                        }
                    }
                    .onEnded { gesture in
                        let clampedFrac = min(1.0, max(0.0, Double(gesture.location.x / width)))
                        let finalVal = range.lowerBound + clampedFrac * span
                        value = finalVal
                        dragOvershoot = 0
                        hitMinEdge = false
                        hitMaxEdge = false
                        isDragging = false
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onCommit?(finalVal)
                        onEditingChanged?(false)
                    }
            )
        }
        .frame(height: 28)
    }
}

// MARK: - Вертикальный эластичный стеклянный ползунок EQ (единый стиль без шарика + магнитный щелчок на 0 дБ)

struct ElasticVerticalEQSlider: View {
    let label: String
    @Binding var gain: Float
    let accentColor: Color

    @State private var isDragging: Bool = false
    @State private var dragOvershoot: CGFloat = 0
    @State private var lastSnappedZero: Bool = false

    private let selectionHaptic = UISelectionFeedbackGenerator()

    var body: some View {
        VStack(spacing: 6) {
            Text(gain >= 0 ? String(format: "+%.0f", gain) : String(format: "%.0f", gain))
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(abs(gain) > 0.4 ? accentColor : .secondary)
                .frame(height: 16)

            GeometryReader { geo in
                let trackHeight = max(1, geo.size.height)
                let barWidth: CGFloat = isDragging ? 13 : 8
                let normalized = CGFloat((min(12.0, max(-12.0, gain)) + 12.0) / 24.0)
                let targetY = trackHeight * (1.0 - normalized)
                let centerY = trackHeight / 2.0
                let fillHeight = max(barWidth * 0.6, abs(centerY - targetY))
                let fillMidY = (centerY + targetY) / 2.0
                let effectiveHeight = trackHeight + abs(dragOvershoot)

                ZStack {
                    // Полупрозрачная стеклянная капсула-трек
                    Capsule()
                        .fill(Color.primary.opacity(0.11))
                        .frame(width: barWidth, height: effectiveHeight)
                        .offset(y: dragOvershoot * 0.45)

                    // Риска 0 дБ
                    Capsule()
                        .fill(Color.primary.opacity(0.24))
                        .frame(width: barWidth + 8, height: 1.5)
                        .position(x: geo.size.width / 2, y: centerY)

                    // Заполнение от линии 0 дБ к текущему усилению
                    Capsule()
                        .fill(accentColor.opacity(isDragging ? 1.0 : 0.88))
                        .frame(width: barWidth, height: fillHeight)
                        .position(x: geo.size.width / 2, y: fillMidY + dragOvershoot * 0.35)
                }
                .contentShape(Rectangle())
                .animation(.interactiveSpring(response: 0.25, dampingFraction: 0.72), value: isDragging)
                .animation(.spring(response: 0.40, dampingFraction: 0.75), value: gain)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if !isDragging {
                                isDragging = true
                                selectionHaptic.prepare()
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            }

                            let rawY = value.location.y
                            let frac = 1.0 - min(1.0, max(0.0, rawY / trackHeight))
                            var newGain = Float(frac * 24.0 - 12.0)

                            // Магнитное прилипание и щелчок при прохождении через 0 дБ
                            if abs(newGain) < 0.70 {
                                newGain = 0
                                if !lastSnappedZero {
                                    lastSnappedZero = true
                                    selectionHaptic.selectionChanged()
                                }
                            } else {
                                lastSnappedZero = false
                            }

                            if rawY < 0 {
                                dragOvershoot = -min(5.5, pow(-rawY, 0.65) * 0.8)
                            } else if rawY > trackHeight {
                                dragOvershoot = min(5.5, pow(rawY - trackHeight, 0.65) * 0.8)
                            } else {
                                dragOvershoot = 0
                            }

                            gain = (newGain * 2).rounded() / 2
                        }
                        .onEnded { _ in
                            dragOvershoot = 0
                            isDragging = false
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

// MARK: - Скраббер «Волна SoundCloud» (~55 скруглённых столбиков с эластичным скраббингом)

struct SoundCloudWaveformScrubber: View {
    let bars: [CGFloat]
    @Binding var fraction: Double
    var onEditingChanged: ((Bool) -> Void)? = nil
    var onCommit: ((Double) -> Void)? = nil

    @State private var isDragging: Bool = false
    @State private var dragIndex: Int? = nil

    var body: some View {
        GeometryReader { geo in
            let count = max(1, bars.count)
            let spacing: CGFloat = 2.2
            let totalSpacing = spacing * CGFloat(max(0, count - 1))
            let barWidth = max(2.0, (geo.size.width - totalSpacing) / CGFloat(count))
            let activeLimit = fraction * Double(count)

            HStack(alignment: .center, spacing: spacing) {
                ForEach(0..<bars.count, id: \.self) { idx in
                    let isPlayed = Double(idx) < activeLimit
                    let proximityScale: CGFloat = {
                        guard isDragging, let dIdx = dragIndex else { return 1.0 }
                        let dist = abs(idx - dIdx)
                        if dist == 0 { return 1.24 }
                        if dist == 1 { return 1.14 }
                        if dist == 2 { return 1.06 }
                        return 1.0
                    }()

                    let barHeight = max(4, bars[idx] * (geo.size.height - 4) * proximityScale)

                    Capsule()
                        .fill(isPlayed ? Color.white : Color.white.opacity(0.28))
                        .frame(width: barWidth, height: min(geo.size.height, barHeight))
                        .animation(.interactiveSpring(response: 0.22, dampingFraction: 0.72), value: dragIndex)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !isDragging {
                            isDragging = true
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            onEditingChanged?(true)
                        }
                        let frac = min(1.0, max(0.0, Double(value.location.x / max(1, geo.size.width))))
                        fraction = frac
                        dragIndex = min(count - 1, max(0, Int(frac * Double(count))))
                    }
                    .onEnded { value in
                        let frac = min(1.0, max(0.0, Double(value.location.x / max(1, geo.size.width))))
                        fraction = frac
                        isDragging = false
                        dragIndex = nil
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onCommit?(frac)
                        onEditingChanged?(false)
                    }
            )
        }
        .frame(height: 34)
    }
}

// MARK: - Бегущая строка MarqueeText с паузой в начале и мягким градиентным фейдом по краям

struct MarqueeText: View {
    let text: String
    let font: Font
    var textColor: Color = .white
    var speed: CGFloat = 34 // pt/sec
    var pauseDuration: Double = 2.0

    @State private var textWidth: CGFloat = 0
    @State private var containerWidth: CGFloat = 0
    @State private var offsetX: CGFloat = 0
    @State private var animationTask: Task<Void, Never>?

    private var needsScrolling: Bool {
        textWidth > containerWidth + 2 && containerWidth > 0
    }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .leading) {
                // Скрытый измеритель реальной ширины текста
                Text(text)
                    .font(font)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .hidden()
                    .background(
                        GeometryReader { textGeo in
                            Color.clear
                                .onAppear {
                                    textWidth = textGeo.size.width
                                    containerWidth = width
                                    restartMarqueeIfNeeded()
                                }
                                .onChange(of: text) { _, _ in
                                    textWidth = textGeo.size.width
                                    containerWidth = width
                                    restartMarqueeIfNeeded()
                                }
                                .onChange(of: textGeo.size.width) { _, newW in
                                    textWidth = newW
                                    containerWidth = width
                                    restartMarqueeIfNeeded()
                                }
                        }
                    )

                if needsScrolling {
                    let gap: CGFloat = 44
                    HStack(spacing: gap) {
                        Text(text)
                            .font(font)
                            .foregroundStyle(textColor)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)

                        Text(text)
                            .font(font)
                            .foregroundStyle(textColor)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .offset(x: offsetX)
                } else {
                    Text(text)
                        .font(font)
                        .foregroundStyle(textColor)
                        .lineLimit(1)
                }
            }
            .frame(width: width, alignment: .leading)
            .clipped()
            .mask {
                if needsScrolling {
                    LinearGradient(
                        stops: [
                            .init(color: offsetX < -2 ? .clear : .black, location: 0.0),
                            .init(color: .black, location: 0.06),
                            .init(color: .black, location: 0.90),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                } else {
                    Color.black
                }
            }
            .onChange(of: width) { _, newWidth in
                containerWidth = newWidth
                restartMarqueeIfNeeded()
            }
            .onDisappear {
                animationTask?.cancel()
            }
        }
        .frame(height: 28)
    }

    private func restartMarqueeIfNeeded() {
        animationTask?.cancel()
        offsetX = 0
        guard needsScrolling else { return }

        let gap: CGFloat = 44
        let travelDistance = textWidth + gap
        let duration = max(2.0, Double(travelDistance / max(10, speed)))

        animationTask = Task { @MainActor in
            while !Task.isCancelled {
                offsetX = 0
                try? await Task.sleep(nanoseconds: UInt64(pauseDuration * 1_000_000_000))
                if Task.isCancelled { return }

                withAnimation(.linear(duration: duration)) {
                    offsetX = -travelDistance
                }
                try? await Task.sleep(nanoseconds: UInt64((duration + 0.25) * 1_000_000_000))
                if Task.isCancelled { return }
            }
        }
    }
}


// MARK: - Настоящая плавная громкость (HiddenVolumeController + KVO + ElasticVolumeBar без круглой точки)

@MainActor
final class SystemVolumeController: ObservableObject {
    @Published var animatedVolume: Float = AVAudioSession.sharedInstance().outputVolume
    @Published var isHardwareAdjusting: Bool = false
    @Published var hardwareEdgeOvershoot: CGFloat = 0
    @Published var hardwareEdgeBounceTick: Int = 0

    var isUserDragging: Bool = false
    weak var systemSlider: UISlider?

    private var cancellable: AnyCancellable?
    private var pulseResetTask: Task<Void, Never>?

    init() {
        cancellable = AVAudioSession.sharedInstance()
            .publisher(for: \.outputVolume)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newVolume in
                guard let self else { return }
                let clamped = min(1.0, max(0.0, newVolume))
                withAnimation(.interactiveSpring(response: 0.30, dampingFraction: 0.78)) {
                    self.animatedVolume = clamped
                }
                if !self.isUserDragging {
                    self.triggerHardwareButtonPulse(newVolume: clamped)
                }
            }
    }

    func setSystemVolume(_ value: Float) {
        let clamped = min(1.0, max(0.0, value))
        animatedVolume = clamped
        systemSlider?.setValue(clamped, animated: false)
        systemSlider?.sendActions(for: .valueChanged)
    }

    private func triggerHardwareButtonPulse(newVolume: Float) {
        pulseResetTask?.cancel()
        withAnimation(.interactiveSpring(response: 0.30, dampingFraction: 0.78)) {
            isHardwareAdjusting = true
            if newVolume <= 0.005 {
                hardwareEdgeOvershoot = -4.0
                hardwareEdgeBounceTick += 1
            } else if newVolume >= 0.995 {
                hardwareEdgeOvershoot = 4.0
                hardwareEdgeBounceTick += 1
            } else {
                hardwareEdgeOvershoot = 0
            }
        }

        pulseResetTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 450_000_000)
            if !Task.isCancelled {
                await MainActor.run {
                    withAnimation(.interactiveSpring(response: 0.30, dampingFraction: 0.78)) {
                        self?.isHardwareAdjusting = false
                        self?.hardwareEdgeOvershoot = 0
                    }
                }
            }
        }
    }
}

/// Полностью скрытый за экраном MPVolumeView (alpha = 0.001) — только подавляет системный HUD и передаёт значения в системный UISlider
struct HiddenVolumeController: UIViewRepresentable {
    let controller: SystemVolumeController

    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 1, height: 1))
        view.alpha = 0.001
        view.isUserInteractionEnabled = false
        if let slider = view.subviews.first(where: { $0 is UISlider }) as? UISlider {
            Task { @MainActor in
                controller.systemSlider = slider
            }
        }
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {
        uiView.alpha = 0.001
        if controller.systemSlider == nil,
           let slider = uiView.subviews.first(where: { $0 is UISlider }) as? UISlider {
            Task { @MainActor in
                controller.systemSlider = slider
            }
        }
    }
}

/// Чистая SwiftUI-полоса громкости Apple Music iOS 26 (без белой точки, плавная пружинная физика аппаратных кнопок и rubber-band на краях)
struct ElasticVolumeBar: View {
    @ObservedObject var volumeController: SystemVolumeController
    @Binding var minSpeakerBounce: Int
    @Binding var maxSpeakerBounce: Int

    @State private var displayVolume: Double = Double(AVAudioSession.sharedInstance().outputVolume)

    var body: some View {
        let isHighlighted = volumeController.isUserDragging || volumeController.isHardwareAdjusting

        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isHighlighted ? Color.white : Color.white.opacity(0.55))
                .symbolEffect(.bounce, value: minSpeakerBounce)
                .scaleEffect(isHighlighted ? 1.10 : 1.0)
                .animation(.interactiveSpring(response: 0.28, dampingFraction: 0.76), value: isHighlighted)

            ElasticBarSlider(
                value: Binding(
                    get: { displayVolume },
                    set: { newVal in
                        displayVolume = newVal
                        volumeController.setSystemVolume(Float(newVal))
                    }
                ),
                range: 0...1,
                fillColor: .white,
                trackColor: Color.white.opacity(0.24),
                restHeight: 7,
                activeHeight: 12,
                externalExpanded: volumeController.isHardwareAdjusting,
                externalExpandedHeight: 10.5,
                externalOvershoot: volumeController.hardwareEdgeOvershoot,
                animateValueChanges: !volumeController.isUserDragging,
                onEditingChanged: { dragging in
                    volumeController.isUserDragging = dragging
                },
                onEdgeBounce: { isMax in
                    if isMax { maxSpeakerBounce += 1 } else { minSpeakerBounce += 1 }
                }
            )

            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isHighlighted ? Color.white : Color.white.opacity(0.55))
                .symbolEffect(.bounce, value: maxSpeakerBounce)
                .scaleEffect(isHighlighted ? 1.10 : 1.0)
                .animation(.interactiveSpring(response: 0.28, dampingFraction: 0.76), value: isHighlighted)
        }
        .onAppear {
            displayVolume = Double(volumeController.animatedVolume)
        }
        .onChange(of: volumeController.animatedVolume) { _, newVolume in
            guard !volumeController.isUserDragging else { return }
            withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 0.78)) {
                displayVolume = Double(newVolume)
            }
        }
        .onChange(of: volumeController.hardwareEdgeBounceTick) { _, _ in
            if volumeController.hardwareEdgeOvershoot < 0 {
                minSpeakerBounce += 1
            } else if volumeController.hardwareEdgeOvershoot > 0 {
                maxSpeakerBounce += 1
            }
        }
    }
}
