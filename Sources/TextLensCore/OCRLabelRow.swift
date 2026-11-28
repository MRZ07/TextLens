import CoreGraphics
import Foundation

/// Reassembles a shallow row of framed, single-character labels into one OCR line.
struct OCRLabelRow {
    private let width: Int
    private let height: Int
    private let pixels: [UInt8]

    init?(image: CGImage) {
        let width = image.width
        let height = image.height
        guard (24...240).contains(height), width >= 3 * height, width <= 2048 else { return nil }
        var pixels = [UInt8](repeating: 255, count: width * height)
        let rendered = pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard rendered else { return nil }
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    func prepared() -> (image: CGImage, labelCount: Int)? {
        // The upper percentile ignores short dark strokes while keeping the full-height gutters.
        let middle = height / 4 ..< height * 7 / 8
        let columns = (0..<width).map { x in percentile(middle.map { pixels[$0 * width + x] }, 4, of: 5) }
        let threshold = Int(percentile(columns, 3, of: 4)) - 32
        let gutters = (0..<width).split(whereSeparator: { columns[$0] > threshold })
            .filter { $0.count >= max(2, height / 32) }
            .map { $0.startIndex..<$0.endIndex }
        let spacings = zip(gutters, gutters.dropFirst()).map { $1.lowerBound - $0.upperBound }
        guard spacings.count >= 2, let smallest = spacings.min(), let largest = spacings.max(),
              smallest >= height / 2, largest * 3 <= smallest * 4 else { return nil }

        let top = (0..<height / 3).first { y in
            percentile(Array(pixels[y * width ..< (y + 1) * width]), 1, of: 2) > threshold
        }
        guard let top, top >= 2 else { return nil }

        let starts = [0] + gutters.map(\.upperBound)
        let ends = gutters.map(\.lowerBound) + [width]
        let cells = zip(starts, ends).compactMap { start, end in
            end - start >= height / 2 ? (start + 2)..<(end - 2) : nil
        }
        guard (3...16).contains(cells.count) else { return nil }
        let labels = cells.compactMap { label(in: $0, rows: top..<height) }
        guard labels.count == cells.count,
              let shortest = labels.map(\.bounds.height).min(),
              let tallest = labels.map(\.bounds.height).max(), tallest * 2 <= shortest * 3,
              let highest = labels.map(\.bounds.minY).min(),
              let lowest = labels.map(\.bounds.minY).max(), lowest - highest <= height / 6,
              let image = assemble(labels: labels, labelHeight: tallest) else { return nil }
        return (image, labels.count)
    }

    private struct Bounds {
        var minX: Int
        var minY: Int
        var maxX: Int
        var maxY: Int

        var width: Int { maxX - minX + 1 }
        var height: Int { maxY - minY + 1 }
    }

    private struct Label {
        let bounds: Bounds
        let background: Int
    }

    private func label(in columns: Range<Int>, rows: Range<Int>) -> Label? {
        let values = rows.flatMap { y in columns.map { pixels[y * width + $0] } }
        let background = Int(percentile(values, 3, of: 4))
        let threshold = background - 32
        var ink = Set(rows.flatMap { y in
            columns.map { y * width + $0 }.filter { pixels[$0] <= threshold }
        })
        var components: [Bounds] = []

        while let seed = ink.popFirst() {
            let seedX = seed % width
            let seedY = seed / width
            var bounds = Bounds(minX: seedX, minY: seedY, maxX: seedX, maxY: seedY)
            var pending = [seed]
            while let pixel = pending.popLast() {
                let x = pixel % width
                let y = pixel / width
                bounds.minX = min(bounds.minX, x)
                bounds.maxX = max(bounds.maxX, x)
                bounds.minY = min(bounds.minY, y)
                bounds.maxY = max(bounds.maxY, y)
                for row in max(rows.lowerBound, y - 1)...min(rows.upperBound - 1, y + 1) {
                    for column in max(columns.lowerBound, x - 1)...min(columns.upperBound - 1, x + 1) {
                        let neighbour = row * width + column
                        if ink.remove(neighbour) != nil { pending.append(neighbour) }
                    }
                }
            }
            if bounds.minX > columns.lowerBound, bounds.maxX < columns.upperBound - 1,
               bounds.minY > rows.lowerBound, bounds.maxY < rows.upperBound - 1,
               bounds.width >= 2, bounds.width <= bounds.height * 2,
               bounds.height >= height / 5, bounds.height <= height * 2 / 3 {
                components.append(bounds)
            }
        }

        guard let main = components.max(by: { $0.height < $1.height }),
              components.filter({ $0.height * 4 >= main.height * 3 }).count == 1 else { return nil }
        return Label(bounds: main, background: background)
    }

    private func assemble(labels: [Label], labelHeight: Int) -> CGImage? {
        let margin = max(6, labelHeight / 4)
        let spacing = max(2, labelHeight / 8)
        let lineWidth = 2 * margin + labels.reduce(0) { $0 + $1.bounds.width } + (labels.count - 1) * spacing
        let lineHeight = labelHeight + 2 * margin
        let scale = max(1, min(3, 80 / labelHeight))
        let outputWidth = lineWidth * scale
        let outputHeight = lineHeight * scale
        var output = [UInt8](repeating: 255, count: outputWidth * outputHeight)
        var left = margin
        for label in labels {
            let bounds = label.bounds
            let top = lineHeight - margin - bounds.height
            for y in 0..<(bounds.height * scale) {
                for x in 0..<(bounds.width * scale) {
                    let source = (bounds.minY + y / scale) * width + bounds.minX + x / scale
                    let adjusted = (Int(pixels[source]) - label.background + 95) * 255 / 90
                    output[(top * scale + y) * outputWidth + left * scale + x] = UInt8(clamping: adjusted)
                }
            }
            left += bounds.width + spacing
        }
        guard let data = CGDataProvider(data: Data(output) as CFData) else { return nil }
        return CGImage(
            width: outputWidth, height: outputHeight, bitsPerComponent: 8, bitsPerPixel: 8,
            bytesPerRow: outputWidth, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }

    private func percentile(_ values: [UInt8], _ numerator: Int, of denominator: Int) -> UInt8 {
        values.sorted()[(values.count - 1) * numerator / denominator]
    }
}
