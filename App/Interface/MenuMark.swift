import AppKit

extension Product {
    /// A single-weight silhouette for the status bar. The system handles
    /// menu highlighting, tinted desktops and light/dark appearances.
    @MainActor static let menuMark: NSImage = {
        let image = NSImage(size: NSSize(width: 21, height: 18), flipped: true) { _ in
            NSColor.black.setStroke()
            NSColor.black.setFill()
            let outline = NSBezierPath()
            outline.move(to: .init(x: 3.6, y: 7.2))
            outline.curve(to: .init(x: 6.4, y: 3.4), controlPoint1: .init(x: 0, y: 2.7), controlPoint2: .init(x: 4, y: -0.4))
            outline.curve(to: .init(x: 11.3, y: 3.2), controlPoint1: .init(x: 7.8, y: 2.9), controlPoint2: .init(x: 9, y: 2.7))
            outline.curve(to: .init(x: 14.6, y: 5.1), controlPoint1: .init(x: 13.4, y: -0.8), controlPoint2: .init(x: 17.5, y: 1.9))
            outline.curve(to: .init(x: 19.3, y: 11.1), controlPoint1: .init(x: 17.6, y: 6.7), controlPoint2: .init(x: 19.3, y: 8.1))
            outline.curve(to: .init(x: 14.8, y: 15.7), controlPoint1: .init(x: 19.3, y: 14.1), controlPoint2: .init(x: 17.7, y: 15.7))
            outline.line(to: .init(x: 6.5, y: 15.7))
            outline.curve(to: .init(x: 3.6, y: 7.2), controlPoint1: .init(x: 1.8, y: 15.7), controlPoint2: .init(x: 0.9, y: 11.5))
            outline.close()
            outline.lineWidth = 1.55
            outline.lineJoinStyle = .round
            outline.stroke()
            let nose = NSBezierPath(roundedRect: NSRect(x: 10, y: 8, width: 8.3, height: 6.45), xRadius: 3, yRadius: 3)
            nose.fill()
            for center in [CGPoint(x: 6.6, y: 7.9), CGPoint(x: 12.4, y: 5.7)] {
                NSBezierPath(ovalIn: NSRect(x: center.x - 1, y: center.y - 1, width: 2, height: 2)).fill()
            }
            NSGraphicsContext.current?.cgContext.setBlendMode(.clear)
            for x in [12.1, 15.4] { NSBezierPath(ovalIn: NSRect(x: x, y: 9.5, width: 1.35, height: 1.6)).fill() }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = Product.name
        return image
    }()
}
