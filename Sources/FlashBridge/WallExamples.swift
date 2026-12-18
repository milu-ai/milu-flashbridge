#if DEBUG
import AppKit
import SwiftUI
import BridgeCore

/// Generated desktop illustrations for --ui-check. They are never routed
/// through ScreenCaptureKit, and a release build contains no example feeds.
@MainActor enum WallExamples {
    static func feeds() -> [WallFeed] {
        ["Mac Studio","MacBook Pro","Mac mini","MacBook Air"].enumerated().compactMap { i,name in
            let renderer = ImageRenderer(content:SampleDesktop(index:i).frame(width:960,height:540))
            renderer.scale = 1
            guard let picture = renderer.cgImage else { return nil }
            return WallFeed(name:name,picture:picture,control:i == 0 || i == 2)
        }
    }
}

private struct SampleDesktop:View {
    let index:Int
    var colors:[Color] {
        switch index {
        case 0:return [Color(rgb:0x6CD6E5),Color(rgb:0x206392),Color(rgb:0x142C60)]
        case 1:return [Color(rgb:0xC992EE),Color(rgb:0x6629AB),Color(rgb:0x28154A)]
        case 2:return [Color(rgb:0x69DED9),Color(rgb:0x128681),Color(rgb:0x073438)]
        default:return [Color(rgb:0xFFD19E),Color(rgb:0xF37061),Color(rgb:0x773769)]
        }
    }
    var body:some View {
        ZStack {
            LinearGradient(colors:colors,startPoint:.topLeading,endPoint:.bottomTrailing)
            Canvas { g,_ in
                for i in 0..<6 {
                    var path = Path()
                    path.move(to:.init(x:-120,y:Double(i)*33+145))
                    path.addCurve(to:.init(x:1070,y:Double(i)*52+115),control1:.init(x:220,y:Double(i)*70-175),control2:.init(x:620,y:Double(i)*25+710))
                    path.addLine(to:.init(x:1050,y:560));path.addLine(to:.init(x:-120,y:560));path.closeSubpath()
                    g.fill(path,with:.linearGradient(Gradient(colors:[.white.opacity(0.21),.black.opacity(0.22)]),startPoint:.zero,endPoint:.init(x:900,y:500)))
                }
            }
            VStack {
                HStack(spacing:16) {
                    Text(["媒体导出","开发环境","节点状态","图片预览"][index]).bold()
                    Text("文件    编辑    显示    窗口")
                    Spacer()
                    Image(systemName:"wifi")
                    Text("10:24")
                }.font(.system(size:15)).padding(.horizontal,23).frame(height:28).background(.black.opacity(0.15))
                Spacer()
                HStack(spacing:8) {
                    ForEach(0..<8,id:\.self) { i in
                        Image(systemName:["folder.fill","globe","music.note","paperplane.fill","photo","calendar","terminal","gearshape"][i])
                            .font(.system(size:21,weight:.medium)).frame(width:38,height:38)
                            .background([Color.blue,.indigo,.pink,.cyan,.orange,.red,.black,.gray][i],in:RoundedRectangle(cornerRadius:10))
                    }
                }.padding(7).background(.white.opacity(0.26),in:RoundedRectangle(cornerRadius:16)).padding(.bottom,8)
            }
            VStack(spacing:0) {
                HStack(spacing:7) {
                    ForEach([Color.red,.yellow,.green],id:\.self) { color in Circle().fill(color).frame(width:12,height:12) }
                    Spacer()
                    Text(["Studio   /   H.264","Editor   /   Workspace","Activity   /   CPU","Gallery   /   日落"][index]).font(.system(size:15,weight:.medium))
                    Spacer().frame(width:226)
                }.padding(.horizontal,17).frame(height:38).background(.white.opacity(0.065))
                if index == 0 || index == 3 {
                    ZStack(alignment:.bottom) {
                        LinearGradient(colors:index == 0 ? [Color(rgb:0x5479AC),Color(rgb:0x99D7DE)] : [Color(rgb:0xAF5189),Color(rgb:0xFFB264)],startPoint:.top,endPoint:.bottom)
                        Circle().fill(.yellow.opacity(0.88)).frame(width:95,height:95).offset(x:index == 0 ? 152:-135,y:-106)
                        Canvas { g,s in
                            for i in 0..<3 {
                                var m = Path()
                                m.move(to:.init(x:0,y:s.height))
                                for j in 0...12 {
                                    let v = sin(Double(i)*2.3+Double(j)*1.1)
                                    m.addLine(to:.init(x:s.width*Double(j)/12,y:s.height*(0.4+Double(i)*0.18)+v*44))
                                }
                                m.addLine(to:.init(x:s.width,y:s.height));m.closeSubpath()
                                g.fill(m,with:.color((index == 0 ? Color(rgb:0x07385A):Color(rgb:0x59284C)).opacity(0.42+Double(i)*0.25)))
                            }
                        }
                    }.clipShape(RoundedRectangle(cornerRadius:7)).padding(15)
                    if index == 0 {
                        HStack(spacing:18) {
                            Text("导出中")
                            Capsule().fill(.white.opacity(0.13)).frame(height:8).overlay(alignment:.leading) { Capsule().fill(.cyan).frame(width:338,height:8) }
                            Text("74 %")
                        }.font(.system(size:16)).padding(.horizontal,20).padding(.bottom,19)
                    }
                } else if index == 1 {
                    HStack(spacing:28) {
                        VStack(alignment:.leading,spacing:13) {
                            ForEach(["Sources","   Views","   Models","   Media","   Controls","Tests"],id:\.self) { Text($0) }
                            Spacer()
                        }.font(.system(size:16,design:.monospaced)).padding(20).background(.white.opacity(0.045))
                        VStack(alignment:.leading,spacing:8) {
                            ForEach(0..<10,id:\.self) { i in
                                HStack(spacing:17) {
                                    Text(String(format:"%02d",i+1)).foregroundStyle(.white.opacity(0.4))
                                    Text(["import SwiftUI","","struct Dashboard: View {","    var body: some View {","        HStack {","            Preview()","            Inspector()","        }","    }","}"][i])
                                        .foregroundStyle([Color.mint,.cyan,.pink,.orange,.blue][i%5])
                                }
                            }
                        }.font(.system(size:17,weight:.medium,design:.monospaced))
                        Spacer()
                    }
                } else {
                    HStack(spacing:26) {
                        ForEach(["CPU   32%","RAM   58%","GPU   46%"],id:\.self) { metric in
                            Text(metric).frame(maxWidth:.infinity).padding(14).background(.white.opacity(0.07),in:RoundedRectangle(cornerRadius:10))
                        }
                    }.font(.system(size:20,weight:.semibold,design:.rounded)).padding(22)
                    Canvas { g,size in
                        for n in 0..<5 {
                            var line = Path()
                            line.move(to:.init(x:0,y:Double(n)*40));line.addLine(to:.init(x:size.width,y:Double(n)*40))
                            g.stroke(line,with:.color(.white.opacity(0.14)))
                        }
                        for n in 0..<2 {
                            var graph = Path()
                            for i in 0...51 {
                                let p = CGPoint(x:Double(i)*size.width/51,y:83+sin(Double(i)*0.59)*29+cos(Double(i)*0.27)*24+Double(i%4)*9)
                                let pt = n == 1 ? CGPoint(x:p.x,y:size.height-p.y+14) : p
                                if i == 0 { graph.move(to:pt) } else { graph.addLine(to:pt) }
                            }
                            g.stroke(graph,with:.color(n == 0 ? .mint:.blue),lineWidth:4)
                        }
                    }.padding(.horizontal,26).padding(.bottom,15)
                }
            }.frame(width:656,height:342).background(Color(rgb:0x152033),in:RoundedRectangle(cornerRadius:14))
            .clipShape(RoundedRectangle(cornerRadius:14)).shadow(radius:23,y:11).offset(y:-14)
        }.foregroundStyle(.white)
    }
}
#endif
