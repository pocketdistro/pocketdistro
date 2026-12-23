import SwiftTerm
import UIKit

/// A tab's terminal: SwiftTerm's view, with selecting text as iOS does it. Touch and hold a word:
/// it is selected, moving the finger takes in more, and Copy appears. Each end has a dot to drag.
/// The selection stays until it is copied, tapped away or something is typed: what programs print
/// meanwhile waits (Session.flush), so the text under it does not move either.
final class ShellTerminalView: TerminalView {
    private(set) var isPasting = false
    /// Text was selected, or no longer is.
    var onSelection: ((Bool) -> Void)?

    override func paste(_ sender: Any?) {
        isPasting = true
        defer { isPasting = false }
        super.paste(sender)
    }

    // MARK: the cursor

    /// SwiftTerm tells iOS its caret is the whole view (caretRect, firstRect: bounds), so
    /// the system's caret and its keyboard-language bubble showed at the top of the screen,
    /// under the Dynamic Island, each time the keyboard came or went. They now sit on the
    /// terminal's cursor. (Not overridable from here: added to this class at run time.)
    static let caretOnCursor: Void = {
        for name in ["caretRectForPosition:", "firstRectForRange:"] {
            let sel = NSSelectorFromString(name)
            guard let m = class_getInstanceMethod(TerminalView.self, sel) else { continue }
            let block: @convention(block) (ShellTerminalView, AnyObject) -> CGRect = { v, _ in v.cursorRect() }
            class_addMethod(ShellTerminalView.self, sel, imp_implementationWithBlock(block), method_getTypeEncoding(m))
        }
    }()

    func cursorRect() -> CGRect {
        let c = getTerminal().getCursorLocation(), s = cell
        return CGRect(x: CGFloat(c.x) * s.width, y: bounds.minY + CGFloat(c.y) * s.height, width: 2, height: s.height)
    }

    /// One character's size. (Not the view's height / its rows: that is a little more, and far up
    /// in the scrollback the difference adds up to many rows.)
    private var cell: CGSize {
        let t = getTerminal(), f = getOptimalFrameSize()
        guard t.rows > 0, t.cols > 0, f.width > 0, f.height > 0 else { return CGSize(width: 8, height: 16) }
        return CGSize(width: f.width / CGFloat(t.cols), height: f.height / CGFloat(t.rows))
    }

    // MARK: a cleared screen

    /// `clear` also empties the scrollback, and SwiftTerm goes on showing where that was: after a
    /// long output the screen stayed empty until enough new lines had come. Brought back to the text.
    func followClear() {
        let t = getTerminal()
        guard !t.synchronizedOutputActive, !isTracking, contentOffset.y > CGFloat(t.buffer.yDisp + 1) * cell.height else { return }
        scrolled(source: t, yDisp: t.buffer.yDisp)
        setNeedsDisplay()
    }

    // MARK: the selection

    /// Its two ends in the scrollback, the first one first.
    private var ends: (first: Position, last: Position)? {
        guard let s = selection, s.active else { return nil }
        return Position.compare(s.start, s.end) == .after ? (s.end, s.start) : (s.start, s.end)
    }

    /// The character under a point (content coordinates: rows from the top of the scrollback).
    private func position(_ p: CGPoint) -> Position {
        Position(col: min(max(0, Int(p.x / cell.width)), getTerminal().cols - 1), row: max(0, Int(p.y / cell.height)))
    }

    private func isSelected(_ p: CGPoint) -> Bool {
        guard let e = ends else { return false }
        let q = position(p)
        return Position.compare(q, e.first) != .before && Position.compare(q, e.last) != .after
    }

    private static let breaks = Set<Character>(" \u{0}\t\"'`<>()[]{}|│┃║▌▐█─━")

    /// The word at a point: everything up to a space, a quote or a bracket (a path, an address, an option as a whole).
    private func word(_ p: CGPoint) -> (Position, Position)? {
        let t = getTerminal(), q = position(p)
        guard let line = t.getScrollInvariantLine(row: q.row + t.buffer.totalLinesTrimmed) else { return nil }
        func part(_ c: Int) -> Bool {
            guard c >= 0, c < t.cols else { return false }
            let ch = line[c]
            if ch.width == 0 { return true }                       // (the second half of a wide character)
            return !ShellTerminalView.breaks.contains(t.getCharacter(for: ch))
        }
        guard part(q.col) else { return nil }
        var a = q.col, b = q.col
        while part(a - 1) { a -= 1 }
        while part(b + 1) { b += 1 }
        return (Position(col: a, row: q.row), Position(col: min(b + 1, t.cols), row: q.row))
    }

    private func setSelection(_ a: Position, _ b: Position) {
        if selection?.active != true { super.selectAll(nil) }      // (turns on SwiftTerm's own drag of the ends too)
        selection?.selectionMode = .character
        setSelectionRange(start: a, end: b)
    }

    /// The selection and its menu go; what was printed meanwhile comes.
    func dropSelection() {
        guard selection?.active == true else { return }
        clearSelection()
        UIMenuController.shared.hideMenu()
        setNeedsDisplay()
    }

    private var shown = false, since = Date.distantPast
    override func selectionChanged(source: Terminal) {
        super.selectionChanged(source: source)
        DispatchQueue.main.async { [weak self] in                  // (after a layout that puts it back)
            guard let self else { return }
            let now = selection?.active == true
            placeDots()
            guard now != shown else { return }
            shown = now
            since = Date()
            onSelection?(now)
        }
    }

    /// A tap. True: it was for the selection (its menu comes back, or it goes away).
    func tapped(_ p: CGPoint) -> Bool {
        guard selection?.active == true else { return false }
        if Date().timeIntervalSince(since) < 0.6 { return true }   // (the double tap that made it)
        if isSelected(p) { showCopyMenu(); return true }
        dropSelection()
        return false
    }

    func showCopyMenu() {
        guard let e = ends, window != nil else { return }
        if !isFirstResponder { _ = becomeFirstResponder() }
        let top = CGFloat(e.first.row) * cell.height, bottom = CGFloat(e.last.row + 1) * cell.height
        let one = e.first.row == e.last.row
        let r = CGRect(x: one ? CGFloat(e.first.col) * cell.width : 0, y: top,
                       width: one ? max(cell.width, CGFloat(e.last.col - e.first.col) * cell.width) : bounds.width, height: bottom - top)
        let seen = r.intersection(bounds)
        guard !seen.isNull, seen.height > 1 else { return }        // (scrolled away)
        UIMenuController.shared.showMenu(from: self, rect: seen)
    }

    private var menuTurn = 0
    /// The menu again once the keyboard or the scrolling has come to rest.
    private func menuSoon() {
        menuTurn += 1
        let turn = menuTurn
        Pause.after(0.5) { [weak self] in
            guard let self, turn == menuTurn, selection?.active == true, !isTracking, !isDecelerating, hold.state != .changed, hold.state != .began else { return }
            showCopyMenu()
        }
    }

    // MARK: its dots

    private lazy var dots: [UIView] = (0..<2).map { _ in
        let v = UIView(frame: CGRect(x: 0, y: 0, width: 14, height: 14))
        v.backgroundColor = .tintColor
        v.layer.cornerRadius = 7
        v.layer.borderWidth = 2
        v.layer.borderColor = UIColor.white.cgColor
        v.isUserInteractionEnabled = false
        v.isHidden = true
        addSubview(v)
        return v
    }

    private func placeDots() {
        guard let e = ends else {
            if shown || !subviews.isEmpty { for d in dots { d.isHidden = true } }
            return
        }
        let c = cell
        dots[0].center = CGPoint(x: max(7, CGFloat(e.first.col) * c.width), y: CGFloat(e.first.row) * c.height - 3)
        dots[1].center = CGPoint(x: min(bounds.width - 7, CGFloat(e.last.col) * c.width), y: CGFloat(e.last.row + 1) * c.height + 3)
        for d in dots { d.isHidden = false; bringSubviewToFront(d) }
    }

    /// The end a finger is on, and the other one, which stays.
    private func grabbed(_ p: CGPoint) -> (end: Position, other: Position)? {
        guard let e = ends else { return nil }
        let c = cell
        func far(_ q: Position, _ below: CGFloat) -> CGFloat { hypot(CGFloat(q.col) * c.width - p.x, (CGFloat(q.row) + below) * c.height - p.y) }
        let a = far(e.first, 0.2), b = far(e.last, 0.8)
        guard min(a, b) < 40 else { return nil }
        return a < b ? (e.first, e.last) : (e.last, e.first)
    }

    // MARK: gestures

    /// SwiftTerm adds a drag of its own once text is selected and keeps it after the selection is
    /// gone: every drag then moved the selection, or sent arrow keys, instead of scrolling. It
    /// starts only on one of the two ends; there the scrolling waits, anywhere else it scrolls.
    private weak var selectionDrag: UIPanGestureRecognizer?
    private var stays: Position?

    private lazy var hold: UILongPressGestureRecognizer = {
        let g = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
        g.minimumPressDuration = 0.35
        return g
    }()
    private var holdReady = false

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard !holdReady, window != nil else { return }
        holdReady = true
        addGestureRecognizer(hold)
        panGestureRecognizer.addTarget(self, action: #selector(scrolledByHand(_:)))
    }

    override func addGestureRecognizer(_ g: UIGestureRecognizer) {
        if let pan = g as? UIPanGestureRecognizer, pan !== panGestureRecognizer, selection?.active == true {
            selectionDrag = pan
            pan.addTarget(self, action: #selector(dragged(_:)))
        }
        super.addGestureRecognizer(g)
    }

    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        if g === selectionDrag {
            let p = selectionDrag!.location(in: self), m = selectionDrag!.translation(in: self)
            guard let e = grabbed(CGPoint(x: p.x - m.x, y: p.y - m.y)) else { return false }
            stays = e.other
            return true
        }
        if let pan = g as? UIPanGestureRecognizer, selection?.active == true {
            let p = pan.location(in: self), m = pan.translation(in: self)
            if grabbed(CGPoint(x: p.x - m.x, y: p.y - m.y)) != nil { return false }
            return pan === panGestureRecognizer && super.gestureRecognizerShouldBegin(g)
        }
        if g === hold { return selection?.active != true && word(g.location(in: self)) != nil }
        if g is UILongPressGestureRecognizer { return selection?.active == true ? false : word(g.location(in: self)) == nil && super.gestureRecognizerShouldBegin(g) }   // (SwiftTerm's: Paste and Select, on an empty place)
        if let tap = g as? UITapGestureRecognizer, tap.numberOfTapsRequired == 1, !(tap.delegate is Session), isSelected(tap.location(in: self)) { return false }
        return super.gestureRecognizerShouldBegin(g)
    }

    /// (After SwiftTerm's own handler, which takes the first end when both are near.)
    @objc private func dragged(_ g: UIPanGestureRecognizer) {
        if g.state == .began { selection?.pivot = stays; UIMenuController.shared.hideMenu() }
        if g.state == .ended || g.state == .cancelled { menuSoon() }
    }

    @objc private func scrolledByHand(_ g: UIPanGestureRecognizer) {
        if g.state == .ended, selection?.active == true { menuSoon() }
    }

    private var origin: (Position, Position)?
    @objc private func held(_ g: UILongPressGestureRecognizer) { holding(g.state, g.location(in: self)) }

    /// (Apart from the gesture: for the tests.)
    func holding(_ state: UIGestureRecognizer.State, _ p: CGPoint) {
        switch state {
        case .began:
            guard let w = word(p) else { return }
            origin = w
            if !isFirstResponder { _ = becomeFirstResponder() }
            setSelection(w.0, w.1)
            UISelectionFeedbackGenerator().selectionChanged()
        case .changed:
            guard let w = origin, selection?.active == true else { return }
            let q = position(p)
            if Position.compare(q, w.0) == .before { setSelection(q, w.1) }
            else if Position.compare(q, w.1) == .after { setSelection(w.0, Position(col: q.col + 1, row: q.row)) }
            else { setSelection(w.0, w.1) }
        case .ended, .cancelled, .failed:
            origin = nil
            if selection?.active == true { showCopyMenu(); menuSoon() }   // (again when the keyboard has come: it moves the text)
        default: break
        }
    }

    // MARK: a new size

    private var lastSize = CGSize.zero
    /// SwiftTerm drops the selection with every change of the rows: the keyboard that came with the
    /// touch took it away. It is put back when the same text is still there.
    override func layoutSubviews() {
        let resized = bounds.size != lastSize, kept = resized ? ends : nil
        let text = kept == nil ? nil : getSelection()
        lastSize = bounds.size
        super.layoutSubviews()
        guard let kept, let text, selection?.active == false else { return }
        let n = getTerminal().rows
        for d in [0] + (1...max(1, n)).flatMap({ [-$0, $0] }) where kept.first.row + d >= 0 {
            setSelection(Position(col: kept.first.col, row: kept.first.row + d), Position(col: kept.last.col, row: kept.last.row + d))
            if getSelection() == text { menuSoon(); return }
        }
        clearSelection()
    }
}
