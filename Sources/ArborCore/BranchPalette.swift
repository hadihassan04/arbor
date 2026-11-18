/// Colours for branches of the folder graph, as sRGB components (0…1).
/// Branch 0 is the root's own neutral accent; branches 1… cycle through hues.
public enum BranchPalette {
    public struct RGB: Hashable, Sendable {
        public let r: Double, g: Double, b: Double
    }

    public static let colors: [RGB] = [
        RGB(r: 0.25, g: 0.52, b: 0.96), // blue (root accent)
        RGB(r: 0.78, g: 0.30, b: 0.86), // magenta
        RGB(r: 0.20, g: 0.70, b: 0.55), // teal
        RGB(r: 0.95, g: 0.55, b: 0.15), // orange
        RGB(r: 0.40, g: 0.45, b: 0.95), // indigo
        RGB(r: 0.90, g: 0.30, b: 0.35), // red
        RGB(r: 0.55, g: 0.75, b: 0.20), // lime
        RGB(r: 0.15, g: 0.70, b: 0.85), // cyan
        RGB(r: 0.85, g: 0.70, b: 0.10), // yellow
    ]

    public static func color(for branch: Int) -> RGB {
        guard branch > 0 else { return colors[0] }
        let n = colors.count - 1
        return colors[1 + (branch - 1) % n]
    }
}
