import CoreImage
import CoreImage.CIFilterBuiltins
import CoreVideo

enum Look: String, CaseIterable {
    case natural, cinema, golden, dream, moonlight, noir
    var name: String { rawValue.capitalized }
}

/// Colours and steadies the camera's pictures. Used from the tracker's work queue only.
final class Filter {
    var look = Look.natural
    private let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: CGColorSpace(name: CGColorSpace.itur_709) as Any])
    private let space = CGColorSpace(name: CGColorSpace.itur_709)!
    private var pool: CVPixelBufferPool?
    private var size = CGSize.zero

    /// The picture with the chosen look, or the untouched one if anything fails.
    func apply(_ image: CVPixelBuffer, steady: Steady.Corners? = nil) -> CVPixelBuffer {
        guard look != .natural || steady != nil, let out = blank(like: image) else { return image }
        let source = CIImage(cvPixelBuffer: image)
        CVBufferPropagateAttachments(image, out)
        var picture = source
        if let steady {
            let f = CIFilter.perspectiveTransform()
            f.inputImage = source
            f.topLeft = steady.topLeft
            f.topRight = steady.topRight
            f.bottomRight = steady.bottomRight
            f.bottomLeft = steady.bottomLeft
            picture = (f.outputImage ?? source).cropped(to: source.extent)
        }
        context.render(paint(picture).cropped(to: source.extent), to: out, bounds: source.extent, colorSpace: space)
        return out
    }

    private func blank(like image: CVPixelBuffer) -> CVPixelBuffer? {
        let now = CGSize(width: CVPixelBufferGetWidth(image), height: CVPixelBufferGetHeight(image))
        if pool == nil || now != size {
            size = now
            pool = nil
            CVPixelBufferPoolCreate(nil, nil, [
                kCVPixelBufferPixelFormatTypeKey: CVPixelBufferGetPixelFormatType(image),
                kCVPixelBufferWidthKey: Int(now.width), kCVPixelBufferHeightKey: Int(now.height),
                kCVPixelBufferIOSurfacePropertiesKey: [String: Any](),
            ] as [CFString: Any] as CFDictionary, &pool)
        }
        guard let pool else { return nil }
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        return made
    }

    private func paint(_ image: CIImage) -> CIImage {
        switch look {
        case .natural: return image
        case .cinema: // warm lights, teal shadows
            return edges(tone(tint(image, red: 1.08, green: 1, blue: 0.92, shadow: (-0.015, 0.008, 0.03)), saturation: 1.12, contrast: 1.12), 0.7)
        case .golden:
            return edges(tone(tint(image, red: 1.12, green: 1.02, blue: 0.8, shadow: (0.02, 0.005, 0)), saturation: 1.15, contrast: 1.04), 0.4)
        case .dream:
            let glow = CIFilter.bloom()
            glow.inputImage = tone(image, saturation: 1.2, contrast: 0.95).clampedToExtent()
            glow.radius = 14
            glow.intensity = 0.55
            return glow.outputImage ?? image
        case .moonlight:
            return edges(tone(tint(image, red: 0.8, green: 0.94, blue: 1.18, shadow: (0, 0.005, 0.03)), saturation: 0.75, contrast: 1.1), 0.8)
        case .noir:
            return edges(tone(image, saturation: 0, contrast: 1.2), 0.9)
        }
    }

    private func tone(_ image: CIImage, saturation: Float, contrast: Float) -> CIImage {
        let f = CIFilter.colorControls()
        f.inputImage = image
        f.saturation = saturation
        f.contrast = contrast
        f.brightness = 0
        return f.outputImage ?? image
    }

    private func tint(_ image: CIImage, red: CGFloat, green: CGFloat, blue: CGFloat, shadow: (CGFloat, CGFloat, CGFloat)) -> CIImage {
        let f = CIFilter.colorMatrix()
        f.inputImage = image
        f.rVector = CIVector(x: red, y: 0, z: 0, w: 0)
        f.gVector = CIVector(x: 0, y: green, z: 0, w: 0)
        f.bVector = CIVector(x: 0, y: 0, z: blue, w: 0)
        f.biasVector = CIVector(x: shadow.0, y: shadow.1, z: shadow.2, w: 0)
        return f.outputImage ?? image
    }

    private func edges(_ image: CIImage, _ amount: Float) -> CIImage {
        let f = CIFilter.vignette()
        f.inputImage = image
        f.intensity = amount
        f.radius = 1.6
        return f.outputImage ?? image
    }
}
