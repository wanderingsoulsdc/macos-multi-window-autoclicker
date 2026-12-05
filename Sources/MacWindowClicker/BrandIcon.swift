import AppKit

enum BrandIcon {
    private static let artboard = CGRect(x: 0, y: 0, width: 36, height: 36)
    private static let teal = CGColor(red: 0.075, green: 0.455, blue: 0.373, alpha: 1)
    private static let gold = CGColor(red: 1, green: 0.81, blue: 0.47, alpha: 1)

    static let headerImage = NSImage(size: artboard.size, flipped: false) { bounds in
        guard let context = NSGraphicsContext.current?.cgContext else { return false }
        drawTile(in: bounds, context: context)
        return true
    }

    static let menuBarImage: NSImage = {
        let image = NSImage(size: CGSize(width: 18, height: 18), flipped: false) { bounds in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let scale = min(bounds.width, bounds.height) / 27
            context.saveGState()
            context.translateBy(x: bounds.midX - artboard.midX * scale, y: bounds.midY - artboard.midY * scale)
            context.scaleBy(x: scale, y: scale)
            drawMark(in: context, monochrome: true)
            context.restoreGState()
            return true
        }
        image.isTemplate = true
        return image
    }()

    static func appIcon(pixels: Int) -> CGImage? {
        guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let margin = CGFloat(pixels) * 0.06
        let bounds = CGRect(x: 0, y: 0, width: pixels, height: pixels).insetBy(dx: margin, dy: margin)
        drawTile(in: bounds, context: context)
        return context.makeImage()
    }

    private static func drawTile(in bounds: CGRect, context: CGContext) {
        context.saveGState()
        context.translateBy(x: bounds.minX, y: bounds.minY)
        context.scaleBy(x: bounds.width / artboard.width, y: bounds.height / artboard.height)
        context.setFillColor(teal)
        context.addPath(rounded(artboard, radius: 9))
        context.fillPath()
        drawMark(in: context, monochrome: false)
        context.restoreGState()
    }

    private static func drawMark(in context: CGContext, monochrome: Bool) {
        let back = CGRect(x: 13.4, y: 15.9, width: 15.6, height: 11.7)
        let front = CGRect(x: 7.1, y: 9.7, width: 16.1, height: 12.4)
        let dot = CGRect(x: 22.5, y: 8.1, width: 6.6, height: 6.6)
        let color = monochrome ? CGColor(gray: 0, alpha: 1) : CGColor(gray: 1, alpha: 1)

        context.saveGState()
        if monochrome {
            // Preserve a clear edge around the click point when the system tints the silhouette.
            exclude(CGPath(ellipseIn: dot.insetBy(dx: -0.9, dy: -0.9), transform: nil), in: context)
        }
        context.saveGState()
        exclude(rounded(front.insetBy(dx: -0.6, dy: -0.6), radius: 3.4), in: context)
        context.setAlpha(monochrome ? 1 : 0.64)
        strokeWindow(back, color: color, width: monochrome ? 1.8 : 1.45, in: context)
        context.restoreGState()
        strokeWindow(front, color: color, width: monochrome ? 1.8 : 1.6, in: context)
        context.restoreGState()

        context.setFillColor(monochrome ? color : gold)
        context.fillEllipse(in: dot)
    }

    private static func strokeWindow(_ rect: CGRect, color: CGColor, width: CGFloat, in context: CGContext) {
        context.setStrokeColor(color)
        context.setLineWidth(width)
        context.setLineCap(.round)
        context.addPath(rounded(rect, radius: 2.65))
        context.strokePath()
        context.setLineWidth(width * 0.78)
        context.move(to: CGPoint(x: rect.minX + 2.6, y: rect.maxY - 3.55))
        context.addLine(to: CGPoint(x: rect.maxX - 2.6, y: rect.maxY - 3.55))
        context.strokePath()
    }

    private static func rounded(_ rect: CGRect, radius: CGFloat) -> CGPath {
        CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    private static func exclude(_ shape: CGPath, in context: CGContext) {
        let mask = CGMutablePath()
        mask.addRect(artboard)
        mask.addPath(shape)
        context.addPath(mask)
        context.clip(using: .evenOdd)
    }
}
