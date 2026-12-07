import AppKit

enum BrandIcon {
    // Geometry in the coordinate space of the supplied Logo artwork, with Y measured downwards.
    private static let canvas = CGRect(x: 0, y: 0, width: 1024, height: 1024)
    private static let artwork = CGRect(x: 219, y: 206, width: 598, height: 596)
    private static let window = CGPath(
        roundedRect: CGRect(x: 219, y: 262, width: 540, height: 540),
        cornerWidth: 96, cornerHeight: 96, transform: nil
    )
    private static let dot = CGRect(x: 325, y: 345, width: 54, height: 54)
    private static let green = CGColor(red: 0, green: 222 / 255.0, blue: 106 / 255.0, alpha: 1)
    private static let gold = CGColor(red: 241 / 255.0, green: 190 / 255.0, blue: 69 / 255.0, alpha: 1)
    private static let yellow = CGColor(red: 1, green: 251 / 255.0, blue: 6 / 255.0, alpha: 1)
    private static let white = CGColor(gray: 1, alpha: 1)
    private static let black = CGColor(gray: 0, alpha: 1)

    private static let outline: CGPath = {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 451, y: 219))
        path.addLine(to: CGPoint(x: 681, y: 219))
        path.addCurve(to: CGPoint(x: 804, y: 342),
                      control1: CGPoint(x: 749, y: 219), control2: CGPoint(x: 804, y: 274))
        path.addLine(to: CGPoint(x: 804, y: 546))
        return path
    }()

    private static let cursor: CGPath = {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 397, y: 408))
        path.addLine(to: CGPoint(x: 626, y: 539))
        path.addQuadCurve(to: CGPoint(x: 624, y: 555), control: CGPoint(x: 638, y: 549))
        path.addLine(to: CGPoint(x: 552, y: 577))
        path.addQuadCurve(to: CGPoint(x: 547, y: 590), control: CGPoint(x: 541, y: 581))
        path.addLine(to: CGPoint(x: 611, y: 681))
        path.addQuadCurve(to: CGPoint(x: 610, y: 695), control: CGPoint(x: 618, y: 690))
        path.addLine(to: CGPoint(x: 584, y: 714))
        path.addQuadCurve(to: CGPoint(x: 570, y: 712), control: CGPoint(x: 575, y: 720))
        path.addLine(to: CGPoint(x: 505, y: 617))
        path.addQuadCurve(to: CGPoint(x: 492, y: 615), control: CGPoint(x: 500, y: 608))
        path.addLine(to: CGPoint(x: 445, y: 665))
        path.addQuadCurve(to: CGPoint(x: 429, y: 661), control: CGPoint(x: 433, y: 675))
        path.addLine(to: CGPoint(x: 384, y: 419))
        path.addQuadCurve(to: CGPoint(x: 397, y: 408), control: CGPoint(x: 382, y: 403))
        path.closeSubpath()
        return path
    }()

    static let headerImage: NSImage = {
        // Use the same original artwork included in the Dock and Finder icon.
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let image = NSImage(contentsOf: url) { return image }
        return NSImage(size: CGSize(width: 36, height: 36), flipped: false) { bounds in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            draw(in: bounds, context: context, monochrome: false)
            return true
        }
    }()

    static let menuBarImage: NSImage = {
        let image = NSImage(size: CGSize(width: 18, height: 18), flipped: false) { bounds in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            draw(in: bounds.insetBy(dx: 1, dy: 1), context: context, monochrome: true)
            return true
        }
        image.isTemplate = true
        return image
    }()

    private static func draw(in bounds: CGRect, context: CGContext, monochrome: Bool) {
        let source = monochrome ? artwork : canvas
        let scale = min(bounds.width / source.width, bounds.height / source.height)
        context.saveGState()
        context.translateBy(x: bounds.midX, y: bounds.midY)
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -source.midX, y: -source.midY)

        if !monochrome {
            context.setFillColor(white)
            context.addPath(CGPath(roundedRect: canvas, cornerWidth: 190, cornerHeight: 190, transform: nil))
            context.fillPath()
        }
        context.setStrokeColor(monochrome ? black : gold)
        context.setLineCap(.round)
        context.setLineWidth(monochrome ? 39 : 26)
        context.addPath(outline)
        context.strokePath()

        context.setFillColor(monochrome ? black : green)
        context.addPath(window)
        if monochrome {
            // Keep the cursor and the gap around the dot legible after the system tints the image.
            context.addPath(cursor)
            context.addEllipse(in: dot.insetBy(dx: -24, dy: -24))
            context.fillPath(using: .evenOdd)
        } else {
            context.fillPath()
            context.setFillColor(white)
            context.addPath(cursor)
            context.fillPath()
        }
        context.setFillColor(monochrome ? black : yellow)
        context.fillEllipse(in: dot)
        context.restoreGState()
    }
}
