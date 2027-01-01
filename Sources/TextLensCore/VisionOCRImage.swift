import Accelerate
import CoreGraphics
import ImageIO

struct VisionOCRImage {
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private static let unitRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    private static let unchangedAlpha = (0...255).map(UInt8.init)
    private static let padding = 12
    private static let maximumContentSize = 2400 - 2 * padding

    let image: CGImage
    let orientation: CGImagePropertyOrientation
    private let contentBounds: CGRect

    init(image: CGImage, orientation: CGImagePropertyOrientation = .up) {
        self.init(image: image, orientation: orientation, contentBounds: Self.unitRect)
    }

    private init(image: CGImage, orientation: CGImagePropertyOrientation, contentBounds: CGRect) {
        self.image = image
        self.orientation = orientation
        self.contentBounds = contentBounds
    }

    private var rotation: (transform: CGAffineTransform, width: Int, height: Int) {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        switch orientation {
        case .up:
            return (.identity, image.width, image.height)
        case .upMirrored:
            return (CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: width, ty: 0), image.width, image.height)
        case .down:
            return (CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: width, ty: height), image.width, image.height)
        case .downMirrored:
            return (CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: height), image.width, image.height)
        case .leftMirrored:
            return (CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: height, ty: width), image.height, image.width)
        case .right:
            return (CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: width), image.height, image.width)
        case .rightMirrored:
            return (CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0), image.height, image.width)
        case .left:
            return (CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: height, ty: 0), image.height, image.width)
        @unknown default:
            return (.identity, image.width, image.height)
        }
    }

    var isTightCrop: Bool {
        rotation.height <= 40 && rotation.width < Self.maximumContentSize
    }

    func needsLargerText(_ result: VisionOCRResult) -> Bool {
        if hasSmallText(result) { return true }
        // A short crop with space above or below the detected line may contain
        // another, smaller line. Keep the recovery pass for those selections.
        return rotation.height <= 96 && !result.lines.contains { $0.bounds.height >= 0.5 }
    }

    func hasSmallText(_ result: VisionOCRResult) -> Bool {
        let height = CGFloat(rotation.height)
        return result.lines.contains { $0.bounds.height * height < 18 }
    }

    func prepared(enhanceContrast: Bool) -> Self? {
        let rotation = rotation
        let padding = Self.padding
        let longestSide = max(rotation.width, rotation.height)
        let scale = min(3, Double(Self.maximumContentSize) / Double(longestSide))
        guard scale > 1 || enhanceContrast else { return nil }
        let width = max(1, Int((Double(rotation.width) * scale).rounded()))
        let height = max(1, Int((Double(rotation.height) * scale).rounded()))
        guard let prepared = render(width: width, height: height, padding: padding, enhanceContrast: enhanceContrast)
        else { return nil }

        return Self(
            image: prepared,
            orientation: .up,
            contentBounds: CGRect(
                x: Double(padding) / Double(prepared.width),
                y: Double(padding) / Double(prepared.height),
                width: Double(width) / Double(prepared.width),
                height: Double(height) / Double(prepared.height)
            )
        )
    }

    func originalBounds(for bounds: CGRect) -> CGRect? {
        let clipped = bounds.intersection(contentBounds)
        guard !clipped.isEmpty else { return nil }
        if contentBounds == Self.unitRect { return clipped }

        return CGRect(
            x: (clipped.minX - contentBounds.minX) / contentBounds.width,
            y: (clipped.minY - contentBounds.minY) / contentBounds.height,
            width: clipped.width / contentBounds.width,
            height: clipped.height / contentBounds.height
        )
    }

    private func render(width: Int, height: Int, padding: Int, enhanceContrast: Bool) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: width + 2 * padding, height: height + 2 * padding, bitsPerComponent: 8,
            bytesPerRow: 0, space: Self.colorSpace,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        ), let data = context.data else { return nil }

        let rotation = rotation
        context.interpolationQuality = .high
        context.saveGState()
        context.translateBy(x: CGFloat(padding), y: CGFloat(padding))
        context.scaleBy(x: CGFloat(width) / CGFloat(rotation.width), y: CGFloat(height) / CGFloat(rotation.height))
        context.concatenate(rotation.transform)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.restoreGState()

        // Sample the corners so the border matches light and dark captures.
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        let top = padding * context.bytesPerRow
        let bottom = (padding + height - 1) * context.bytesPerRow
        let left = padding * 4
        let right = (padding + width - 1) * 4
        let corners = [top + left, top + right, bottom + left, bottom + right]
        let alpha = corners.reduce(0) { $0 + Int(bytes[$1]) }
        let color: [CGFloat] = (1...3).map { channel in
            guard alpha > 0 else { return 1 }
            return CGFloat(corners.reduce(0) { $0 + Int(bytes[$1 + channel]) }) / CGFloat(alpha)
        }
        context.setBlendMode(.destinationOver)
        context.setFillColor(red: color[0], green: color[1], blue: color[2], alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))

        if enhanceContrast {
            var buffer = vImage_Buffer(
                data: data, height: vImagePixelCount(context.height),
                width: vImagePixelCount(context.width), rowBytes: context.bytesPerRow
            )
            var source = buffer
            let gain = contrastGain(in: context, bytes: bytes, background: color)
            let tables = color.map { component in
                let background = component * 255
                return (0...255).map {
                    UInt8(clamping: Int(((CGFloat($0) - background) * gain + background).rounded()))
                }
            }
            vImageTableLookUp_ARGB8888(
                &source, &buffer, Self.unchangedAlpha, tables[0], tables[1], tables[2], vImage_Flags(kvImageNoFlags)
            )
        }
        return context.makeImage()
    }

    private func contrastGain(in context: CGContext, bytes: UnsafePointer<UInt8>, background: [CGFloat]) -> CGFloat {
        let standardGain: CGFloat = 1.45
        guard isTightCrop else { return standardGain }

        // Only boost faint text when the whole strip has little contrast. Stop
        // scanning as soon as any channel already has enough range.
        let targetRange: CGFloat = 96
        let threshold = Int(targetRange / standardGain)
        let red = Int(background[0] * 255)
        let green = Int(background[1] * 255)
        let blue = Int(background[2] * 255)
        var difference = 0
        for y in 0..<context.height {
            let row = bytes + y * context.bytesPerRow
            for x in stride(from: 0, to: context.width * 4, by: 4) {
                difference = max(
                    difference, abs(Int(row[x + 1]) - red),
                    abs(Int(row[x + 2]) - green), abs(Int(row[x + 3]) - blue)
                )
                if difference >= threshold { return standardGain }
            }
        }
        // Cap amplification so near-uniform backgrounds don't turn into strong noise.
        return min(8, targetRange / CGFloat(max(1, difference)))
    }
}
