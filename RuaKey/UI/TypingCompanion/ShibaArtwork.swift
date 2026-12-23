import CoreGraphics
import ImageIO
import SwiftUI

/// Lightweight static seated fallback rendered only while `WKWebView` initializes
/// or if the WebGL context becomes temporarily unavailable.
enum ShibaStaticFallback {
    static let seatedImage: CGImage? = loadSeatedCartoonWithRedCollar()

    private static func loadSeatedCartoonWithRedCollar() -> CGImage? {
        guard let url = Bundle.main.url(forResource: "shibaCompanionCartoonPoses", withExtension: "png"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let sheet = CGImageSourceCreateImageAtIndex(source, 0, [
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary),
              sheet.width >= 280, sheet.height >= 250,
              let cropped = sheet.cropping(to: CGRect(x: 0, y: 0, width: 280, height: 250)) else {
            return nil
        }
        // Recolor the legacy slate-blue collar band to cozy Shiba red (#C84B42)
        // so there is zero blue -> red flash while WKWebView finishes booting.
        return recolorCollarToShibaRed(cropped) ?? cropped
    }

    private static func recolorCollarToShibaRed(_ image: CGImage) -> CGImage? {
        let width = image.width
        let height = image.height
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        // In the 280x250 top-left seated cell, the collar occupies x: 117...165, y: 121...132.
        let minX = max(0, 110)
        let maxX = min(width - 1, 172)
        let minY = max(0, 116)
        let maxY = min(height - 1, 138)

        for y in minY...maxY {
            for x in minX...maxX {
                let offset = (y * width + x) * 4
                let a = Double(pixels[offset + 3])
                guard a > 0 else { continue }

                let invAlpha = 255.0 / a
                let r = min(255.0, Double(pixels[offset]) * invAlpha)
                let g = min(255.0, Double(pixels[offset + 1]) * invAlpha)
                let b = min(255.0, Double(pixels[offset + 2]) * invAlpha)

                let blueExcess = b - r
                guard blueExcess > 4.0 else { continue }

                let blend = min(1.0, max(0.0, (blueExcess - 4.0) / 28.0))
                let luminance = (0.299 * r + 0.587 * g + 0.114 * b) / 255.0
                let shade = min(1.16, max(0.70, luminance / 0.46))

                // Warm Japanese Shiba crimson/vermilion (#C84B42) preserving edge shading.
                let targetR = min(255.0, 200.0 * shade)
                let targetG = min(255.0, 75.0 * shade)
                let targetB = min(255.0, 66.0 * shade)

                let outR = r + (targetR - r) * blend
                let outG = g + (targetG - g) * blend
                let outB = b + (targetB - b) * blend
                let alphaScale = a / 255.0

                pixels[offset] = UInt8(min(255, max(0, Int((outR * alphaScale).rounded()))))
                pixels[offset + 1] = UInt8(min(255, max(0, Int((outG * alphaScale).rounded()))))
                pixels[offset + 2] = UInt8(min(255, max(0, Int((outB * alphaScale).rounded()))))
            }
        }

        return context.makeImage()
    }
}

struct ShibaStaticFallbackView: View {
    var body: some View {
        if let image = ShibaStaticFallback.seatedImage {
            Image(decorative: image, scale: 1)
                .resizable()
                .scaledToFit()
                .padding(.horizontal, 36)
                .padding(.top, 8)
                .padding(.bottom, 22)
        }
    }
}
