import AppKit

/// The status bar uses a monochrome template so the system can tint it for
/// light, dark and selected states. The bolt is cut out of the silhouette.
enum MiluMark {
    static func menuIcon() -> NSImage {
        let image = NSImage(size:NSSize(width:19,height:19),flipped:true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            draw(in:context)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "麋鹿闪桥"
        return image
    }

    static func draw(in context:CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setStrokeColor(CGColor(gray:0,alpha:1))
        context.setFillColor(CGColor(gray:0,alpha:1))
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineWidth(1.55)
        func p(_ x:CGFloat,_ y:CGFloat) -> CGPoint { CGPoint(x:x,y:y) }
        for mirrored in [false,true] {
            context.saveGState()
            if mirrored { context.translateBy(x:19,y:0);context.scaleBy(x:-1,y:1) }
            context.move(to:p(7.6,7.0))
            context.addQuadCurve(to:p(5.7,1.6),control:p(5.6,5.4))
            context.move(to:p(6.3,4.8))
            context.addQuadCurve(to:p(2.8,2.2),control:p(3.1,4.9))
            context.move(to:p(5.9,3.8))
            context.addQuadCurve(to:p(7.6,2.6),control:p(7.2,3.4))
            context.strokePath()
            context.move(to:p(6.4,9.2))
            context.addQuadCurve(to:p(1.2,6.8),control:p(4.3,6.4))
            context.addQuadCurve(to:p(5.2,11.3),control:p(1.3,10.8))
            context.closePath()
            context.fillPath()
            context.restoreGState()
        }
        context.move(to:p(9.5,6.2))
        context.addCurve(to:p(15.2,11.7),control1:p(13.4,6.2),control2:p(15.2,8.5))
        context.addCurve(to:p(9.5,18.1),control1:p(15.2,15.2),control2:p(12.1,18.1))
        context.addCurve(to:p(3.8,11.7),control1:p(6.9,18.1),control2:p(3.8,15.2))
        context.addCurve(to:p(9.5,6.2),control1:p(3.8,8.5),control2:p(5.6,6.2))
        context.closePath()
        context.addLines(between:[p(9.3,7.9),p(12.1,7.9),p(10.4,11.0),p(13.0,11.0),
                                 p(7.8,16.8),p(9,12.9),p(6.2,12.9)])
        context.closePath()
        context.fillPath(using:.evenOdd)
    }
}
