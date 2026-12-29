import Foundation
import SwiftTerm
import UserNotifications
import UIKit
import SafariServices

/// One Debian shell: a terminal view (SwiftTerm) on one end, the core's session (a bash on
/// a pty, in its own thread) on the other. The output of the last minutes is kept, so a
/// session resumed from its snapshot shows what it showed before.
final class Session: NSObject, ObservableObject, Identifiable, TerminalViewDelegate, UIGestureRecognizerDelegate {
    let id: String
    /// Runs in the accelerated engine (WebEngine: WebAssembly in WebKit, JIT-compiled) instead
    /// of the interpreter. Its root is the engine's own copy, kept by the engine.
    let accelerated: Bool
    /// The distribution it runs (Distros.swift); Debian unless chosen otherwise.
    let distro: Distro
    private(set) var webID: Int?                 // its session in the accelerated engine
    private var webRunning: Bool { webID != nil }
    static var accelTabs = 0                      // (CI: -accel)
    /// Set for a program that only serves a window of the desktop (Store.services).
    var service: String?
    @Published var title = "bash"
    @Published var exited = false
    private(set) var handle: OpaquePointer?
    private(set) var resumed = false
    private var size: (cols: Int, rows: Int)?    // the view's last size: sent again once the shell runs
    var ctrlArmed = false                         // the key bar's Ctrl: applies to the next key
    private weak var keyBar: KeyBar?
    private var dropTarget: TerminalDrop?
    private var pinchStartSize: Double?
    lazy var view: TerminalView = makeView()

    private let lock = NSLock()
    private var pending = TerminalOutput()
    private var flushQueued = false
    private var history = [UInt8]()              // the last output, replayed on resume
    private static let historyMax = 256 * 1024

    init(id: String = UUID().uuidString, accelerated: Bool = false, distro: Distro = .debian) {
        self.id = id
        self.distro = distro
        self.accelerated = accelerated && distro.builtIn           // (the accelerated engine runs Debian)
        super.init()
        title = shortName
    }

    /// The tab's name at the prompt: the distribution's ("Debian", "AlmaLinux").
    var shortName: String { distro.name.components(separatedBy: " ").first ?? distro.name }

    private static let shells: Set<String> = ["", "bash", "sh", "dash", "ash", "zsh", "fish", "busybox", "login"]

    func atPrompt(_ program: String) -> Bool { Session.shells.contains(program) }

    /// What the tab shows for its foreground program: the distribution's name while it is a shell.
    func tabTitle(_ program: String) -> String { Session.shells.contains(program) ? shortName : program }

    var snapPath: String { Store.sessionsDir.appendingPathComponent("\(id).snap").path }
    var logPath: URL { Store.sessionsDir.appendingPathComponent("\(id).log") }

    private func makeView() -> TerminalView {
        _ = ShellTerminalView.caretOnCursor
        let tv = ShellTerminalView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        tv.accessibilityIdentifier = "terminal"
        tv.terminalDelegate = self
        Theme.of(distro).apply(to: tv)
        tv.font = Settings.font
        tv.getTerminal().setCursorStyle(Settings.cursor)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        tv.addGestureRecognizer(pinch)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshFontSize), name: .lxFontSizeChanged, object: nil)
        Session.watchKeyboard()                                    // (from the first tab on: showKeyboard knows)
        tv.onSelection = { [weak self] on in
            self?.keyBar?.setCopy(on)
            if !on { self?.flush() }                              // (what was printed meanwhile)
        }
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self                                       // (alongside SwiftTerm's own taps)
        tv.addGestureRecognizer(tap)
        let drop = TerminalDrop(self)                              // files dragged in from other apps (FileDrop.swift)
        dropTarget = drop
        tv.addInteraction(UIDropInteraction(delegate: drop))
        installKeyBar(on: tv)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshKeyBar), name: .lxKeyBarLayoutChanged, object: nil)
        return tv
    }

    private func installKeyBar(on terminal: TerminalView) {
        // The keyboard host takes its accessory height when the view is installed.
        let layout = KeyBar.Layout()
        // (asked of the view itself: one made while another was being made kept SwiftTerm's own
        // bar, F1 and a key page instead of ^C, ^D and Paste, as on the desktop in build 132)
        if let bar = terminal.inputAccessoryView as? KeyBar, bar.layout == layout { keyBar = bar; return }
        let bar = KeyBar(session: self, layout: layout)
        keyBar = bar
        if terminal.selectionActive { bar.setCopy(true) }          // (never through `view` in here: it is still being made)
        terminal.inputAccessoryView = bar
        if terminal.isFirstResponder { terminal.reloadInputViews() }
    }

    @objc func refreshKeyBar() {
        installKeyBar(on: view)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    /// A tap on the terminal brings the keyboard back after it was hidden.
    @objc private func tapped(_ g: UITapGestureRecognizer) {
        if (view as? ShellTerminalView)?.tapped(g.location(in: view)) == true { return }
        showKeyboard()
    }

    /// The keyboard for this tab, also when the view still holds the focus but the keyboard
    /// went away (after Safari's sheet for a sign-in, say): then it is asked for again.
    func showKeyboard() {
        Session.watchKeyboard()
        installKeyBar(on: view)
        if view.isFirstResponder {
            if Session.keyboardVisible { return }
            _ = view.resignFirstResponder()
        }
        _ = view.becomeFirstResponder()
    }

    nonisolated(unsafe) static var keyboardVisible = false        // (main thread only)
    nonisolated(unsafe) private static var watching = false
    static func watchKeyboard() {
        guard !watching else { return }
        watching = true
        NotificationCenter.default.addObserver(forName: UIResponder.keyboardDidShowNotification, object: nil, queue: .main) { _ in keyboardVisible = true }
        NotificationCenter.default.addObserver(forName: UIResponder.keyboardDidHideNotification, object: nil, queue: .main) { _ in keyboardVisible = false }
    }

    /// The last `n` bytes of output as text (screenshot tour).
    func tail(_ n: Int) -> String {
        lock.lock(); defer { lock.unlock() }
        return String(decoding: history.suffix(n), as: UTF8.self)
    }

    func sendCursorKey(_ key: CursorKey) {
        guard view.isFirstResponder else { return }
        sendKeys(key.bytes(application: view.getTerminal().applicationCursor))
    }

    /// Keys from the key bar (Ctrl applies to them too).
    func sendKeys(_ bytes: [UInt8]) {
        if exited { restart(); return }
        var b = bytes
        if ctrlArmed, b.count == 1 { b = [Session.ctrl(b[0])]; ctrlArmed = false; keyBar?.updateCtrl() }
        if webRunning { WebEngine.shared.input(self, b); return }
        guard let handle else { return }
        feed(handle, b[...])
    }

    /// Keys and pastes to the terminal, which holds 64 KB not read yet and drops the rest: a long
    /// paste goes in pieces, as it is read. Ctrl-C drops what has not gone in yet.
    private var unsent: [UInt8] = []
    private func feed(_ h: OpaquePointer, _ data: ArraySlice<UInt8>) {
        if data.count == 1, data.first == 3 { unsent = [] }
        if unsent.isEmpty, data.count <= 16_384 { Session.input(h, data); return }
        let going = !unsent.isEmpty
        unsent += data
        if !going { pump(h) }
    }
    private func pump(_ h: OpaquePointer) {
        guard handle == h, !exited else { unsent = []; return }
        let room = 32_768 - Int(lx_session_pending(h))
        if room > 0 {
            Session.input(h, unsent.prefix(room))
            unsent.removeFirst(min(room, unsent.count))
        }
        if !unsent.isEmpty { Pause.after(0.02) { [weak self] in self?.pump(h) } }
    }
    private static func input(_ h: OpaquePointer, _ data: ArraySlice<UInt8>) {
        data.withUnsafeBufferPointer { b in
            b.baseAddress?.withMemoryRebound(to: CChar.self, capacity: b.count) { lx_session_input(h, $0, b.count) }
        }
    }

    static func ctrl(_ c: UInt8) -> UInt8 {
        switch c {
        case UInt8(ascii: "a")...UInt8(ascii: "z"): return c - 96
        case UInt8(ascii: "A")...UInt8(ascii: "Z"): return c - 64
        case UInt8(ascii: "["), UInt8(ascii: "3"): return 0x1b
        case UInt8(ascii: " "), UInt8(ascii: "2"), UInt8(ascii: "@"): return 0
        case UInt8(ascii: "\\"), UInt8(ascii: "4"): return 0x1c
        case UInt8(ascii: "]"), UInt8(ascii: "5"): return 0x1d
        case UInt8(ascii: "?"), UInt8(ascii: "8"): return 0x7f
        default: return c
        }
    }

    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        updatePinch(g.state, scale: Double(g.scale))
    }

    // UIKit reports cumulative scale. Preview it on this terminal without rebuilding
    // the SwiftUI host, which would dismiss the keyboard and cancel the gesture.
    func updatePinch(_ state: UIGestureRecognizer.State, scale: Double) {
        if state == .began { pinchStartSize = Settings.fontSize }
        guard let start = pinchStartSize else { return }
        switch state {
        case .began, .changed, .ended:
            let size = Settings.boundedFontSize(start * scale)
            showFontSize(size)
            if state == .ended {
                pinchStartSize = nil
                Settings.fontSize = size
            }
        case .cancelled, .failed:
            pinchStartSize = nil
            refreshFontSize()
        default: break
        }
    }

    @objc private func refreshFontSize() {
        showFontSize(Settings.fontSize)
    }

    private func showFontSize(_ size: Double) {
        let points = CGFloat(size)
        if view.font.pointSize != points { view.font = view.font.withSize(points) }
    }

    private var links: [SessionLink] = []                         // what the engine holds, one per shell started
    private var typeAfterStart: String?
    /// Keys typed once the shell is up (Shortcuts).
    func typeWhenStarted(_ s: String) {
        if handle != nil || webRunning {
            Pause.after(0.8) { [weak self] in self?.sendKeys(Array(s.utf8)) }
        } else { typeAfterStart = s }
    }

    /// Starts the shell (resumed from its snapshot when there is one).
    func start() {
        if !distro.builtIn, typeAfterStart == nil,                 // (Arch Linux ARM: the rest of its setup, in view)
           FileManager.default.fileExists(atPath: distro.root.appendingPathComponent(".lxterm-firstrun").path) {
            typeAfterStart = "sh /tmp/lxterm-setup.sh\r"
        }
        defer {
            if let t = typeAfterStart, handle != nil || webRunning {
                typeAfterStart = nil
                Pause.after(1.2) { [weak self] in self?.sendKeys(Array(t.utf8)) }
            }
        }
        guard handle == nil, !webRunning else { return }
        exited = false
        if accelerated {
            let term = view.getTerminal()
            lock.lock(); history.removeAll(); lock.unlock()
            webID = WebEngine.shared.start(self, cols: size?.cols ?? max(term.cols, 20), rows: size?.rows ?? max(term.rows, 5))
            if ProcessInfo.processInfo.arguments.contains("-accel") || ProcessInfo.processInfo.arguments.contains("-accel2") { accelTest() }
            return
        }
        let link = SessionLink(self)
        links.append(link)
        let ctx = Unmanaged.passRetained(link).toOpaque()         // (kept for good, a few bytes: programs may print after the tab closed)
        var res: Int32 = 0
        let term = view.getTerminal()
        let cols = Int32(max(term.cols, 20)), rows = Int32(max(term.rows, 5))
        var old: [UInt8] = []
        if FileManager.default.fileExists(atPath: snapPath), let log = try? Data(contentsOf: logPath) {
            old = [UInt8](log.suffix(Session.historyMax))
        }
        lock.lock(); history = old; lock.unlock()                  // (before the shell: it prints on its own thread)
        lx_engine_prepare_root(distro.root.path)                  // (the DNS servers of the network the phone is on now)
        handle = lx_session_start(distro.builtIn ? nil : distro.root.path, snapPath, cols, rows, { ctx, s, n in
            guard let ctx, let s else { return }
            let link = Unmanaged<SessionLink>.fromOpaque(ctx).takeUnretainedValue()
            link.use { $0.output(UnsafeRawPointer(s), n) }
            link.waitForRoom()
        }, { ctx in
            guard let ctx else { return }
            Unmanaged<SessionLink>.fromOpaque(ctx).takeUnretainedValue().use { me in DispatchQueue.main.async { me.shellEnded() } }
        }, ctx, service != nil ? 1 : 0, &res)
        if service != nil { lx_session_whole(handle) }
        resumed = res != 0
        if handle == nil {                                         // (no blank tab: say why)
            let root = distro.root.path
            let sh = FileManager.default.fileExists(atPath: root + "/bin/bash") ? "/bin/bash" : "/bin/sh"
            notice(String(localized: "The shell could not be started (\(sh) in \(distro.name)). Repair keeps your files in /root and /home: Settings › Distributions."))
            let d = distro
            DispatchQueue.main.async { NotificationCenter.default.post(name: .lxCannotStart, object: d.id) }
        }
        if let size, let handle { lx_session_resize(handle, Int32(size.cols), Int32(size.rows)) }
        if ProcessInfo.processInfo.arguments.contains("-demo"), !resumed { demo() }
        if resumed, !old.isEmpty {
            view.feed(byteArray: old[...])                    // what it showed before
        } else if !old.isEmpty {
            lock.lock(); history.removeFirst(min(old.count, history.count)); lock.unlock()
        }
    }

    /// For screenshots (launch argument -demo): a few commands typed as a user would.
    private func demo() {
        let cmds = ["head -n 2 /etc/os-release\r", "python3 -c 'import sys; print(sys.version)'\r", "tmux\r", "echo inside tmux: $TMUX\r", "ls /\r"]
        DispatchQueue.global().async { [weak self] in
            Thread.sleep(forTimeInterval: 2)
            for c in cmds {
                guard let self, let h = self.handle else { return }
                for ch in c.utf8 { var b = CChar(bitPattern: ch); lx_session_input(h, &b, 1); Thread.sleep(forTimeInterval: 0.03) }
                Thread.sleep(forTimeInterval: 3)
            }
        }
    }

    /// A line from the app (dimmed), shown in the terminal without reaching the shell.
    func notice(_ text: String) {
        view.feed(text: "\r\n\u{1b}[2m[" + text + "]\u{1b}[0m\r\n")
    }

    /// Output of the accelerated engine.
    func webOutput(_ d: Data) {
        d.withUnsafeBytes { p in if let b = p.baseAddress, p.count > 0 { output(b, p.count) } }
    }

    /// CI (launch argument -accel): commands typed into the accelerated shell; what it shows
    /// goes to Documents/accel.log.
    private func accelTest() {
        Session.accelTabs += 1
        let tab = Session.accelTabs
        let again = ProcessInfo.processInfo.arguments.contains("-accel2")   // (the second launch: is the root still there?)
        let cmds = again ? ["echo second launch; cat /root/accel-mark; ls /root/Files\r"] : tab > 1 ? ["echo second tab; cat /root/Files/hello.txt; sleep 8; ls /root/Files\r"] : ["uname -a; head -n 2 /etc/os-release; date > /root/accel-mark\r",
                    "python3 -c 'import time; t=time.time(); s=sum(i*i for i in range(2000000)); print(\"py loop\", round(time.time()-t, 2), \"s\")'\r",
                    "curl -sI https://deb.debian.org/ | head -n 1\r",
                    "echo hello from Linux > /root/Files/hello.txt; ls -la /root/Files; cat /root/Files/hello.txt\r",
                    "(cd /root/Files && python3 -m http.server 8000 > /tmp/srv.log 2>&1 &) ; for i in $(seq 40); do curl -s http://localhost:8000/ > /tmp/o && break; sleep 2; done; head -n 6 /tmp/o; cat /tmp/srv.log; time python3 -c pass\r",
                    "apt-get update 2>&1 | tail -n 3\r"]
        let log = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(tab > 1 ? "accel-\(tab).log" : "accel.log")
        var i = 0, titles = ""
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            i += 1
            if !titles.hasSuffix(" " + self.title) { titles += " " + self.title }
            try? Data((self.tail(64 * 1024) + "\n[titles]" + titles + "\n").utf8).write(to: log)
            if i >= 20, i % 25 == 20, (i - 20) / 25 < cmds.count { WebEngine.shared.input(self, Array(cmds[(i - 20) / 25].utf8)) }
        }
    }

    private func output(_ p: UnsafeRawPointer, _ n: Int) {
        let bytes = UnsafeRawBufferPointer(start: p, count: n)
        lock.lock()                                               // (two programs may print at once, each on its own thread)
        if bytes.contains(0x1b) || !oscCarry.isEmpty { scanNotifications(bytes) }
        pending.append(contentsOf: bytes)
        history.append(contentsOf: bytes)
        lastOutput = Date()
        if history.count > Session.historyMax + 64 * 1024 { history.removeFirst(history.count - Session.historyMax) }
        let schedule = !flushQueued
        flushQueued = true
        lock.unlock()
        if schedule {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(8)) { [weak self] in self?.flush() }
        }
    }

    /// While text is selected the screen stands still (up to 4 MB of output), as in other terminals.
    private func flush(evenSelected: Bool = false) {
        lock.lock()
        if !evenSelected, view.selectionActive, pending.count < 4 << 20 { flushQueued = false; held = true; lock.unlock(); return }
        // (a piece at a time, so that keys and touches come between them)
        let data = pending.take(all: evenSelected)
        flushQueued = pending.count > 0
        let more = flushQueued
        held = view.selectionActive
        lock.unlock()
        for part in data { view.feed(byteArray: part[...]) }
        if !data.isEmpty { (view as? ShellTerminalView)?.followClear() }
        updateTitle()
        if more { DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(1)) { [weak self] in self?.flush() } }
    }

    private var held = false                                       // (text is selected: more may wait, see flush)
    var waiting: Int { lock.lock(); defer { lock.unlock() }; return pending.count }
    /// More output waits than the screen takes in: the program that prints waits a little, as with a
    /// real terminal (`yes` filled the memory until iOS ended the app).
    var full: Bool { lock.lock(); defer { lock.unlock() }; return pending.count > (held ? 5 << 20 : 1 << 20) }

    /// A program other than the shell is in the foreground (Awake: the screen stays on).
    var runningProgram: Bool { handle != nil && !exited && !Session.shells.contains(program) }

    /// The foreground program's name ("bash" at the prompt).
    var program: String {
        guard let handle, !exited else { return "" }
        var buf = [CChar](repeating: 0, count: 64)
        lx_session_title(handle, &buf, 64)
        return String(cString: buf)
    }

    private var lastOutput = Date.distantPast
    /// Seconds since the shell last printed something (KeepRunning: is the command working?).
    var secondsSinceOutput: Double {
        lock.lock(); defer { lock.unlock() }
        return Date().timeIntervalSince(lastOutput)
    }

    private func updateTitle() {
        guard let handle else { return }
        var buf = [CChar](repeating: 0, count: 64)
        lx_session_title(handle, &buf, 64)
        let t = tabTitle(String(cString: buf))
        if t != title { title = t }
    }

    func shellEnded() {
        if service != nil, let handle { lx_session_close(handle) }   // (what the program left running goes too)
        handle = nil
        webID = nil
        exited = true
        flush(evenSelected: true)                                  // (its last words before ours)
        try? FileManager.default.removeItem(atPath: snapPath)
        if service != nil {
            view.feed(text: "\r\n\u{1b}[2m" + String(localized: "[it has ended]") + "\u{1b}[0m\r\n")
            MainActor.assumeIsolated { Desktop.shared.serviceEnded(self) }
            return
        }
        view.feed(text: "\r\n\u{1b}[2m" + String(localized: "[the shell has ended — tap to start a new one]") + "\u{1b}[0m\r\n")
    }

    func restart() {
        guard exited, service == nil else { return }
        start()
    }

    /// Saves the shell to its snapshot (and what it showed). 0 saved, 1 busy, -1 failed.
    @discardableResult
    func save() -> Int32 {
        if webRunning { DispatchQueue.main.async { WebEngine.shared.save() }; return 0 }
        guard let handle else { return -1 }
        let r = lx_session_save(handle)
        if r == 0 {
            lock.lock()
            let h = Data(history)
            lock.unlock()
            try? h.write(to: logPath, options: .atomic)
        }
        return r
    }

    func close() {
        if webRunning { WebEngine.shared.close(self); webID = nil }
        for l in links { l.cut() }                                // (first: nothing reaches this session any more)
        links = []
        if let handle { lx_session_close(handle) }
        handle = nil
        try? FileManager.default.removeItem(atPath: snapPath)
        try? FileManager.default.removeItem(at: logPath)
    }

    func applySettings() {
        Theme.of(distro).apply(to: view)
        view.font = Settings.font
        view.getTerminal().setCursorStyle(Settings.cursor)
    }

    // MARK: notifications from programs (OSC 9, OSC 777;notify: `notify`, Claude Code)

    private var oscCarry: [UInt8] = []                             // (a sequence split between reads)

    /// ESC ] 9 ; text BEL, or ESC ] 777 ; notify ; title ; text BEL (also ending in ESC \):
    /// an iPhone notification when Pocket Distro is not on the screen.
    private func scanNotifications(_ bytes: UnsafeRawBufferPointer) {
        var b = oscCarry; b.append(contentsOf: bytes); oscCarry = []
        var i = 0
        while i + 1 < b.count {
            guard b[i] == 0x1b, b[i + 1] == 0x5d else { i += 1; continue }        // ESC ]
            var j = i + 2, end = -1
            while j < b.count { if b[j] == 0x07 { end = j; break }; if b[j] == 0x1b, j + 1 < b.count, b[j + 1] == 0x5c { end = j; break }; j += 1 }
            if end < 0 { if b.count - i < 4096 { oscCarry = Array(b[i...]) }; return }
            let body = String(decoding: b[(i + 2)..<end], as: UTF8.self)
            if body.hasPrefix("9;"), !body.hasPrefix("9;4;") { notify(nil, String(body.dropFirst(2))) }   // (9;4: progress, not a note)
            else if body == "777;pbpaste" {                                       // pbpaste: the clipboard as one line of base64
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    guard self.askedHere() else { if self.webRunning { self.sendKeys([13]) }; return }
                    let text = UIPasteboard.general.string ?? ""
                    self.sendKeys(Array((Data(text.utf8).base64EncodedString() + "\r").utf8))
                }
            }
            else if body.hasPrefix("777;mic;") {                                  // arecord, rec: the microphone
                let ask = String(body.dropFirst(8))
                DispatchQueue.main.async { [weak self] in if let self, self.askedHere() { Microphone.start(ask, root: self.distro.root) } }
            }
            else if body.hasPrefix("777;open;") { let link = String(body.dropFirst(9)); DispatchQueue.main.async { [weak self] in if self?.webRunning == true || self?.askedHere() == true { Session.openLink(link) } } }   // xdg-open
            else if body.hasPrefix("777;notify;") {
                let f = body.dropFirst(11).split(separator: ";", maxSplits: 1).map(String.init)
                notify(f.first, f.count > 1 ? f[1] : "")
            }
            i = end + 1
        }
    }

    /// Whether pbpaste or xdg-open of this distribution asked, not a text that only looks like it (a
    /// file shown with cat, a server reached with ssh): those two leave a mark first, used up here.
    private func askedHere() -> Bool {
        let f = distro.root.appendingPathComponent("tmp/.lxterm-asks")
        guard let d = (try? FileManager.default.attributesOfItem(atPath: f.path))?[.modificationDate] as? Date else { return false }
        try? FileManager.default.removeItem(at: f)
        return abs(d.timeIntervalSinceNow) < 20
    }

    /// (from the engine's thread: the tab's title is read on the main one)
    private func notify(_ heading: String?, _ body: String) {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            let title = heading ?? self?.title ?? ""
            if UIApplication.shared.applicationState == .active {      // (asked here, on screen: in the background iOS cannot ask)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
                return
            }
            let c = UNMutableNotificationContent()
            c.title = title.isEmpty ? "Pocket Distro" : title
            c.body = String(text.prefix(300))
            c.sound = .default
            let center = UNUserNotificationCenter.current()
            center.requestAuthorization(options: [.alert, .sound]) { ok, _ in
                if ok { center.add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil)) }
            }
        }
    }

    // MARK: TerminalViewDelegate

    /// “ ” ‘ ’ — – from the iPhone keyboard's smart punctuation: what a shell expects.
    static func plainPunctuation(_ data: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        guard data.contains(where: { $0 >= 0xE2 }), let s = String(bytes: data, encoding: .utf8) else { return data }
        let t = s.replacingOccurrences(of: "\u{201C}", with: "\"").replacingOccurrences(of: "\u{201D}", with: "\"")
                 .replacingOccurrences(of: "\u{201E}", with: "\"")
                 .replacingOccurrences(of: "\u{2018}", with: "'").replacingOccurrences(of: "\u{2019}", with: "'")
                 .replacingOccurrences(of: "\u{2014}", with: "--").replacingOccurrences(of: "\u{2013}", with: "-")
        return ArraySlice(Array(t.utf8))
    }

    func send(source: TerminalView, data inData: ArraySlice<UInt8>) {
        let isPaste = (source as? ShellTerminalView)?.isPasting == true
        if !inData.starts(with: [0x1b, 0x5b, 0x49]), !inData.starts(with: [0x1b, 0x5b, 0x4f]) { (source as? ShellTerminalView)?.dropSelection() }   // (typing: what it prints is to be seen; not the report that the keyboard came)
        let plainQuotes = UserDefaults.standard.object(forKey: "plainQuotes") as? Bool ?? true
        let data = !isPaste && plainQuotes ? Session.plainPunctuation(inData) : inData
        if exited { restart(); return }
        if !isPaste, ctrlArmed, data.count == 1 { sendKeys([data[data.startIndex]]); return }
        if webRunning { WebEngine.shared.input(self, Array(data)); return }
        guard let handle else { return }
        feed(handle, data)
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        size = (newCols, newRows)
        if webRunning { WebEngine.shared.resize(self, cols: newCols, rows: newRows) }
        if let handle { lx_session_resize(handle, Int32(newCols), Int32(newRows)) }
    }

    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func bell(source: TerminalView) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        // in the background, a bell (Claude Code waiting for you, a build done) becomes a note, at most once a minute
        if UIApplication.shared.applicationState != .active, Date().timeIntervalSince(lastBellNote) > 60 {
            lastBellNote = Date()
            notify(nil, String(localized: "Waiting for you"))
        }
    }
    private var lastBellNote = Date.distantPast
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}

    func clipboardCopy(source: TerminalView, content: Data) {
        if let s = String(data: content, encoding: .utf8) { UIPasteboard.general.string = s }
    }

    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) { Session.openLink(link) }

    /// A link from Linux (a tap on it, or xdg-open): a server in Linux in the app's browser
    /// (a window on the desktop), anything else in Safari.
    static func openLink(_ link: String) {
        guard let u = URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines)), ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { return }
        Diagnostics.note("open link \(u.host ?? "?")\(u.port.map { ":\($0)" } ?? "") local=\(BrowserView.isLocal(u))")
        if BrowserView.isLocal(u) { NotificationCenter.default.post(name: .lxOpenBrowser, object: u) }   // a server in Debian
        else { presentSafari(u) }
    }

    /// Safari inside the app: Pocket Distro stays on screen, so a sign-in that comes back to a
    /// server in Linux (Codex's, gh's, on localhost) finds it running; Safari itself would
    /// send the app to the background, where iOS pauses it.
    static func presentSafari(_ u: URL) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive }),
              var top = scene.keyWindow?.rootViewController else { UIApplication.shared.open(u); return }
        while let p = top.presentedViewController { top = p }
        if top is SFSafariViewController { UIApplication.shared.open(u); return }
        let vc = SFSafariViewController(url: u)
        vc.dismissButtonStyle = .close
        top.present(vc, animated: true)
    }

    /// A sign-in that is done puts its Safari page away.
    static func dismissSafari() {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              var top = scene.keyWindow?.rootViewController else { return }
        while let p = top.presentedViewController { top = p }
        if top is SFSafariViewController { top.dismiss(animated: true) }
    }
}

extension Notification.Name {
    static let lxFontSizeChanged = Notification.Name("lxFontSizeChanged")
    static let lxFontChanged = Notification.Name("lxFontChanged")
    /// A tab's shell could not be started (object: the distribution's id): Repair is offered.
    static let lxCannotStart = Notification.Name("lxCannotStart")
}

/// Keep complete chunks so feeding a frame never copies the unconsumed suffix.
/// The session lock protects both the chunks and the byte count.
struct TerminalOutput {
    private static let limit = 256 * 1024
    private var chunks: [[UInt8]] = []
    private(set) var count = 0

    mutating func append(contentsOf bytes: UnsafeRawBufferPointer) {
        var i = 0
        while i < bytes.count {
            if chunks.isEmpty || chunks.last?.count == Self.limit { chunks.append([]) }
            let last = chunks.count - 1
            let end = min(bytes.count, i + Self.limit - chunks[last].count)
            chunks[last].append(contentsOf: bytes[i..<end])
            count += end - i
            i = end
        }
    }

    mutating func take(all: Bool) -> [[UInt8]] {
        if all || chunks.count <= 1 {
            defer { chunks = []; count = 0 }
            return chunks
        }
        let part = chunks.removeFirst()
        count -= part.count
        return [part]
    }
}

/// What the engine holds instead of the session itself. Programs still print for a moment after
/// their tab was closed, and the session is gone by then (build 133 crashed there).
final class SessionLink: @unchecked Sendable {
    private let lock = NSLock()
    private var session: Session?

    init(_ s: Session) { session = s }

    /// `f` with the session, unless its tab was closed.
    func use(_ f: (Session) -> Void) {
        lock.lock(); defer { lock.unlock() }
        if let session { f(session) }
    }

    /// On the printing program's thread. Not for long: the app's main thread may be waiting for it.
    func waitForRoom() {
        if Thread.isMainThread { return }
        for _ in 0..<100 {
            var full = false                                      // (no Session held here: its last owner must be the main thread)
            use { full = $0.full }
            guard full else { return }
            usleep(2000)
        }
    }

    /// The tab closes. Waits for output that is being taken in.
    func cut() { lock.lock(); session = nil; lock.unlock() }
}
