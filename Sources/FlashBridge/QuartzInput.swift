import AppKit
import Carbon.HIToolbox
import ApplicationServices
import BridgeCore

/// Both taps live exclusively on the main run loop. The pointer tap is armed
/// explicitly. The keyboard tap exists only after an accepted screen crossing.
@MainActor
final class QuartzInput {
    static let marker:Int64 = 0x4D4C46424331
    private var pointer:CFMachPort?
    private var keyboard:CFMachPort?
    private var portSources:[CFRunLoopSource] = []
    private var keySource:CFRunLoopSource?
    private var exitKey:EventHotKeyRef?
    private var exitHandler:EventHandlerRef?
    private var hiddenAt:CGDirectDisplayID?
    var route:((CGEventType,CGEvent)->Bool)?
    var emergency:(()->Void)?
    var secure:Bool { IsSecureEventInputEnabled() }
    var operational:Bool {
        if let pointer,!CGEvent.tapIsEnabled(tap:pointer) { return false }
        if let keyboard,!CGEvent.tapIsEnabled(tap:keyboard) { return false }
        return true
    }
    static func allowed(_ sender:Bool) -> Bool {
        AXIsProcessTrusted() && (sender ? CGPreflightListenEventAccess() : CGPreflightPostEventAccess())
    }
    static func requestPermission(sender:Bool) {
        if !AXIsProcessTrusted() {
            let options = ["AXTrustedCheckOptionPrompt":true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        } else if sender { _ = CGRequestListenEventAccess() }
        else { _ = CGRequestPostEventAccess() }
    }

    private func tap(_ events:[CGEventType],passive:Bool = false) throws -> (CFMachPort,CFRunLoopSource) {
        let mask = events.reduce(CGEventMask(0)) { $0 | CGEventMask(1) << $1.rawValue }
        guard let port = CGEvent.tapCreate(tap:.cgSessionEventTap,place:.headInsertEventTap,
                                options:passive ? .listenOnly : .defaultTap,eventsOfInterest:mask,
                                callback:{ _,type,event,opaque in
            guard let opaque else { return Unmanaged.passUnretained(event) }
            return MainActor.assumeIsolated {
                let target = Unmanaged<QuartzInput>.fromOpaque(opaque).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    target.emergency?()
                    return Unmanaged.passUnretained(event)
                }
                if event.getIntegerValueField(.eventSourceUserData) == QuartzInput.marker { return Unmanaged.passUnretained(event) }
                if target.route?(type,event) == true { return nil }
                return Unmanaged.passUnretained(event)
            }
        },userInfo:Unmanaged.passUnretained(self).toOpaque()),
              let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault,port,0) else {
            throw BridgeError("无法创建事件通道，请在系统设置中允许权限后重新打开麋鹿闪桥")
        }
        CFRunLoopAddSource(CFRunLoopGetMain(),src,.commonModes)
        CGEvent.tapEnable(tap:port,enable:true)
        return (port,src)
    }

    func arm(controller:Bool) throws {
        try registerEscape()
        let mouseEvents:[CGEventType] = [.mouseMoved,.leftMouseDown,.leftMouseUp,.leftMouseDragged,.rightMouseDown,.rightMouseUp,
                                         .rightMouseDragged,.otherMouseDown,.otherMouseUp,.otherMouseDragged,.scrollWheel]
        let (port,source) = try tap(controller ? mouseEvents : [.leftMouseDown,.rightMouseDown,.otherMouseDown],passive:!controller)
        pointer = port;portSources = [source]
    }
    func takeKeyboard(display:UInt32) throws {
        guard keyboard == nil,!secure else { throw BridgeError("安全输入已开启，暂不切换键盘") }
        let (port,src) = try tap([.keyDown,.keyUp,.flagsChanged])
        keyboard = port;keySource = src
        if CGDisplayHideCursor(display) == .success { hiddenAt = display }
    }

    private func registerEscape() throws {
        var spec = EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32(kEventHotKeyPressed))
        let token = EventHotKeyID(signature:0x4D4C4642,id:1)
        let result = InstallEventHandler(GetApplicationEventTarget(), { _,event,opaque in
            guard let opaque,let event else { return OSStatus(eventNotHandledErr) }
            var tag = EventHotKeyID()
            guard GetEventParameter(event,EventParamName(kEventParamDirectObject),EventParamType(typeEventHotKeyID),
                                    nil,MemoryLayout<EventHotKeyID>.size,nil,&tag) == noErr,
                  tag.signature == 0x4D4C4642,tag.id == 1 else { return OSStatus(eventNotHandledErr) }
            MainActor.assumeIsolated { Unmanaged<QuartzInput>.fromOpaque(opaque).takeUnretainedValue().emergency?() }
            return noErr
        },1,&spec,Unmanaged.passUnretained(self).toOpaque(),&exitHandler)
        guard result == noErr,
              RegisterEventHotKey(UInt32(kVK_Escape),UInt32(controlKey|optionKey),token,GetApplicationEventTarget(),0,&exitKey) == noErr else {
            throw BridgeError("紧急停止快捷键 ⌃⌥Esc 已被占用，请先释放该快捷键")
        }
    }
    func restoreKeyboard() {
        if let keyboard { CGEvent.tapEnable(tap:keyboard,enable:false);CFMachPortInvalidate(keyboard) }
        if let keySource { CFRunLoopRemoveSource(CFRunLoopGetMain(),keySource,.commonModes) }
        if let hiddenAt { CGDisplayShowCursor(hiddenAt) }
        keyboard = nil;keySource = nil;hiddenAt = nil
    }
    func stop() {
        restoreKeyboard()
        if let pointer { CGEvent.tapEnable(tap:pointer,enable:false);CFMachPortInvalidate(pointer) }
        for source in portSources { CFRunLoopRemoveSource(CFRunLoopGetMain(),source,.commonModes) }
        pointer = nil;portSources.removeAll()
        if let exitKey { UnregisterEventHotKey(exitKey) }
        if let exitHandler { RemoveEventHandler(exitHandler) }
        exitKey = nil;exitHandler = nil
    }


}

/// Receiver-side event generation. Only physical key codes are accepted.
/// Closing a lease releases every key, modifier and button that it held.
@MainActor
final class QuartzPlayback {
    private let source = CGEventSource(stateID:.privateState)
    private(set) var pointer:RemotePointer
    private var keys = Set<UInt16>()
    private var modifiers = Set<UInt16>()
    private let began = ProcessInfo.processInfo.systemUptime
    private static let masks:[UInt16:CGEventFlags] = [
        54:.maskCommand,55:.maskCommand,56:.maskShift,57:.maskAlphaShift,58:.maskAlternate,
        59:.maskControl,60:.maskShift,61:.maskAlternate,62:.maskControl,63:.maskSecondaryFn
    ]
    init(side:ScreenSide,ratio:Double,bounds:CGRect) {
        pointer = RemotePointer(side:side,fraction:ratio,bounds:bounds)
        source?.localEventsSuppressionInterval = 0
    }
    private func post(_ event:CGEvent?,flags:UInt64) {
        guard let event else { return }
        event.setIntegerValueField(.eventSourceUserData,value:QuartzInput.marker)
        event.flags = CGEventFlags(rawValue:flags & RoamInput.flagsMask)
        event.post(tap:.cghidEventTap)
    }
    func position() { post(CGEvent(mouseEventSource:source,mouseType:.mouseMoved,mouseCursorPosition:pointer.point,mouseButton:.left),flags:0) }
    /// The wall maps an image position absolutely, without crossing edges.
    func place(_ location:WallPoint,flags:UInt64) {
        guard location.valid else { return }
        let prior = pointer.point
        pointer.place(location)
        let held = pointer.buttons.min()
        let type:CGEventType = held == nil ? .mouseMoved : held == 0 ? .leftMouseDragged : held == 1 ? .rightMouseDragged:.otherMouseDragged
        let motion = CGEvent(mouseEventSource:source,mouseType:type,mouseCursorPosition:pointer.point,
                             mouseButton:CGMouseButton(rawValue:UInt32(held ?? 0)) ?? .left)
        motion?.setIntegerValueField(.mouseEventDeltaX,value:Int64(pointer.point.x-prior.x))
        motion?.setIntegerValueField(.mouseEventDeltaY,value:Int64(pointer.point.y-prior.y))
        post(motion,flags:flags)
    }
    func input(_ event:RoamInput) -> Double? {
        guard event.valid else { return nil }
        let flags = event.flags
        switch event {
        case .move(let x,let y,_):
            let canExit = keys.isEmpty && modifiers.isEmpty && ProcessInfo.processInfo.systemUptime-began > 0.16
            let result = pointer.move(dx:x,dy:y,allowReturn:canExit)
            let held = pointer.buttons.min()
            let type:CGEventType = held == nil ? .mouseMoved : held == 0 ? .leftMouseDragged : held == 1 ? .rightMouseDragged:.otherMouseDragged
            let motion = CGEvent(mouseEventSource:source,mouseType:type,mouseCursorPosition:pointer.point,
                                 mouseButton:CGMouseButton(rawValue:UInt32(held ?? 0)) ?? .left)
            motion?.setIntegerValueField(.mouseEventDeltaX,value:Int64(x))
            motion?.setIntegerValueField(.mouseEventDeltaY,value:Int64(y))
            post(motion,flags:flags)
            return result
        case .button(let button,let down,let clicks,_):
            guard down != pointer.buttons.contains(button) else { return nil }
            pointer.press(button,down:down)
            let type:CGEventType = button == 0 ? (down ? .leftMouseDown:.leftMouseUp) :
                button == 1 ? (down ? .rightMouseDown:.rightMouseUp) : (down ? .otherMouseDown:.otherMouseUp)
            let mouse = CGEvent(mouseEventSource:source,mouseType:type,mouseCursorPosition:pointer.point,
                                mouseButton:CGMouseButton(rawValue:UInt32(button)) ?? .center)
            mouse?.setIntegerValueField(.mouseEventButtonNumber,value:Int64(button))
            mouse?.setIntegerValueField(.mouseEventClickState,value:Int64(clicks))
            post(mouse,flags:flags)
        case .wheel(let x,let y,let precise,_):
            let scroll = CGEvent(scrollWheelEvent2Source:source,units:precise ? .pixel:.line,
                                 wheelCount:2,wheel1:Int32(y),wheel2:Int32(x),wheel3:0)
            scroll?.location = pointer.point
            post(scroll,flags:flags)
        case .key(let code,let down,let repeatKey,_):
            if down { keys.insert(code) } else if keys.remove(code) == nil { return nil }
            let key = CGEvent(keyboardEventSource:source,virtualKey:code,keyDown:down)
            key?.setIntegerValueField(.keyboardEventAutorepeat,value:repeatKey ? 1:0)
            post(key,flags:flags)
        case .modifier(let code,_):
            guard let mask = Self.masks[code] else { return nil }
            let down = CGEventFlags(rawValue:flags).contains(mask) && !modifiers.contains(code)
            if down { modifiers.insert(code) } else { modifiers.remove(code) }
            let event = CGEvent(keyboardEventSource:source,virtualKey:code,keyDown:down)
            event?.type = .flagsChanged
            post(event,flags:flags)
        }
        return nil
    }
    func release() {
        for code in Array(keys) { _ = input(.key(code,false,false,0)) }
        for button in Array(pointer.buttons) { _ = input(.button(button,false,1,0)) }
        for code in Array(modifiers) { _ = input(.modifier(code,0)) }
    }
}
