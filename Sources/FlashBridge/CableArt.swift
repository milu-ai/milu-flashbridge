import SwiftUI

/// Projected connector and braided lead, drawn directly at the window's scale.
struct CableArt: View {
    var linked = false
    var body: some View {
        Canvas { ctx, area in
            let k = min(area.width/430,area.height/210)
            ctx.translateBy(x:area.width-430*k,y:(area.height-210*k)/2)
            ctx.scaleBy(x:k,y:k)
            glow(&ctx,at:CGPoint(x:245,y:106),radius:225,color:Color(rgb:linked ? 0x36DFD3 : 0x5379FF).opacity(0.76))
            glow(&ctx,at:CGPoint(x:385,y:24),radius:140,color:Color(rgb:0x20BDFF).opacity(0.42))
            for i in 0..<23 {
                let t = CGFloat(i)
                var line = Path()
                line.move(to:CGPoint(x:-60,y:243-t*3))
                line.addCurve(to:CGPoint(x:455,y:-5+t*8), control1:CGPoint(x:132,y:251-t*9), control2:CGPoint(x:283-t*3,y:16-t*3))
                ctx.stroke(line,with:.linearGradient(Gradient(colors:[.clear,.white.opacity(0.20),Color.cyan.opacity(0.15)]),startPoint:.zero,endPoint:CGPoint(x:410,y:30)),lineWidth:i % 5 == 0 ? 1:0.55)
            }
            for i in 0..<72 {
                let x = CGFloat(47+i*157 % 400)
                let y = CGFloat(5 + (i*i*31 + 11*i) % 201)
                let size = CGFloat(i%5 == 0 ? 2.6:1.4)
                ctx.fill(Path(ellipseIn:CGRect(x:x,y:y,width:size,height:size)),with:.color(.white.opacity(0.2+Double(i%3)*0.12)))
            }
            ctx.drawLayer { c in
                c.addFilter(.shadow(color:Color(rgb:0x041944).opacity(0.62),radius:13,x:3,y:17))
                cable(&c)
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func glow(_ ctx: inout GraphicsContext, at point: CGPoint, radius: CGFloat, color:Color) {
        let rect = CGRect(x:point.x-radius,y:point.y-radius,width:radius*2,height:radius*2)
        ctx.fill(Path(rect),with:.radialGradient(Gradient(colors:[color,.clear]),center:point,startRadius:0,endRadius:radius))
    }

    private func cable(_ c: inout GraphicsContext) {
        // d runs along the lead, w across its face and h in the thickness axis.
        func p(_ d:CGFloat, _ w:CGFloat = 0, _ h:CGFloat = 0) -> CGPoint {
            CGPoint(x:119 + d*0.96 - w*0.70, y:60 + d*0.43 + w*0.52 + h*0.91)
        }
        func profile(_ d:CGFloat, _ w:CGFloat, _ h:CGFloat, r:CGFloat? = nil) -> Path {
            let rect = CGRect(x:-w,y:-h,width:2*w,height:2*h)
            let mid = p(d)
            return Path(roundedRect:rect,cornerRadius:r ?? h,style:.circular)
                .applying(.init(a:-0.70,b:0.52,c:0,d:0.91,tx:mid.x,ty:mid.y))
        }
        func extrusion(_ start:CGFloat,_ end:CGFloat,_ width:CGFloat,_ height:CGFloat,_ radius:CGFloat,_ stops:[UInt32],_ face:UInt32) {
            let gradient = Gradient(colors:stops.map(Color.init(rgb:)))
            let distance = width*0.75 + height*0.73
            let zero = p(start)
            let shading = GraphicsContext.Shading.linearGradient(gradient,
                startPoint:CGPoint(x:zero.x+distance*0.373,y:zero.y-distance*0.832),
                endPoint:CGPoint(x:zero.x-distance*0.373,y:zero.y+distance*0.832))
            // Tangencies of the projected rounded cross-section with the
            // extrusion axis. Two end caps and a quad form the exact hull.
            let x = 0.43 * 0.70 + 0.96 * 0.52
            let y = 0.96 * 0.91
            let norm = hypot(x,y)
            let w = width - radius + radius * x / norm
            let h = height - radius + radius * y / norm
            var side = Path()
            side.move(to:p(start,w,h))
            side.addLine(to:p(end,w,h))
            side.addLine(to:p(end,-w,-h))
            side.addLine(to:p(start,-w,-h))
            side.closeSubpath()
            c.fill(profile(end,width,height,r:radius),with:shading)
            c.fill(side,with:shading)
            let front = profile(start,width,height,r:radius)
            c.fill(front,with:.linearGradient(Gradient(colors:[Color(rgb:face),Color(rgb:face).opacity(0.56),Color(rgb:face)]),
                                               startPoint:p(start,-width),endPoint:p(start,width)))
        }
        let dark: [UInt32] = [0x8DAAE4,0x344772,0x232F4F,0x162443,0x101A33,0x0A0F24,0x405780]
        extrusion(258,408,20,20,20,dark,0x152646)
        for n in 0..<39 {
            var line = Path()
            let d = 275+CGFloat(n)*3.4
            line.move(to:p(d,-12,-14)); line.addLine(to:p(d+14,16,9))
            c.stroke(line,with:.color(.white.opacity(0.095)),lineWidth:0.9)
            var second = Path()
            second.move(to:p(d+9,-12,-14)); second.addLine(to:p(d-5,16,9))
            c.stroke(second,with:.color(.black.opacity(0.18)),lineWidth:0.95)
        }
        extrusion(223,277,28,24,22,[0xDFEEFF,0x6B89B8,0x344974,0x1A2649,0x0C1730,0x07132A,0x435881],0x223351)
        extrusion(217,231,61,33,27,[0xFBFFFF,0x9EB3D2,0x627CA8,0x41547B,0x24375F,0x0B152B,0x66B5FD],0x1E3151)
        extrusion(74,222,65,33,27,[0xF4FDFF,0xBED7FF,0x7F9ED0,0x5E7BAA,0x435B8A,0x374F80,0x2A416E,0x223761,0x142341,0x101A32,0x071127,0x203766,0x64ADFF],0x516B92)
        extrusion(71,76,64,32,26,[0xE6FCFF,0x86CCFF,0x81ABDA,0x3F5A83,0x1D3152,0x182845,0x4567A2],0x40577D)
        let face = profile(71,64,32,r:26)
        c.fill(face,with:.linearGradient(Gradient(colors:[Color(rgb:0x6682A8),Color(rgb:0x334A73),Color(rgb:0x132544)]),startPoint:p(71,-59,-22),endPoint:p(71,48,34)))
        c.stroke(face,with:.color(.white.opacity(0.55)),lineWidth:0.85)
        c.stroke(profile(71,47,18),with:.color(.black.opacity(0.38)),lineWidth:3)
        // Brushed metal tip, shadow at the collar and the two banks of contacts.
        extrusion(0,72,44,15,15,[0xD5EDFF,0xFFFFFF,0xD2DCE8,0xA5B3CA,0xB9C5D5,0xE3ECF8,0xFFFFFF,0xB1BDD0,0x79869F,0x455777,0xA9C6F3],0xD4E1F8)
        for line in 0..<48 {
            let w = CGFloat(line)-24
            var stroke = Path()
            stroke.move(to:p(1,w,-15)); stroke.addLine(to:p(71,w,-15))
            c.stroke(stroke,with:.color(line%2==0 ? .white.opacity(0.21) : .black.opacity(0.05)),lineWidth:0.5)
        }
        let inner = profile(0,40,12)
        c.fill(inner,with:.color(Color(rgb:0x081229)))
        c.stroke(profile(0,43,14.5),with:.color(.white.opacity(0.84)),lineWidth:1.6)
        c.stroke(inner,with:.color(Color(rgb:0x596C88)),lineWidth:1)
        c.drawLayer { clip in
            clip.clip(to:inner)
            clip.fill(profile(4,35,7),with:.color(Color(rgb:0x2F3C58)))
            for row in [-1,1] {
                for contact in 0..<12 {
                    var stroke = Path()
                    let x = (CGFloat(contact)-5.5)*4.4
                    stroke.move(to:p(0,x,CGFloat(row)*7.6))
                    stroke.addLine(to:p(6,x,CGFloat(row)*7.6))
                    clip.stroke(stroke,with:.color(Color(rgb:0xF7D395)),lineWidth:1.4)
                }
            }
        }
        // The badge is printed on the upper face. Project its centre, then
        // rotate a single unskewed glyph so even its arrow stays legible.
        let centre = p(150, 0, -18)
        c.drawLayer { ink in
            ink.translateBy(x:centre.x, y:centre.y)
            ink.rotate(by:.degrees(13))
            ink.addFilter(.shadow(color:Color(rgb:0x0A1F47).opacity(0.58),radius:1.2,x:0,y:1))
            var bolt = Path()
            bolt.move(to:CGPoint(x:1,y:-24))
            for point in [(14,-24),(1,-5),(15,-5),(-10,19),(-1,2),(-14,2)] {
                bolt.addLine(to:CGPoint(x:point.0,y:point.1))
            }
            bolt.closeSubpath()
            let frost = GraphicsContext.Shading.linearGradient(
                Gradient(colors:[.white,Color(rgb:0xDAEFFF)]),
                startPoint:CGPoint(x:0,y:-24),endPoint:CGPoint(x:0,y:24))
            ink.fill(bolt,with:frost)
            ink.stroke(bolt,with:frost,style:StrokeStyle(lineWidth:1.1,lineJoin:.round))
            var arrow = Path()
            arrow.move(to:CGPoint(x:-15,y:10))
            arrow.addLine(to:CGPoint(x:-15,y:24))
            arrow.addLine(to:CGPoint(x:-1,y:23))
            ink.stroke(arrow,with:frost,style:StrokeStyle(lineWidth:3.2,lineCap:.round,lineJoin:.round))
        }
        glow(&c,at:p(2,-28,-13),radius:16,color:.white.opacity(0.65))
    }
}
