import Vision

struct VisionOCRResult {
    private static let reliableConfidence: VNConfidence = 0.8

    struct Line {
        let text: String
        let confidence: VNConfidence
        let bounds: CGRect

        func overlaps(_ other: Self) -> Bool {
            let intersection = bounds.intersection(other.bounds)
            return !intersection.isEmpty
                && intersection.width >= min(bounds.width, other.bounds.width) / 2
                && intersection.height >= min(bounds.height, other.bounds.height) / 2
        }

        func comesBefore(_ other: Self) -> Bool {
            let verticalOverlap = min(bounds.maxY, other.bounds.maxY) - max(bounds.minY, other.bounds.minY)
            if verticalOverlap >= min(bounds.height, other.bounds.height) / 2 {
                return bounds.minX < other.bounds.minX
            }
            return bounds.midY > other.bounds.midY
        }
    }

    let lines: [Line]

    var text: String {
        VisionTextRecognizer.formatRecognizedLines(lines.map(\.text))
    }

    var isReliable: Bool {
        !lines.isEmpty && lines.allSatisfy { $0.confidence >= Self.reliableConfidence }
    }

    func labelText(expectedCount: Int) -> String? {
        guard isReliable else { return nil }
        let labels = lines.sorted { $0.bounds.minX < $1.bounds.minX }
            .map(\.text).joined().filter { !$0.isWhitespace }
        guard labels.count == expectedCount, labels.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        return labels
    }

    func merging(_ retry: Self) -> Self {
        if lines.isEmpty { return retry }

        var merged = lines
        for candidate in retry.lines {
            let matches = merged.indices.filter { merged[$0].overlaps(candidate) }
            if matches.isEmpty {
                guard candidate.confidence >= Self.reliableConfidence else { continue }
                let index = merged.firstIndex(where: { candidate.comesBefore($0) }) ?? merged.endIndex
                merged.insert(candidate, at: index)
            } else if matches.count == 1, let index = matches.first {
                let original = merged[index]
                // Crops and contrast can make Vision return a confident fragment of a longer line.
                let overlap = candidate.bounds.intersection(original.bounds)
                let coversOriginal = overlap.width >= original.bounds.width * 0.8
                let retainsText = Double(candidate.text.count) >= Double(original.text.count) * 0.8
                if coversOriginal && retainsText && candidate.confidence > original.confidence + 0.03 {
                    merged[index] = candidate
                }
            }
        }
        return Self(lines: merged)
    }
}
