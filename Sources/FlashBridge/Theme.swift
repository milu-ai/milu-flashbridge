import SwiftUI
import AppKit
import BridgeCore

extension Color {
    init(rgb: UInt32) {
        self.init(.sRGB, red:Double(rgb >> 16 & 255)/255, green:Double(rgb >> 8 & 255)/255, blue:Double(rgb & 255)/255, opacity:1)
    }
    static let bridgeBlue = Color(rgb:0x246AF2)
    static let sea = Color(rgb:0x00A68D)
    static let iris = Color(rgb:0x7458E7)
    static let ochre = Color(rgb:0xDE8622)
    static let page = dynamic(0xF7F8FB,0x191A1F)
    static let sidebar = dynamic(0xEEF1F7,0x22242A)
    static let surface = dynamic(0xFFFFFF,0x25272E)
    static let inset = dynamic(0xF3F5F9,0x30323A)
    static let ink = dynamic(0x172033,0xF2F3F8)
    static let muted = dynamic(0x657187,0xABB2C1)
    static let hairline = dynamic(0xE0E5EE,0x383B43)
    static let accentInk = dynamic(0x195ED9,0x82B1FF)
    static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name:nil) { appearance in
            let v = appearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed:CGFloat(v >> 16 & 255)/255,green:CGFloat(v >> 8 & 255)/255,blue:CGFloat(v & 255)/255,alpha:1)
        })
    }
}

struct Card<Content: View>: View {
    var gap: CGFloat = 14
    var padding: CGFloat = 18
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment:.leading,spacing:gap,content:content)
            .padding(padding).frame(maxWidth:.infinity,alignment:.leading)
            .background(Color.surface, in:RoundedRectangle(cornerRadius:16,style:.continuous))
            .overlay { RoundedRectangle(cornerRadius:16,style:.continuous).strokeBorder(Color.hairline,lineWidth:0.85) }
            .shadow(color:.black.opacity(0.025),radius:3,y:1)
    }
}

struct SmallIcon: View {
    let symbol: String
    var color: Color = .bridgeBlue
    var size: CGFloat = 36
    var body: some View {
        Image(systemName:symbol).font(.system(size:size*0.46,weight:.semibold))
            .foregroundStyle(color).frame(width:size,height:size)
            .background(color.opacity(0.105), in:RoundedRectangle(cornerRadius:size*0.30,style:.continuous))
    }
}

struct Dot: View {
    var color: Color
    var body: some View { Circle().fill(color).frame(width:7,height:7) }
}
struct Tag: View {
    let title: String
    var color: Color = .sea
    var body: some View {
        Text(title).font(.system(size:11,weight:.medium)).foregroundStyle(color)
            .lineLimit(1).padding(.horizontal,9).padding(.vertical,4)
            .background(color.opacity(0.10),in:Capsule())
    }
}

struct Tap: ButtonStyle {
    var hover: Color = Color.primary.opacity(0.045)
    var radius: CGFloat = 9
    func makeBody(configuration: Configuration) -> some View {
        TapBody(configuration:configuration,hover:hover,radius:radius)
    }
    private struct TapBody: View {
        var configuration: ButtonStyleConfiguration
        let hover: Color
        let radius: CGFloat
        @ViewLocal private var inside = false
        @Environment(\.isEnabled) var enabled
        var body: some View {
            configuration.label
                .contentShape(Rectangle())
                .background(inside && enabled ? hover : .clear,in:RoundedRectangle(cornerRadius:radius,style:.continuous))
                .opacity(enabled ? (configuration.isPressed ? 0.65 : 1) : 0.43)
                .onHover { inside = $0 }
        }
    }
}

enum ActionKind { case primary, soft, normal, onDark, clearDark, destructive }
struct Action: View {
    let title: String
    var icon: String?
    var kind: ActionKind = .normal
    var wide = false
    let perform: () -> Void
    init(_ title:String, _ icon:String? = nil, _ kind:ActionKind = .normal, wide:Bool = false, perform:@escaping ()->Void) {
        self.title = title; self.icon = icon; self.kind = kind; self.wide = wide; self.perform = perform
    }
    var background: Color {
        switch kind {
        case .primary: return .bridgeBlue
        case .soft: return .bridgeBlue.opacity(0.1)
        case .normal: return .inset
        case .onDark: return .white
        case .clearDark: return .white.opacity(0.12)
        case .destructive: return .red.opacity(0.10)
        }
    }
    var ink: Color {
        switch kind {
        case .primary,.clearDark: return .white
        case .soft: return .accentInk
        case .onDark: return Color(rgb:0x173774)
        case .normal: return .ink
        case .destructive: return .red
        }
    }
    var body: some View {
        Button(action:perform) {
            HStack(spacing:6) {
                if let icon { Image(systemName:icon).font(.system(size:13,weight:.medium)) }
                Text(title).lineLimit(1)
            }
            .font(.system(size:13,weight:.semibold))
            .foregroundStyle(ink).padding(.horizontal,14)
            .frame(maxWidth:wide ? .infinity : nil, minHeight:34)
            .background(background,in:RoundedRectangle(cornerRadius:9,style:.continuous))
        }
        .buttonStyle(Tap(hover:ink.opacity(0.1))).fixedSize(horizontal:!wide,vertical:true)
    }
}

struct LinkButton: View {
    let title: String
    var symbol: String?
    var action: () -> Void
    init(_ title: String, _ symbol: String? = nil, action: @escaping () -> Void) {
        self.title = title; self.symbol = symbol; self.action = action
    }
    var body: some View {
        Button(action:action) {
            HStack(spacing:4) {
                Text(title)
                if let symbol { Image(systemName:symbol).font(.system(size:10,weight:.semibold)) }
            }.font(.system(size:12.5,weight:.medium)).foregroundStyle(Color.accentInk).padding(.horizontal,4).padding(.vertical,3)
        }.buttonStyle(Tap()).fixedSize()
    }
}
struct SectionHeading<Trailing: View>: View {
    let title: String
    var count: Int?
    @ViewBuilder var trailing: () -> Trailing
    var body: some View {
        HStack(spacing:8) {
            Text(title).font(.system(size:16,weight:.semibold))
            if let count { Text("\(count)").font(.system(size:12,weight:.medium,design:.rounded))
                .padding(.horizontal,7).padding(.vertical,1).background(Color.muted.opacity(0.10),in:Capsule()).foregroundStyle(Color.muted) }
            Spacer()
            trailing()
        }.frame(minHeight:22)
    }
}

struct DescriptionRow<Trailing: View>: View {
    let icon: String
    var color: Color = .bridgeBlue
    let title: String
    let caption: String
    @ViewBuilder var trailing: () -> Trailing
    var body: some View {
        HStack(spacing:12) {
            SmallIcon(symbol:icon,color:color)
            VStack(alignment:.leading,spacing:4) {
                Text(title).font(.system(size:14,weight:.semibold))
                Text(caption).font(.system(size:12)).foregroundStyle(Color.muted).lineSpacing(2).fixedSize(horizontal:false,vertical:true)
            }
            Spacer(minLength:14)
            trailing()
        }
    }
}

struct KeyValue: View {
    let key: String
    let value: String
    var mono = false
    var body: some View {
        HStack(spacing:12) {
            Text(key).foregroundStyle(Color.muted)
            Spacer()
            Text(value).font(mono ? .system(size:12,design:.monospaced) : .system(size:13,weight:.medium))
                .textSelection(.enabled).multilineTextAlignment(.trailing)
        }
    }
}

struct Hint: View {
    let text: String
    var icon = "info.circle"
    var color = Color.muted
    var body: some View {
        HStack(alignment:.top,spacing:7) {
            Image(systemName:icon).font(.system(size:13)).padding(.top,1)
            Text(text).font(.system(size:12.5)).lineSpacing(3).fixedSize(horizontal:false,vertical:true)
        }.foregroundStyle(color)
    }
}
struct Hairline: View {
    var body: some View { Color.hairline.frame(height:0.75) }
}

struct PortGlyph: View {
    var connected: Bool
    var body: some View {
        VStack(spacing:4) {
            Image(systemName:"bolt.fill").font(.system(size:11,weight:.bold))
                .foregroundStyle(connected ? Color.bridgeBlue : Color.muted)
            ZStack {
                Capsule().fill(LinearGradient(colors:[Color(rgb:0x929EAE),Color(rgb:0xD7DDE6),Color(rgb:0xA5B0BD)],startPoint:.top,endPoint:.bottom))
                Capsule().fill(LinearGradient(colors:[Color(rgb:0x131A2C),Color(rgb:0x49526A)],startPoint:.top,endPoint:.bottom)).padding(1.6)
                Capsule().fill(connected ? Color(rgb:0x71EED9) : Color(rgb:0xB6C0D1)).frame(width:18,height:2.2)
            }.frame(width:32,height:13)
        }.frame(width:38,height:36)
    }
}

struct AppIcon: View {
    let side: CGFloat
    var body: some View {
        Group {
            if let icon = Bundle.main.image(forResource:"AppIcon") {
                Image(nsImage:icon).resizable().interpolation(.high)
            } else {
                Image(systemName:"bolt.fill").resizable().scaledToFit().foregroundStyle(.white)
                    .padding(side * 0.2).background(.blue.gradient,in:RoundedRectangle(cornerRadius:side*0.22))
            }
        }.frame(width:side,height:side)
    }
}

// Explicit property wrapper also works with the standalone macOS SDK.
typealias ViewLocal<Value> = SwiftUI.State<Value>
