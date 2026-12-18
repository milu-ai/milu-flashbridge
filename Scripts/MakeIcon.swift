import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// Milu's portrait is built from original paths in 1024-point, top-left
// coordinates. Render each size separately so the smallest mark stays clear.
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
let space = CGColorSpace(name:CGColorSpace.sRGB)!
func color(_ n:Int,_ alpha:CGFloat = 1) -> CGColor {
    CGColor(red:CGFloat(n>>16&255)/255,green:CGFloat(n>>8&255)/255,blue:CGFloat(n&255)/255,alpha:alpha)
}
func p(_ x:CGFloat,_ y:CGFloat) -> CGPoint { CGPoint(x:x,y:y) }
func oval(_ x:CGFloat,_ y:CGFloat,_ rx:CGFloat,_ ry:CGFloat) -> CGPath {
    CGPath(ellipseIn:CGRect(x:x-rx,y:y-ry,width:2*rx,height:2*ry),transform:nil)
}

func draw(size:Int) -> CGImage {
    let N = max(512,size*2)
    let ctx = CGContext(data:nil,width:N,height:N,bitsPerComponent:8,bytesPerRow:0,space:space,
                        bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.translateBy(x:0,y:CGFloat(N))
    let scale = CGFloat(N)/1024
    ctx.scaleBy(x:scale,y:-scale)
    let small = size <= 32
    func state(_ body:()->Void) { ctx.saveGState();body();ctx.restoreGState() }
    func shape(_ draw:(CGMutablePath)->Void) -> CGPath {
        let path = CGMutablePath();draw(path);path.closeSubpath();return path
    }
    func paint(_ path:CGPath,_ c:CGColor) { ctx.addPath(path);ctx.setFillColor(c);ctx.fillPath() }
    func line(_ path:CGPath,_ c:CGColor,_ width:CGFloat) {
        ctx.addPath(path);ctx.setLineWidth(width);ctx.setLineCap(.round);ctx.setLineJoin(.round);ctx.setStrokeColor(c);ctx.strokePath()
    }
    func gradient(_ path:CGPath,_ tints:[CGColor],_ start:CGPoint,_ end:CGPoint) {
        state {
            ctx.addPath(path);ctx.clip()
            let ramp = CGGradient(colorsSpace:space,colors:tints as CFArray,locations:nil)!
            ctx.drawLinearGradient(ramp,start:start,end:end,options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
        }
    }
    func light(_ path:CGPath,_ center:CGPoint,_ rx:CGFloat,_ ry:CGFloat,_ tints:[CGColor]) {
        state {
            ctx.addPath(path);ctx.clip();ctx.translateBy(x:center.x,y:center.y);ctx.scaleBy(x:rx,y:ry)
            let ramp = CGGradient(colorsSpace:space,colors:tints as CFArray,locations:nil)!
            ctx.drawRadialGradient(ramp,startCenter:.zero,startRadius:0,endCenter:.zero,endRadius:1,options:.drawsAfterEndLocation)
        }
    }
    func shadow(_ path:CGPath,_ tint:CGColor,_ x:CGFloat,_ y:CGFloat,_ blur:CGFloat) {
        state {
            ctx.setShadow(offset:CGSize(width:x*scale,height:-y*scale),blur:blur*scale,color:tint)
            paint(path,tint)
        }
    }
    func pair(_ body:(Bool)->Void) {
        for right in [false,true] { state {
            if right { ctx.translateBy(x:924,y:0);ctx.scaleBy(x:-1,y:1) }
            body(right)
        } }
    }

    let tile = shape { q in
        q.move(to:p(512,99))
        q.addCurve(to:p(925,512),control1:p(878,99),control2:p(925,146))
        q.addCurve(to:p(512,925),control1:p(925,878),control2:p(878,925))
        q.addCurve(to:p(99,512),control1:p(146,925),control2:p(99,878))
        q.addCurve(to:p(512,99),control1:p(99,146),control2:p(146,99))
    }
    shadow(tile,color(0x122041,0.37),1,14,23)
    gradient(tile,[color(0x78F2FF),color(0x177FF7),color(0x2742CF),color(0x351B95)],p(363,100),p(605,936))
    light(tile,p(222,345),460,440,[color(0x00FFFF,0.46),color(0x4DCBFF,0)])
    light(tile,p(915,673),368,537,[color(0x7380FF,0.85),color(0x715AFF,0)])
    ctx.saveGState();ctx.addPath(tile);ctx.clip()

    let coat = shape { q in
        q.move(to:p(220,990))
        q.addCurve(to:p(466,677),control1:p(235,785),control2:p(372,686))
        q.addCurve(to:p(708,990),control1:p(596,687),control2:p(697,820))
    }
    shadow(coat,color(0x1A104C,0.42),18,0,35)
    light(coat,p(383,832),313,193,[color(0xFFC474),color(0xDB6733),color(0x8C342B)])
    let bib = shape { q in
        q.move(to:p(350,747));q.addQuadCurve(to:p(319,908),control:p(380,862))
        q.addQuadCurve(to:p(365,883),control:p(343,903))
        q.addLine(to:p(338,970));q.addLine(to:p(599,970));q.addLine(to:p(575,884))
        q.addLine(to:p(613,908));q.addQuadCurve(to:p(578,736),control:p(549,808))
    }
    gradient(bib,[color(0xFFBB70),color(0xFFF2D7),color(0xFFD5A4)],p(452,739),p(462,934))

    // Branches taper into the crown. Warm highlights follow the outer edge.
    pair { right in
        let horn = shape { q in
            q.move(to:p(333,406))
            q.addCurve(to:p(231,233),control1:p(254,375),control2:p(219,314))
            q.addCurve(to:p(282,241),control1:p(236,193),control2:p(277,192))
            q.addCurve(to:p(317,303),control1:p(285,270),control2:p(292,287))
            q.addCurve(to:p(303,188),control1:p(313,264),control2:p(300,222))
            q.addCurve(to:p(353,193),control1:p(306,154),control2:p(350,155))
            q.addLine(to:p(363,248))
            q.addQuadCurve(to:p(392,226),control:p(379,248))
            q.addCurve(to:p(423,249),control1:p(409,205),control2:p(437,227))
            q.addQuadCurve(to:p(369,301),control:p(405,293))
            q.addQuadCurve(to:p(394,388),control:p(371,342))
        }
        shadow(horn,color(0x1A1B72,0.42),8,18,20)
        light(horn,p(314,197),160,205,[color(0xC86A46),color(0x863929),color(0x462038)])
        let glint = CGMutablePath()
        glint.move(to:p(320,195));glint.addLine(to:p(326,239))
        glint.move(to:p(247,237));glint.addQuadCurve(to:p(272,309),control:p(245,282))
        if !small { line(glint,color(0xFFD79D,0.42),10) }
        let ear = shape { q in
            q.move(to:p(345,459))
            q.addCurve(to:p(161,350),control1:p(314,382),control2:p(227,345))
            q.addQuadCurve(to:p(143,373),control:p(138,350))
            q.addCurve(to:p(306,540),control1:p(153,486),control2:p(212,541))
        }
        shadow(ear,color(0x181048,0.37),5,18,18)
        gradient(ear,[color(0xFFDE8D),color(0xFFAF56),color(0xB03926)],p(197,346),p(246,535))
        let pink = shape { q in
            q.move(to:p(314,469))
            q.addCurve(to:p(184,393),control1:p(268,408),control2:p(218,385))
            q.addCurve(to:p(290,505),control1:p(189,450),control2:p(230,502))
        }
        gradient(pink,[color(0x823333),color(0xFF8D6F),color(0xFFCA92)],p(253,402),p(218,508))
        if !right { line(ear,color(0xFFF4C1,0.27),5) }
    }
    // A single large, softly shaded mask remains recognizable at Dock size.
    let face = shape { q in
        q.move(to:p(462,325))
        q.addCurve(to:p(230,568),control1:p(298,325),control2:p(254,414))
        q.addCurve(to:p(288,759),control1:p(193,644),control2:p(226,722))
        q.addCurve(to:p(462,816),control1:p(339,794),control2:p(402,816))
        q.addCurve(to:p(636,759),control1:p(522,816),control2:p(585,794))
        q.addCurve(to:p(694,568),control1:p(698,722),control2:p(731,644))
        q.addCurve(to:p(462,325),control1:p(670,414),control2:p(626,325))
    }
    shadow(face,color(0x55202A,0.51),5,20,24)
    light(face,p(384,457),343,381,[color(0xFFCF7D),color(0xFFA448),color(0xEC7331),color(0xA53520)])
    light(face,p(393,385),188,131,[color(0xFFECBA,0.48),color(0xFFE3AC,0)])
    let cheeks = shape { q in
        q.move(to:p(221,606))
        q.addCurve(to:p(462,620),control1:p(296,437),control2:p(377,585))
        q.addCurve(to:p(703,606),control1:p(547,585),control2:p(628,437))
        q.addCurve(to:p(462,821),control1:p(743,738),control2:p(534,820))
        q.addCurve(to:p(221,606),control1:p(390,820),control2:p(181,738))
    }
    state {
        ctx.addPath(face);ctx.clip()
        light(cheeks,p(428,626),302,206,[color(0xFFF8E1),color(0xFFECCA),color(0xF8C08D),color(0xD7814A)])
        pair { _ in light(cheeks,p(284,677),75,58,[color(0xFF795F,0.65),color(0xFF9875,0)]) }
        line(face,color(0xFFF6C6,0.25),9)
    }
    pair { right in
        state {
            ctx.translateBy(x:379,y:409);ctx.rotate(by:-0.49)
            paint(oval(0,0,15,25),color(0xFFF4CB,0.92))
        }
        let eyebrow = CGMutablePath()
        eyebrow.move(to:p(293,520));eyebrow.addQuadCurve(to:p(352,496),control:p(309,489))
        if !small { line(eyebrow,color(0xA64B2F,0.75),13) }
        let eye = oval(339,600,small ? 44:39,small ? 59:52)
        shadow(eye,color(0xAD502B,0.4),0,4,14)
        light(eye,p(341,640),63,75,[color(0xA45324),color(0x51202A),color(0x211C2A),color(0x150E1E)])
        paint(oval(339,593,34,40),color(0x160F1B))
        paint(oval(right ? 351:327,579,14,16),color(0xFFFFFF))
        if !small { paint(oval(right ? 327:351,607,6,6),color(0xFFFFFF,0.7)) }
    }
    paint(oval(462,382,17,26),color(0xFFF6D3,0.96))
    let muzzle = oval(462,716,125,85)
    light(muzzle,p(439,684),128,128,[color(0xFFFDF2),color(0xFFF0DB),color(0xFFD6A3)])
    let smile = CGMutablePath()
    smile.move(to:p(420,733));smile.addCurve(to:p(504,733),control1:p(440,762),control2:p(484,762))
    line(smile,color(0x743326),small ? 17:12)
    let nose = shape { q in
        q.move(to:p(462,640))
        q.addCurve(to:p(516,667),control1:p(495,640),control2:p(518,645))
        q.addCurve(to:p(462,711),control1:p(514,687),control2:p(484,711))
        q.addCurve(to:p(408,667),control1:p(440,711),control2:p(410,687))
        q.addCurve(to:p(462,640),control1:p(406,645),control2:p(429,640))
    }
    shadow(nose,color(0xC68564,0.58),0,6,8)
    gradient(nose,[color(0x674043),color(0x2F1E2A),color(0x180F20)],p(433,638),p(450,706))
    if !small { paint(oval(444,655,17,6),color(0xFFF7E8,0.64)) }

    // A separate pearlescent bolt overlaps the lower-right edge of the portrait.
    ctx.saveGState()
    ctx.translateBy(x:878,y:865);ctx.scaleBy(x:0.86,y:0.88);ctx.translateBy(x:-878,y:-865)
    let bolt = shape { q in
        q.move(to:p(756,429))
        q.addLine(to:p(861,429));q.addQuadCurve(to:p(877,457),control:p(894,429))
        q.addLine(to:p(780,597));q.addLine(to:p(866,597));q.addQuadCurve(to:p(879,627),control:p(899,596))
        q.addLine(to:p(644,866));q.addQuadCurve(to:p(620,850),control:p(609,897))
        q.addLine(to:p(685,688));q.addLine(to:p(590,688))
        q.addQuadCurve(to:p(577,659),control:p(559,688))
        q.addLine(to:p(733,442));q.addQuadCurve(to:p(756,429),control:p(741,429))
    }
    shadow(bolt,color(0x59204B,0.75),-6,21,28)
    state {
        ctx.translateBy(x:1,y:10)
        line(bolt,color(0xCE671C),13)
        paint(bolt,color(0xFFA91B))
    }
    gradient(bolt,[color(0xFFFFAC),color(0xFFE738),color(0xFF9613)],p(719,420),p(743,833))
    line(bolt,color(0xFFFCE0,0.96),small ? 14:10)
    light(bolt,p(658,543),201,165,[color(0xFFFFC4,0.65),color(0xFFFCA2,0)])
    ctx.restoreGState()
    ctx.restoreGState()
    if !small {
        state {
            ctx.addPath(tile);ctx.clip()
            line(tile,color(0xC4F8FF,0.50),10)
            light(tile,p(347,56),477,152,[color(0xFFFFFF,0.48),color(0xFFFFFF,0)])
        }
    }
    let bitmap = ctx.makeImage()!
    let canvas = CGContext(data:nil,width:size,height:size,bitsPerComponent:8,bytesPerRow:0,space:space,
                           bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
    canvas.interpolationQuality = .high
    canvas.draw(bitmap,in:CGRect(x:0,y:0,width:size,height:size))
    return canvas.makeImage()!
}
for point in [16,32,128,256,512] {
    for scale in [1,2] {
        let name = "icon_\(point)x\(point)" + (scale == 1 ? "" : "@2x") + ".png"
        let destination = CGImageDestinationCreateWithURL(folder.appendingPathComponent(name) as CFURL, UTType.png.identifier as CFString,1,nil)!
        CGImageDestinationAddImage(destination,draw(size:point*scale),nil)
        precondition(CGImageDestinationFinalize(destination))
    }
}


func big(_ n:Int) -> Data {
    var v = UInt32(n).bigEndian
    return withUnsafeBytes(of:&v) { Data($0) }
}
var payload = Data()
for (key,size,retina) in [("icp4",16,false),("icp5",32,false),("ic07",128,false),("ic08",256,false),("ic09",512,false),("ic10",512,true),("ic11",16,true),("ic12",32,true),("ic13",128,true),("ic14",256,true)] {
    let file = "icon_\(size)x\(size)" + (retina ? "@2x" : "") + ".png"
    let data = try Data(contentsOf:folder.appendingPathComponent(file))
    payload.append(Data(key.utf8) + big(8+data.count) + data)
}
try (Data("icns".utf8) + big(payload.count+8) + payload).write(to: URL(fileURLWithPath:CommandLine.arguments[2]))
