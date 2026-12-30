import SwiftTerm
import UIKit

/// The toolbar above the keyboard: keys a phone keyboard lacks (Esc, Ctrl, Tab, arrows,
/// common symbols) and a key that really hides the keyboard. Replaces SwiftTerm's own
/// accessory, whose last key swapped in a function-key keyboard instead of hiding.
final class KeyBar: UIInputView {
    struct Layout: Equatable {
        let stacked = UserDefaults.standard.bool(forKey: "keyBarStacked")
        let homeEnd = UserDefaults.standard.bool(forKey: "keyBarHomeEnd")
        let symbols = UserDefaults.standard.object(forKey: "keyBarSymbols") as? Bool ?? true
    }

    let layout: Layout
    private weak var session: Session?
    private let ctrlButton = UIButton(type: .system)
    private weak var pasteKey: UIButton?
    private let micKey = UIButton(type: .system)

    private let toolbarHeight: CGFloat

    init(session: Session, layout: Layout) {
        self.session = session
        self.layout = layout
        let stacked = layout.stacked
        toolbarHeight = stacked ? 2 * KeyRow.rowHeight : KeyRow.rowHeight
        super.init(frame: CGRect(x: 0, y: 0, width: 390, height: toolbarHeight), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        autoresizingMask = [.flexibleWidth]
        let scroll = KeyRow()
        let shortcutRow = stacked ? KeyRow() : scroll
        var row = scroll
        func key(_ title: String, icon: String = "", repeatable: Bool = false,
                 action: @escaping () -> Void) -> UIButton {
            let button = title == "Ctrl" ? ctrlButton : UIButton(type: .system)
            var cfg = UIButton.Configuration.gray()
            cfg.cornerStyle = .medium
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 11, bottom: 6, trailing: 11)
            if icon.isEmpty {
                cfg.attributedTitle = AttributedString(title, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 16, weight: .medium)]))
            } else {
                cfg.image = UIImage(systemName: icon, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
            }
            button.configuration = cfg
            button.accessibilityLabel = title == "Ctrl" ? "Control" : title
            button.addAction(UIAction { _ in UIDevice.current.playInputClick(); action() }, for: .primaryActionTriggered)
            if repeatable {
                let hold = ArrowHold(action: action)
                button.addGestureRecognizer(hold)
            }
            row.keys.addArrangedSubview(button)
            return button
        }

        _ = key("Esc") { [weak session] in session?.sendKeys(EscapeSequences.cmdEsc) }
        _ = key("Ctrl") { [weak self] in self?.toggleCtrl() }
        _ = key("Tab", icon: "arrow.right.to.line") { [weak session] in session?.sendKeys(EscapeSequences.cmdTab) }
        for direction in CursorKey.allCases {
            let button = key(direction.title, icon: direction.icon, repeatable: direction.isArrow) { [weak session] in
                session?.sendCursorKey(direction)
            }
            button.isHidden = !direction.isArrow && !layout.homeEnd
        }
        row = shortcutRow
        for symbol in ["|", "~", "/", "-", "_"] {
            let button = key(symbol) { [weak session] in session?.sendKeys(Array(symbol.utf8)) }
            button.isHidden = !layout.symbols
        }
        _ = key("^C") { [weak session] in session?.sendKeys([0x03]) }
        _ = key("^D") { [weak session] in session?.sendKeys([0x04]) }

        let fn = UIButton(type: .system)                          // F1-F12, in a menu: the row stays as it is
        var fc = UIButton.Configuration.gray()
        fc.cornerStyle = .medium
        fc.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 11, bottom: 6, trailing: 11)
        fc.attributedTitle = AttributedString("Fn", attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 16, weight: .medium)]))
        fn.configuration = fc
        fn.accessibilityLabel = String(localized: "Function keys")
        fn.showsMenuAsPrimaryAction = true
        fn.menu = UIMenu(title: "", options: .displayInline, children: KeyBar.functionKeys.enumerated().map { i, seq in
            UIAction(title: "F\(i + 1)") { [weak self] _ in self?.session?.sendKeys(Array(seq.utf8)) }
        } + [UIAction(title: String(localized: "Home")) { [weak self] _ in self?.session?.sendCursorKey(.home) },
             UIAction(title: String(localized: "End")) { [weak self] _ in self?.session?.sendCursorKey(.end) },
             UIAction(title: String(localized: "Page Up")) { [weak self] _ in self?.session?.sendKeys(Array("\u{1b}[5~".utf8)) },
             UIAction(title: String(localized: "Page Down")) { [weak self] _ in self?.session?.sendKeys(Array("\u{1b}[6~".utf8)) }])
        fn.preferredMenuElementOrder = .fixed
        shortcutRow.keys.addArrangedSubview(fn)

        let hide = UIButton(type: .system)
        var scrollTrailing = hide.leadingAnchor
        var hc = UIButton.Configuration.filled()
        hc.cornerStyle = .medium
        hc.image = UIImage(systemName: "keyboard.chevron.compact.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        hc.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
        hide.configuration = hc
        hide.accessibilityLabel = String(localized: "Hide keyboard")
        hide.addAction(UIAction { [weak self] _ in _ = self?.session?.view.resignFirstResponder() }, for: .touchUpInside)
        hide.translatesAutoresizingMaskIntoConstraints = false

        addSubview(scroll)
        if stacked {
            scrollTrailing = safeAreaLayoutGuide.trailingAnchor
            addSubview(shortcutRow)
        }
        addSubview(hide)

        let paste = UIButton(type: .system)
        var pc = UIButton.Configuration.gray()
        pc.cornerStyle = .medium
        pc.image = UIImage(systemName: "doc.on.clipboard")
        paste.configuration = pc
        paste.accessibilityLabel = String(localized: "Paste")
        paste.accessibilityHint = String(localized: "Touch and hold for selection and copy options.")
        pasteKey = paste
        paste.addAction(UIAction { [weak session] _ in
            guard let v = session?.view else { return }
            if v.selectionActive { v.copy(nil); UINotificationFeedbackGenerator().notificationOccurred(.success) } else { v.paste(nil) }
        }, for: .primaryActionTriggered)
        paste.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak session] completion in
            guard let view = session?.view else { completion([]); return }
            completion([
                UIAction(title: String(localized: "Select All Output")) { [weak view] _ in view?.selectAll(nil) },
                UIAction(title: String(localized: "Copy Selection"), attributes: view.getSelection()?.isEmpty == false ? [] : .disabled) { [weak view] _ in view?.copy(nil) }
            ])
        }])
        // Claude Code's dictation: there only while it runs, beside Paste, so that no key moves.
        var mc = UIButton.Configuration.gray()
        mc.cornerStyle = .medium
        mc.image = UIImage(systemName: "mic.fill")
        micKey.configuration = mc
        micKey.accessibilityLabel = String(localized: "Dictate to Claude Code")
        micKey.addAction(UIAction { [weak session] _ in UIDevice.current.playInputClick(); session?.dictate() }, for: .primaryActionTriggered)
        micKey.isHidden = true
        let ends = UIStackView(arrangedSubviews: [micKey, paste])
        ends.spacing = 6
        ends.translatesAutoresizingMaskIntoConstraints = false
        addSubview(ends)
        NSLayoutConstraint.activate([
            ends.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            ends.trailingAnchor.constraint(equalTo: scrollTrailing, constant: -6),
        ])
        scrollTrailing = ends.leadingAnchor
        NSLayoutConstraint.activate([
            // (the safe area: on its side the Dynamic Island covers the row's ends)
            hide.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -6),
            hide.centerYAnchor.constraint(equalTo: shortcutRow.centerYAnchor),
            scroll.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: scrollTrailing, constant: -6),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            heightAnchor.constraint(equalToConstant: toolbarHeight),
        ])
        if stacked {
            NSLayoutConstraint.activate([
                shortcutRow.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
                shortcutRow.trailingAnchor.constraint(equalTo: hide.leadingAnchor, constant: -6),
                shortcutRow.topAnchor.constraint(equalTo: scroll.bottomAnchor),
            ])
        }
        updateCtrl()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: toolbarHeight)
    }

    override func systemLayoutSizeFitting(_ targetSize: CGSize) -> CGSize {
        var size = super.systemLayoutSizeFitting(targetSize)
        size.height = toolbarHeight
        return size
    }

    /// What xterm sends for F1-F12.
    static let functionKeys = ["\u{1b}OP", "\u{1b}OQ", "\u{1b}OR", "\u{1b}OS", "\u{1b}[15~", "\u{1b}[17~",
                               "\u{1b}[18~", "\u{1b}[19~", "\u{1b}[20~", "\u{1b}[21~", "\u{1b}[23~", "\u{1b}[24~"]

    private func toggleCtrl() {
        guard let s = session else { return }
        s.ctrlArmed.toggle()
        updateCtrl()
    }

    /// While text is selected the Paste key copies it.
    func setCopy(_ on: Bool) {
        guard let key = pasteKey, var cfg = key.configuration else { return }
        cfg.image = UIImage(systemName: on ? "doc.on.doc" : "doc.on.clipboard")
        cfg.baseBackgroundColor = on ? .tintColor : nil
        cfg.baseForegroundColor = on ? .white : nil
        key.configuration = cfg
        key.accessibilityLabel = on ? String(localized: "Copy") : String(localized: "Paste")
    }

    func setMicrophone(_ on: Bool) { if micKey.isHidden == on { micKey.isHidden = !on } }

    func updateCtrl() {
        guard var cfg = ctrlButton.configuration else { return }
        cfg.baseBackgroundColor = session?.ctrlArmed == true ? .tintColor : nil
        cfg.baseForegroundColor = session?.ctrlArmed == true ? .white : nil
        ctrlButton.configuration = cfg
    }
}

/// Each row scrolls independently when its keys do not fit the keyboard width.
private final class KeyRow: UIScrollView {
    static let rowHeight: CGFloat = 46
    let keys = UIStackView()

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        showsHorizontalScrollIndicator = false
        keys.spacing = 6
        keys.translatesAutoresizingMaskIntoConstraints = false
        addSubview(keys)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: KeyRow.rowHeight),
            keys.leadingAnchor.constraint(equalTo: contentLayoutGuide.leadingAnchor, constant: 6),
            keys.trailingAnchor.constraint(equalTo: contentLayoutGuide.trailingAnchor, constant: -6),
            keys.centerYAnchor.constraint(equalTo: frameLayoutGuide.centerYAnchor),
            keys.heightAnchor.constraint(equalToConstant: 34),
            contentLayoutGuide.heightAnchor.constraint(equalTo: frameLayoutGuide.heightAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

enum CursorKey: CaseIterable {
    case home, end, up, down, left, right

    var title: String {
        switch self {
        case .up: return String(localized: "Up arrow")
        case .down: return String(localized: "Down arrow")
        case .left: return String(localized: "Left arrow")
        case .right: return String(localized: "Right arrow")
        case .home: return String(localized: "Home")
        case .end: return String(localized: "End")
        }
    }

    var icon: String {
        switch self {
        case .up: return "arrow.up"
        case .down: return "arrow.down"
        case .left: return "arrow.left"
        case .right: return "arrow.right"
        case .home, .end: return ""
        }
    }

    var isArrow: Bool { self != .home && self != .end }

    func bytes(application: Bool) -> [UInt8] {
        switch self {
        case .up: return application ? EscapeSequences.moveUpApp : EscapeSequences.moveUpNormal
        case .down: return application ? EscapeSequences.moveDownApp : EscapeSequences.moveDownNormal
        case .left: return application ? EscapeSequences.moveLeftApp : EscapeSequences.moveLeftNormal
        case .right: return application ? EscapeSequences.moveRightApp : EscapeSequences.moveRightNormal
        case .home: return application ? EscapeSequences.moveHomeApp : EscapeSequences.moveHomeNormal
        case .end: return application ? EscapeSequences.moveEndApp : EscapeSequences.moveEndNormal
        }
    }
}

/// A recognized hold cancels the button's tap. Scrolling before the hold delay sends no keys.
private final class ArrowHold: UILongPressGestureRecognizer {
    private let repeatAction: () -> Void
    private var timer: Timer?

    init(action: @escaping () -> Void) {
        repeatAction = action
        super.init(target: nil, action: nil)
        minimumPressDuration = 0.4
        addTarget(self, action: #selector(track))
    }

    @objc private func track() {
        switch state {
        case .began:
            repeatAction()
            let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] timer in
                guard let self, let view = self.view, let window = view.window,
                      window.windowScene?.activationState == .foregroundActive,
                      view.bounds.contains(self.location(in: view)) else { timer.invalidate(); return }
                self.repeatAction()
            }
            self.timer = timer
            RunLoop.main.add(timer, forMode: .common)
        case .ended, .cancelled, .failed: stop()
        default: break
        }
    }

    private func stop() { timer?.invalidate(); timer = nil }

    override func reset() {
        stop()
        super.reset()
    }
}

extension Notification.Name {
    static let lxKeyBarLayoutChanged = Notification.Name("lxKeyBarLayoutChanged")
}
