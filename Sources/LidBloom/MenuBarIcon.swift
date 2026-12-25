import AppKit

/// A vector template lets the menu bar supply its own light, dark and
/// highlighted colors. The leaf and bulb share the same paths in both states.
@MainActor
enum MenuBarIcon {
    static let on = image(filled: true)
    static let off = image(filled: false)

    private static func image(filled: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 19), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            defer { context.restoreGState() }
            let scale = rect.height / 27.56
            context.translateBy(x: rect.midX - 16 * scale, y: rect.minY - 0.38 * scale)
            context.scaleBy(x: scale, y: scale)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.setStrokeColor(CGColor(gray: 0, alpha: 1))
            func curve(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, _ x: CGFloat, _ y: CGFloat) {
                context.addCurve(to: .init(x: x, y: y), control1: .init(x: x1, y: y1), control2: .init(x: x2, y: y2))
            }
            func paint(_ width: CGFloat) {
                context.closePath()
                context.setLineWidth(width)
                context.drawPath(using: filled ? .fillStroke : .stroke)
            }
            context.move(to: .init(x: 15.82, y: 4.58))
            curve(16.06, 2.42, 17.89, 1.06, 20.04, 1.15)
            curve(19.8, 3.28, 17.98, 4.69, 15.82, 4.58)
            paint(0.89)

            context.move(to: .init(x: 15.94, y: 7.09))
            curve(15.32, 7.09, 14.8, 6.91, 14.08, 6.91)
            curve(11.13, 6.91, 9.62, 9.59, 9.62, 12.86)
            curve(9.62, 16.76, 12.12, 18.45, 12.57, 21.35)
            curve(12.69, 22.12, 13.1, 22.51, 13.96, 22.51)
            context.addLine(to: .init(x: 18.04, y: 22.51))
            curve(18.9, 22.51, 19.31, 22.12, 19.43, 21.35)
            curve(19.74, 19.35, 21.0392, 17.83688, 21.3758, 17.08712)
            context.addQuadCurve(to: .init(x: 20.9072, y: 16.06712), control: .init(x: 21.7124, y: 16.33736))
            curve(19.65109, 15.64555, 18.46803, 14.76333, 18.46803, 13.40061)
            curve(18.46803, 11.72781, 19.61, 10.6748, 21.77, 9.602)
            context.addQuadCurve(to: .init(x: 21.83, y: 8.75), control: .init(x: 22.13, y: 9.206))
            curve(20.98, 7.45, 19.48, 6.91, 17.8, 6.91)
            curve(17.08, 6.91, 16.56, 7.09, 15.94, 7.09)
            paint(1.44)

            context.setLineWidth(1.5)
            context.move(to: .init(x: 13.04, y: 25))
            context.addLine(to: .init(x: 18.96, y: 25))
            context.move(to: .init(x: 14.18, y: 27.26))
            context.addLine(to: .init(x: 17.82, y: 27.26))
            context.strokePath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = filled ? "Lid Bloom on" : "Lid Bloom off"
        return image
    }
}
