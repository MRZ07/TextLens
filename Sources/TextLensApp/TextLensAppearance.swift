import SwiftUI

struct TextLensWindowBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Color(nsColor: .windowBackgroundColor)
            .overlay(alignment: .topLeading) {
                if !reduceTransparency {
                    RadialGradient(
                        colors: [Color.accentColor.opacity(0.12), .clear],
                        center: .topLeading,
                        startRadius: 10,
                        endRadius: 420
                    )
                    .frame(height: 270)
                    .allowsHitTesting(false)
                }
            }
    }
}

extension View {
    @ViewBuilder
    func textLensGlass<S: InsettableShape>(in shape: S, tint: Color? = nil) -> some View {
        if #available(macOS 26, *) {
            glassEffect(tint.map { Glass.regular.tint($0) } ?? .regular, in: shape)
        } else {
            background {
                shape.fill(.regularMaterial)
                    .overlay {
                        if let tint { shape.fill(tint) }
                    }
            }
        }
    }

    @ViewBuilder
    func textLensAction(prominent: Bool = false) -> some View {
        if #available(macOS 26, *) {
            if prominent {
                buttonStyle(.glassProminent)
            } else {
                buttonStyle(.glass)
            }
        } else if prominent {
            buttonStyle(.borderedProminent)
        } else {
            buttonStyle(.bordered)
        }
    }
}
