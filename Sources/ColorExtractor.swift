import SwiftUI
import UIKit

struct ExtractedPalette: Equatable {
    let primary: Color
    let secondary: Color
    let accent: Color
    let deep: Color

    static let fallback = ExtractedPalette(
        primary: Color(hex: 0x263A66),
        secondary: Color(hex: 0x161B2E),
        accent: Color(hex: 0x4A6EB5),
        deep: Color(hex: 0x0B0D18)
    )
}

/// Извлекает 4 доминирующих цвета из UIImage обложки трека для живого анимированного MeshGradient / Blur фона Now Playing.
enum ColorExtractor {
    private static let cacheLock = NSLock()
    private static var paletteCache: [String: ExtractedPalette] = [:]

    static func cachedPalette(for key: String?) -> ExtractedPalette? {
        guard let key else { return nil }
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return paletteCache[key]
    }

    static func extractPalette(from image: UIImage, cacheKey: String? = nil) -> ExtractedPalette {
        if let key = cacheKey, let existing = cachedPalette(for: key) {
            return existing
        }

        guard let cgImage = image.cgImage else {
            return .fallback
        }

        let side = 24
        let bytesPerPixel = 4
        let bytesPerRow = side * bytesPerPixel
        var rawBytes = [UInt8](repeating: 0, count: side * side * bytesPerPixel)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: &rawBytes,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return .fallback
        }

        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))

        struct Bucket {
            var rSum: Double = 0
            var gSum: Double = 0
            var bSum: Double = 0
            var weightSum: Double = 0
        }

        var buckets = [Bucket](repeating: Bucket(), count: 13)

        for idx in stride(from: 0, to: rawBytes.count, by: 4) {
            let a = Double(rawBytes[idx + 3]) / 255.0
            if a < 0.4 { continue }

            let r = CGFloat(rawBytes[idx]) / 255.0
            let g = CGFloat(rawBytes[idx + 1]) / 255.0
            let b = CGFloat(rawBytes[idx + 2]) / 255.0

            var hue: CGFloat = 0
            var sat: CGFloat = 0
            var bri: CGFloat = 0
            UIColor(red: r, green: g, blue: b, alpha: 1.0).getHue(&hue, saturation: &sat, brightness: &bri, alpha: nil)

            let vibrancyWeight = 0.35 + Double(sat) * 1.55 + (1.0 - abs(Double(bri) - 0.55)) * 0.55
            let bucketIndex: Int
            if sat < 0.12 || bri < 0.08 {
                bucketIndex = 12
            } else {
                bucketIndex = min(11, Int(hue * 12.0))
            }

            buckets[bucketIndex].rSum += Double(r) * vibrancyWeight
            buckets[bucketIndex].gSum += Double(g) * vibrancyWeight
            buckets[bucketIndex].bSum += Double(b) * vibrancyWeight
            buckets[bucketIndex].weightSum += vibrancyWeight
        }

        let sorted = buckets
            .filter { $0.weightSum > 0.01 }
            .sorted { $0.weightSum > $1.weightSum }

        func makeAdjustedColor(
            from bucket: Bucket,
            targetBrightness: ClosedRange<CGFloat>,
            minSaturation: CGFloat,
            hueShift: CGFloat = 0
        ) -> Color {
            let r = CGFloat(bucket.rSum / bucket.weightSum)
            let g = CGFloat(bucket.gSum / bucket.weightSum)
            let b = CGFloat(bucket.bSum / bucket.weightSum)

            var h: CGFloat = 0
            var s: CGFloat = 0
            var v: CGFloat = 0
            UIColor(red: r, green: g, blue: b, alpha: 1.0).getHue(&h, saturation: &s, brightness: &v, alpha: nil)

            let adjustedH = (h + hueShift).truncatingRemainder(dividingBy: 1.0)
            let positiveH = adjustedH < 0 ? adjustedH + 1.0 : adjustedH
            let adjustedS = s < 0.08 ? s : max(minSaturation, min(0.94, s * 1.18))
            let adjustedV = min(targetBrightness.upperBound, max(targetBrightness.lowerBound, v))
            return Color(UIColor(hue: positiveH, saturation: adjustedS, brightness: adjustedV, alpha: 1.0))
        }

        let palette: ExtractedPalette
        if sorted.isEmpty {
            palette = .fallback
        } else {
            let b0 = sorted[0]
            let b1 = sorted.count > 1 ? sorted[1] : b0
            let b2 = sorted.count > 2 ? sorted[2] : b1

            palette = ExtractedPalette(
                primary: makeAdjustedColor(from: b0, targetBrightness: 0.36...0.72, minSaturation: 0.42),
                secondary: makeAdjustedColor(from: b1, targetBrightness: 0.20...0.48, minSaturation: 0.34, hueShift: sorted.count == 1 ? 0.06 : 0),
                accent: makeAdjustedColor(from: b2, targetBrightness: 0.42...0.76, minSaturation: 0.46, hueShift: sorted.count < 3 ? -0.06 : 0),
                deep: makeAdjustedColor(from: b0, targetBrightness: 0.10...0.22, minSaturation: 0.35)
            )
        }

        if let key = cacheKey {
            cacheLock.lock()
            paletteCache[key] = palette
            cacheLock.unlock()
        }
        return palette
    }
}
