import AppKit
import SwiftUI
import BridgeCore

/// Only receives keyboard events while this particular image is the first
/// responder of the foreground window. No viewer-side global input hooks.
struct WallCanvas: NSViewRepresentable {
    let image: CGImage
    let feedID: String
    let controller: WallController
    let interactive: Bool

    func makeNSView(context: Context) -> DisplayCanvas { DisplayCanvas() }
    func updateNSView(_ view:DisplayCanvas,context:Context) {
        view.owner = controller
        view.feedID = feedID
        view.picture = image
        view.interactive = interactive
    }
}

final class DisplayCanvas: NSView {
    weak var owner: WallController?
    var feedID = ""
    private var tracking: NSTrackingArea?
    var interactive = false {
        didSet {
            if interactive && !oldValue { claim() }
            if !interactive { dragging.removeAll() }
        }
    }
    var picture: CGImage? { didSet { needsDisplay = true } }
    private var dragging = Set<Int>()
    override var acceptsFirstResponder:Bool { interactive }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if interactive { claim() } }
    private func claim() {
        DispatchQueue.main.async { [weak self] in
            guard let self,self.interactive,self.owner?.selected == self.feedID else { return }
            self.window?.makeFirstResponder(self)
        }
    }
    private var imageRect: CGRect {
        guard let picture,bounds.width>0,bounds.height>0 else { return .zero }
        let scale = min(bounds.width/CGFloat(picture.width),bounds.height/CGFloat(picture.height))
        let w = CGFloat(picture.width)*scale,h = CGFloat(picture.height)*scale
        return CGRect(x:bounds.midX-w/2,y:bounds.midY-h/2,width:w,height:h)
    }
    override func draw(_ dirtyRect:NSRect) {
        NSColor.black.setFill();bounds.fill()
        guard let cg = NSGraphicsContext.current?.cgContext,let picture else { return }
        let rect = imageRect
        cg.saveGState()
        cg.translateBy(x:rect.minX,y:rect.maxY);cg.scaleBy(x:1,y:-1)
        cg.interpolationQuality = .high
        cg.draw(picture,in:CGRect(origin:.zero,size:rect.size));cg.restoreGState()
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect:.zero,options:[.inVisibleRect,.activeInKeyWindow,.mouseMoved,.enabledDuringMouseDrag],owner:self,userInfo:nil)
        addTrackingArea(area);tracking = area
    }
    private var canSend:Bool {
        interactive && owner?.selected == feedID && owner?.controlling == true && window?.isKeyWindow == true
    }
    private func position(_ event:NSEvent,drag:Bool = false) -> Bool {
        guard canSend,let p = WallPoint(point:convert(event.locationInWindow,from:nil),image:imageRect,dragging:drag) else { return false }
        owner?.input { .pointer($0,p) }
        return true
    }
    private func forward(_ event:NSEvent) {
        guard canSend,let cg = event.cgEvent,let value = RoamInput.convert(cg.type,cg,speed:1),value.valid else { return }
        owner?.input { .input($0,value) }
    }
    private func button(_ event:NSEvent,down:Bool) {
        if down {
            guard position(event) else { return }
            window?.makeFirstResponder(self)
            dragging.insert(event.buttonNumber)
        } else {
            guard dragging.remove(event.buttonNumber) != nil else { return }
            _ = position(event,drag:true)
        }
        forward(event)
    }
    override func mouseMoved(with event:NSEvent) { _ = position(event) }
    override func mouseDown(with event:NSEvent) { button(event,down:true) }
    override func mouseUp(with event:NSEvent) { button(event,down:false) }
    override func rightMouseDown(with event:NSEvent) { button(event,down:true) }
    override func rightMouseUp(with event:NSEvent) { button(event,down:false) }
    override func otherMouseDown(with event:NSEvent) { button(event,down:true) }
    override func otherMouseUp(with event:NSEvent) { button(event,down:false) }
    override func mouseDragged(with event:NSEvent) { if !dragging.isEmpty { _ = position(event,drag:true) } }
    override func rightMouseDragged(with event:NSEvent) { mouseDragged(with:event) }
    override func otherMouseDragged(with event:NSEvent) { mouseDragged(with:event) }
    override func scrollWheel(with event:NSEvent) { if position(event) { forward(event) } }
    override func keyDown(with event:NSEvent) {
        if event.keyCode == 53 { owner?.escape();return }
        forward(event)
    }
    override func keyUp(with event:NSEvent) { if event.keyCode != 53 { forward(event) } }
    override func flagsChanged(with event:NSEvent) { forward(event) }
    override func performKeyEquivalent(with event:NSEvent) -> Bool {
        guard canSend,window?.firstResponder === self else { return false }
        if event.keyCode == 53 { owner?.escape();return true }
        guard event.modifierFlags.contains(.command),![12,13,4,46,48].contains(event.keyCode) else { return false }
        forward(event);return true
    }
}
