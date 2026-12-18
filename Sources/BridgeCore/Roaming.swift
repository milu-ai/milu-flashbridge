import Foundation
import CoreGraphics

/// Coordinates are in Quartz display points. The origin is the top left.
public enum ScreenSide:String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case left, right, top, bottom
    public var id:Self { self }
    public var title:String {
        switch self { case .left:return "左侧"; case .right:return "右侧"; case .top:return "上方"; case .bottom:return "下方" }
    }
    public var opposite:Self {
        switch self { case .left:return .right;case .right:return .left;case .top:return .bottom;case .bottom:return .top }
    }
    public var horizontal:Bool { self == .left || self == .right }

    public func fraction(_ point:CGPoint,in bounds:CGRect) -> Double {
        let distance = horizontal ? point.y-bounds.minY : point.x-bounds.minX
        let length = horizontal ? bounds.height : bounds.width
        return min(1,max(0,distance/max(1,length-1)))
    }
    public func landing(_ fraction:Double,in bounds:CGRect,inset:Double = 9) -> CGPoint {
        let f = min(1,max(0,fraction))
        let x = bounds.minX + f*max(0,bounds.width-1), y = bounds.minY + f*max(0,bounds.height-1)
        let padding = min(inset,max(0,min(bounds.width,bounds.height)/4))
        switch self {
        case .left:return CGPoint(x:bounds.minX+padding,y:y)
        case .right:return CGPoint(x:bounds.maxX-1-padding,y:y)
        case .top:return CGPoint(x:x,y:bounds.minY+padding)
        case .bottom:return CGPoint(x:x,y:bounds.maxY-1-padding)
        }
    }
    public func crossed(_ point:CGPoint,delta:CGPoint,in bounds:CGRect) -> Bool {
        switch self {
        case .left:return delta.x < 0 && point.x <= bounds.minX+0.5
        case .right:return delta.x > 0 && point.x >= bounds.maxX-1.5
        case .top:return delta.y < 0 && point.y <= bounds.minY+0.5
        case .bottom:return delta.y > 0 && point.y >= bounds.maxY-1.5
        }
    }
    /// Leave local multi-display transitions and hot corners to macOS.
    public func isOuterEdge(point:CGPoint,delta:CGPoint,bounds:CGRect,others:[CGRect],corner:CGFloat) -> Bool {
        guard bounds.insetBy(dx:-1,dy:-1).contains(point),crossed(point,delta:delta,in:bounds) else { return false }
        let span = horizontal ? bounds.height : bounds.width
        let p = fraction(point,in:bounds)*max(0,span-1)
        guard p >= corner, p <= span-1-corner else { return false }
        let adjacent = landing(fraction(point,in:bounds),in:bounds,inset:-2)
        return !others.contains { $0.contains(adjacent) }
    }
}

public struct RoamDisplay:Codable,Equatable,Identifiable,Sendable {
    public let id:UInt32
    public let width:Int
    public let height:Int
    public let main:Bool
    public init(id:UInt32,width:Int,height:Int,main:Bool) {
        self.id = id;self.width = width;self.height = height;self.main = main
    }
    public var valid:Bool { (128...65536).contains(width) && (128...65536).contains(height) }
}

public struct RoamAssignment:Codable,Equatable,Sendable {
    public var side:ScreenSide
    public var display:UInt32
    public init(_ side:ScreenSide,display:UInt32) { self.side = side;self.display = display }
}

/// No text, layout content, window information or arbitrary CGEvent archives
/// enter the protocol. Only the specific input primitives needed by the UI.
public enum RoamInput:Codable,Equatable,Sendable {
    case move(Int,Int,UInt64)
    case button(Int,Bool,Int,UInt64)
    case wheel(Int,Int,Bool,UInt64)
    case key(UInt16,Bool,Bool,UInt64)
    case modifier(UInt16,UInt64)
    public static let flagsMask:UInt64 = 0x00ff0000
    public static let modifiers:Set<UInt16> = [54,55,56,57,58,59,60,61,62,63]
    public var flags:UInt64 {
        switch self {
        case .move(_,_,let flags),.button(_,_,_,let flags),.wheel(_,_,_,let flags),
             .key(_,_,_,let flags),.modifier(_,let flags):return flags
        }
    }
    public var valid:Bool {
        guard flags & ~Self.flagsMask == 0 else { return false }
        switch self {
        case .move(let x,let y,_):return (-8192...8192).contains(x) && (-8192...8192).contains(y)
        case .wheel(let x,let y,_,_):return (-8192...8192).contains(x) && (-8192...8192).contains(y)
        case .button(let n,_,let clicks,_):return (0...4).contains(n) && (1...5).contains(clicks)
        case .key(let key,let down,let repeating,_):return key < 128 && !Self.modifiers.contains(key) && (down || !repeating)
        case .modifier(let key,_):return Self.modifiers.contains(key)
        }
    }
}

/// A fresh lease for each crossing prevents stale frames from resuming a
/// previous handoff. The receiver never has permission to send key events.
public enum RoamFrame:Codable,Equatable,Sendable {
    case enter(UUID,UInt32,ScreenSide,Double)
    case accept(UUID)
    case decline(UUID)
    case input(UUID,RoamInput)
    case back(UUID,Double)
    case finish(UUID)

    public func valid(fromController:Bool) -> Bool {
        switch self {
        case .enter(_,_,_,let ratio):return fromController && (0...1).contains(ratio)
        case .accept,.decline:return !fromController
        case .input(_,let input):return fromController && input.valid
        case .back(_,let ratio):return !fromController && (0...1).contains(ratio)
        case .finish:return true
        }
    }
}

/// A physical button never follows the cursor across the return edge. A
/// drag stays on its current screen until released, including at corners.
public struct RemotePointer:Sendable {
    public private(set) var point:CGPoint
    public private(set) var buttons = Set<Int>()
    public let exit:ScreenSide
    public let bounds:CGRect
    public init(side:ScreenSide,fraction:Double,bounds:CGRect) {
        self.bounds = bounds; self.exit = side.opposite
        point = side.opposite.landing(fraction,in:bounds)
    }
    public mutating func place(_ location:WallPoint) {
        if location.valid { point = location.position(in:bounds) }
    }
    public mutating func press(_ button:Int,down:Bool) {
        if down { buttons.insert(button) } else { buttons.remove(button) }
    }
    public mutating func move(dx:Int,dy:Int,allowReturn:Bool = true) -> Double? {
        let delta = CGPoint(x:dx,y:dy)
        let next = CGPoint(x:point.x+delta.x,y:point.y+delta.y)
        point = CGPoint(x:min(bounds.maxX-1,max(bounds.minX,next.x)),y:min(bounds.maxY-1,max(bounds.minY,next.y)))
        if allowReturn && buttons.isEmpty && exit.crossed(next,delta:delta,in:bounds) {
            return exit.fraction(point,in:bounds)
        }
        return nil
    }
}


/// Carry fractional motion between events. Otherwise a sequence of 1-point
/// deltas feels identical at 0.5x and 1x. Each crossing gets a new instance.
public struct PointerScale:Sendable {
    private var remainderX = 0.0
    private var remainderY = 0.0
    public init() {}

    mutating func apply(_ dx:Int,_ dy:Int,speed:Double) -> (Int,Int) {
        let factor = speed.isFinite ? min(2.5,max(0.5,speed)) : 1
        let x = Double(dx)*factor + remainderX
        let y = Double(dy)*factor + remainderY
        let roundedX = x.rounded(.toNearestOrEven)
        let roundedY = y.rounded(.toNearestOrEven)
        remainderX = x-roundedX
        remainderY = y-roundedY
        return (Int(roundedX),Int(roundedY))
    }
}

/// Normalize just the non-text fields of a user-approved input event.
extension RoamInput {
    public static func convert(_ type:CGEventType,_ event:CGEvent,speed:Double) -> RoamInput? {
        var motion = PointerScale()
        return convert(type,event,speed:speed,motion:&motion)
    }

    public static func convert(_ type:CGEventType,_ event:CGEvent,speed:Double,motion:inout PointerScale) -> RoamInput? {
        let flags = event.flags.rawValue & RoamInput.flagsMask
        func field(_ f:CGEventField) -> Int { Int(event.getIntegerValueField(f)) }
        func clipped(_ n:Int) -> Int { min(8192,max(-8192,n)) }
        switch type {
        case .mouseMoved,.leftMouseDragged,.rightMouseDragged,.otherMouseDragged:
            let (x,y) = motion.apply(clipped(field(.mouseEventDeltaX)),clipped(field(.mouseEventDeltaY)),speed:speed)
            return x == 0 && y == 0 ? nil:.move(clipped(x),clipped(y),flags)
        case .leftMouseDown,.rightMouseDown,.otherMouseDown,.leftMouseUp,.rightMouseUp,.otherMouseUp:
            let down = type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown
            let button = field(.mouseEventButtonNumber)
            guard (0...4).contains(button) else { return nil }
            return .button(button,down,max(1,min(5,field(.mouseEventClickState))),flags)
        case .scrollWheel:
            let pixels = field(.scrollWheelEventIsContinuous) == 1
            let dx = field(pixels ? .scrollWheelEventPointDeltaAxis2 : .scrollWheelEventDeltaAxis2)
            let dy = field(pixels ? .scrollWheelEventPointDeltaAxis1 : .scrollWheelEventDeltaAxis1)
            return .wheel(clipped(dx),clipped(dy),pixels,flags)
        case .flagsChanged,.keyDown,.keyUp:
            let code = field(.keyboardEventKeycode)
            guard (0..<128).contains(code) else { return nil }
            if type == .flagsChanged { return .modifier(UInt16(code),flags) }
            return .key(UInt16(code),type == .keyDown,field(.keyboardEventAutorepeat) == 1,flags)
        default:return nil
        }
    }
}
