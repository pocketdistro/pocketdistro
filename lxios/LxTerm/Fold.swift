import SwiftUI
import UIKit
import WebKit

/// The fold of an iPhone Duo in a view's coordinates; from the system, never assumed to be the middle.
struct Fold: Equatable {
    var frame: CGRect
    /// Half open: like a laptop, or like a book. Not while the display lies flat.
    var active: Bool
    /// It runs from left to right: half open, that is a laptop.
    var across: Bool { frame.width > frame.height }

    static func of(_ proxy: GeometryProxy) -> Fold? {
        #if DEBUG
        let s = proxy.size                                         // (CI's pictures: no simulator can be folded there)
        switch UserDefaults.standard.string(forKey: "fakefold") {
        case "laptop": return Fold(frame: CGRect(x: 0, y: UIScreen.main.bounds.height / 2 - proxy.frame(in: .global).minY - 10, width: s.width, height: 20), active: true)
        case "book": return Fold(frame: CGRect(x: s.width / 2 - 10, y: 0, width: 20, height: s.height), active: true)
        case "flat": return Fold(frame: CGRect(x: s.width / 2 - 10, y: 0, width: 20, height: s.height), active: false)
        default: break
        }
        #endif
        #if compiler(>=6.4)   // Xcode 26 SDKs have no reservedRegions
        if #available(iOS 27.1, *), let d = proxy.reservedRegions(kind: .division, options: [.includeInactive]).first {
            return Fold(frame: d.frame, active: d.isActive)
        }
        #endif
        return nil
    }

    /// The two halves of an area: above and below, or left and right.
    func halves(_ area: CGSize) -> (CGRect, CGRect) {
        if across {
            return (CGRect(x: 0, y: 0, width: area.width, height: max(0, min(frame.minY, area.height))),
                    CGRect(x: 0, y: frame.maxY, width: area.width, height: max(0, area.height - frame.maxY)))
        }
        return (CGRect(x: 0, y: 0, width: max(0, min(frame.minX, area.width)), height: area.height),
                CGRect(x: frame.maxX, y: 0, width: max(0, area.width - frame.maxX), height: area.height))
    }
}

/// Half open like a laptop, the lower half is the trackpad of the Linux program above: one finger
/// moves its pointer, a tap clicks, a tap with two is the right button, two fingers scroll, and
/// held for a moment a finger drags.
struct TrackPad: UIViewRepresentable {
    let web: WKWebView

    func makeUIView(context: Context) -> Pad { Pad() }
    func updateUIView(_ v: Pad, context: Context) { v.web = web }
    static func dismantleUIView(_ v: Pad, coordinator: ()) { v.release() }

    final class Pad: UIView, UIGestureRecognizerDelegate {
        weak var web: WKWebView? { didSet { if web !== oldValue, holding { holding = false } } }
        private var last = CGPoint.zero
        private var holding = false

        init() {
            super.init(frame: .zero)
            isMultipleTouchEnabled = true
            isAccessibilityElement = true
            accessibilityLabel = String(localized: "Trackpad")
            accessibilityTraits = .allowsDirectInteraction
            func add(_ g: UIGestureRecognizer) { g.delegate = self; addGestureRecognizer(g) }
            let move = UIPanGestureRecognizer(target: self, action: #selector(moved)); move.maximumNumberOfTouches = 1; add(move)
            let wheel = UIPanGestureRecognizer(target: self, action: #selector(scrolled)); wheel.minimumNumberOfTouches = 2; wheel.maximumNumberOfTouches = 2; add(wheel)
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped)); add(tap)
            let two = UITapGestureRecognizer(target: self, action: #selector(tappedTwo)); two.numberOfTouchesRequired = 2; add(two)
            let hold = UILongPressGestureRecognizer(target: self, action: #selector(held)); hold.minimumPressDuration = 0.35; hold.allowableMovement = 6; add(hold)
        }
        required init?(coder: NSCoder) { nil }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith o: UIGestureRecognizer) -> Bool {
            // (a finger held, then moved: both of these see it, and only the held one acts)
            (g is UILongPressGestureRecognizer && o is UIPanGestureRecognizer) || (g is UIPanGestureRecognizer && o is UILongPressGestureRecognizer)
        }

        private func js(_ s: String) { web?.evaluateJavaScript("window.pocketMouse&&pocketMouse.\(s);0", completionHandler: nil) }

        /// Slow is exact, fast goes far.
        static func gain(_ speed: CGFloat) -> CGFloat { min(3, 1 + max(0, speed - 60) / 500) }

        @objc private func moved(_ g: UIPanGestureRecognizer) {
            guard !holding else { g.setTranslation(.zero, in: self); return }
            let d = g.translation(in: self), v = g.velocity(in: self), k = Pad.gain(hypot(v.x, v.y))
            g.setTranslation(.zero, in: self)
            if g.state == .changed { js("move(\(d.x * k),\(d.y * k))") }
        }
        @objc private func scrolled(_ g: UIPanGestureRecognizer) {
            let d = g.translation(in: self)
            g.setTranslation(.zero, in: self)
            if g.state == .changed { js("wheel(\(-d.x * 2),\(-d.y * 2))") }
        }
        @objc private func tapped() { js("click(0)"); UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        @objc private func tappedTwo() { js("click(2)"); UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        @objc private func held(_ g: UILongPressGestureRecognizer) {
            let p = g.location(in: self)
            switch g.state {
            case .began: holding = true; last = p; js("press(0,true)"); UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            case .changed: js("move(\((p.x - last.x) * 1.4),\((p.y - last.y) * 1.4))"); last = p
            default: release()
            }
        }
        func release() { if holding { holding = false; js("press(0,false)") } }
    }

    /// Added to noVNC's page: a mouse whose pointer moves by steps.
    static let script = """
    window.pocketMouse=(function(){var x=0,y=0,here=false,down=0;
      function c(){return document.querySelector('#noVNC_container canvas');}
      function place(){var e=c();if(!e)return null;var r=e.getBoundingClientRect();if(!here){here=true;x=r.left+r.width/2;y=r.top+r.height/2;}
        x=Math.min(r.right-1,Math.max(r.left,x));y=Math.min(r.bottom-1,Math.max(r.top,y));return e;}
      function bits(b){return b===2?2:b===1?4:1;}
      function send(t,b){var e=place();if(!e)return;e.dispatchEvent(new MouseEvent(t,{clientX:x,clientY:y,button:b||0,buttons:down,bubbles:true,cancelable:true,view:window}));}
      return {move:function(dx,dy){place();x+=dx;y+=dy;send('mousemove');},
        press:function(b,on){if(on)down|=bits(b);else down&=~bits(b);send(on?'mousedown':'mouseup',b);},
        click:function(b){var me=this;send('mousemove');me.press(b,true);setTimeout(function(){me.press(b,false);},40);},
        wheel:function(dx,dy){var e=place();if(e)e.dispatchEvent(new WheelEvent('wheel',{clientX:x,clientY:y,deltaX:dx,deltaY:dy,deltaMode:0,buttons:down,bubbles:true,cancelable:true,view:window}));},
        at:function(){return [x,y];}};
    })();
    """
}
