import SwiftUI
import UniformTypeIdentifiers
import UserNotifications
import WebKit

/// Pocket Distro Desktop (Pro): the app's own desktop, drawn by the app (not a Linux desktop
/// environment, which the interpreter would run far too slowly): windows that move and
/// resize, a taskbar, a start menu. Shell windows are the app's tabs (Store.sessions), so a
/// shell opened on the desktop is a tab in the usual view and back; page windows show the
/// servers running in the shells, VS Code (code-server) among them; Files browses the Linux
/// home folder and opens text files in an editor window.
@MainActor
final class Desktop: ObservableObject {
    static let shared = Desktop()

    enum Kind: Equatable {
        case shell(String)            // a session's id
        case page(URL)
        case vscode
        case files(String)            // a folder inside the distribution, e.g. /root
        case editor(String)           // a file inside the distribution
        case codex                    // Codex in the app's own chat window
    }

    struct Window: Identifiable, Equatable {
        let id = UUID()
        var kind: Kind
        var frame: CGRect
        var minimized = false
        var maximized = false
        var born = 0                  // (the taskbar's order: it does not change when a window comes to the front)
    }
    private var made = 0
    var inOrder: [Window] { windows.sorted { $0.born < $1.born } }

    @Published var windows: [Window] = [] { didSet {
        for i in windows.indices where windows[i].born == 0 { made += 1; windows[i].born = made }
        if restored { saveLayout() }
    } }   // back to front
    private var restored = false
    @Published var area = CGSize(width: 1024, height: 700)
    private var pages: [UUID: BrowserModel] = [:]
    private var keyboards: [UUID: LinuxKeyboard] = [:]            // (a Linux app's window: the iPhone's keyboard for it)

    static func isLinuxApp(_ u: URL) -> Bool { u.path.hasSuffix("vnc.html") }
    /// It is what the person sees now.
    static var shown: Bool { (UserDefaults.standard.bool(forKey: "desktop") || ProcessInfo.processInfo.arguments.contains("-desktop")) && Pro.shared.unlocked }

    /// (a window that is closing is drawn once more: nothing is kept for it)
    private func there(_ w: Window) -> Bool { windows.contains { $0.id == w.id } }

    func keyboard(_ w: Window) -> LinuxKeyboard {
        if let k = keyboards[w.id] { return k }
        let k = LinuxKeyboard(page(w).web)
        if there(w) { keyboards[w.id] = k }
        return k
    }

    /// A Linux app ended by itself (its own Quit): its display is gone, and its window goes too.
    private var displays = Set<Int>()
    var opening = Set<Int>() {                                     // (Linux apps that have not drawn yet)
        didSet { for p in opening.subtracting(oldValue) { openingSince[p] = Date() } }
    }
    private var openingSince: [Int: Date] = [:]
    /// (keeps the screen on; not for ever: one put aside before it drew is not watched)
    var isOpening: Bool {
        Launcher.windows.contains { l in
            guard let p = l.port, opening.contains(p), Date().timeIntervalSince(openingSince[p] ?? .distantPast) < 600 else { return false }
            return Store.shared?.serving(l.id) == true
        }
    }
    /// Linux apps asked to close: they may ask about unsaved work first (LinuxAppPage says so).
    @Published var closing: [UUID: Date] = [:]
    /// Windows with arrow keys on them (KeyPad), and the programs that had them last.
    @Published private(set) var pads = Set<UUID>()
    func togglePad(_ w: Window) {
        let on = !pads.contains(w.id)
        if on { pads.insert(w.id); keyboards[w.id]?.hide() } else { pads.remove(w.id) }
        guard let l = Desktop.linuxApp(w.kind) else { return }
        var had = Set(UserDefaults.standard.stringArray(forKey: "arrowPads") ?? []); let name = l.ofTab ? l.name : l.id
        if on { had.insert(name) } else { had.remove(name) }
        UserDefaults.standard.set(Array(had), forKey: "arrowPads")
    }
    @Published var asking: UUID?                                   // (an editor closed with changes in it: save them?)
    private var files: [UUID: TextFile] = [:]

    func file(_ w: Window, _ place: String) -> TextFile {
        if let f = files[w.id] { return f }
        let f = TextFile(place)
        if there(w) { files[w.id] = f }
        return f
    }

    /// The app goes to the background, where iOS may end it: what editors have not saved is kept.
    func keepDrafts() { for f in files.values { f.keepDraft() } }

    /// A file or folder got another name in a Files window: windows that show it follow.
    func renamed(_ from: String, to: String) {
        func new(_ p: String) -> String? { p == from ? to : p.hasPrefix(from + "/") ? to + p.dropFirst(from.count) : nil }
        for i in windows.indices {
            switch windows[i].kind {
            case .editor(let p): if let n = new(p) { files[windows[i].id]?.moved(to: n); windows[i].kind = .editor(n) }
            case .files(let p): if let n = new(p) { windows[i].kind = .files(n) }
            default: break
            }
        }
    }

    static func linuxApp(_ k: Kind) -> Launcher? {
        guard case .page(let u) = k, isLinuxApp(u) else { return nil }
        return Launcher.at(u.port)
    }

    /// A program that shows a page and that the desktop starts itself (JupyterLab, File Browser).
    static func webProgram(_ k: Kind) -> Launcher? {
        guard case .page(let u) = k, !isLinuxApp(u), BrowserView.isLocal(u) else { return nil }
        return Launcher.known.first { $0.port != nil && $0.port == u.port }
    }

    /// Its program ended: a Linux app that had drawn goes, window and all; one that never drew
    /// keeps its window, which says so.
    func serviceEnded(_ s: Session) {
        guard let l = Launcher.windows.first(where: { $0.id == s.service }), let port = l.port, l.ofTab || !opening.contains(port),
              Store.shared?.service(l.id) === s else { return }    // (not an earlier start's, heard of late)
        for w in windows where Desktop.linuxApp(w.kind)?.id == l.id { close(w.id, force: true) }
        Store.shared?.endService(l.id)
        LinuxPrograms.shared.ended(l.id)
    }

    /// iOS is short of memory: servers nobody looks at stop (JupyterLab may hold work: it stays).
    @Published var lowMemory = false
    @Published var dropProblem: String?
    func memoryWarning() {
        guard let store = Store.shared else { return }
        Diagnostics.note("memory warning, footprint \(Diagnostics.footprintMB()) MB, \(store.services.count) services")
        if !windows.contains(where: { $0.kind == .vscode }), !VSCode.shared.starting { store.endService("code-server") }
        if !windows.contains(where: { Desktop.webProgram($0.kind)?.id == "filebrowser" }) { store.endService("filebrowser") }
        lowMemory = windows.contains { Desktop.linuxApp($0.kind) != nil || $0.kind == .vscode }
    }

    func portsChanged(_ list: [Ports.Port]) {
        let now = Set(list.map(\.port).filter { (7010..<7100).contains($0) })
        // One that ended while it was opening: its window says so. One whose program still runs: iOS
        // took the port while the app was suspended; its page connects again by itself.
        let alive = Set(Launcher.windows.compactMap { l in Store.shared?.serving(l.id) == true ? l.port : nil })
        let gone = displays.subtracting(now).subtracting(opening).subtracting(alive)
        displays = now.union(displays.intersection(alive))
        for w in windows { if case .page(let u) = w.kind, Desktop.isLinuxApp(u), let p = u.port, gone.contains(p) { close(w.id, force: true) } }
    }
    private var cascade = 0

    var front: Window? { windows.last { !$0.minimized } }

    func page(_ w: Window) -> BrowserModel {
        if let m = pages[w.id] { return m }
        let m = BrowserModel()
        guard there(w) else { return m }
        pages[w.id] = m
        if w.kind == .vscode {
            // VS Code's sizes are a computer's: on a phone its page is laid out 25% wider and shown
            // at 80% (its viewport, not the web view's zoom, which left part of the window empty).
            // iOS opens its own picker for a <select>: VS Code's drawn list would show as well.
            let scale = UIDevice.current.userInterfaceIdiom == .phone ? "0.8" : "1.0"
            let css = ".monaco-select-box-dropdown-container{display:none!important}"
            let js = """
            (function(){var s=document.createElement('style');s.textContent='\(css)';(document.head||document.documentElement).appendChild(s);
            var v=document.querySelector('meta[name=viewport]');if(!v){v=document.createElement('meta');v.name='viewport';document.head.appendChild(v);}
            v.content='width=device-width, initial-scale=\(scale), minimum-scale=\(scale), maximum-scale=\(scale), user-scalable=no';})();
            """
            m.web.configuration.userContentController.addUserScript(WKUserScript(source: js, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
            // Until its extensions run (a minute or more at the first start) VS Code does not know the
            // chosen theme and shows a light one: told here that it is dark, unless a light one was chosen.
            do {
                let kind = VSCode.dark ? "dark" : "light"
                let first = """
                (function(){function go(){var m=document.getElementById('vscode-workbench-web-configuration');if(!m)return false;
                try{var c=JSON.parse(m.getAttribute('data-settings'));c.initialColorTheme={themeType:'\(kind)'};m.setAttribute('data-settings',JSON.stringify(c));}catch(e){}return true;}
                if(go())return;var o=new MutationObserver(function(){if(go())o.disconnect();});o.observe(document,{childList:true,subtree:true});})();
                """
                m.web.configuration.userContentController.addUserScript(WKUserScript(source: first, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            }
        }
        if case .page(let u) = w.kind, Desktop.isLinuxApp(u) {
            m.web.configuration.userContentController.addUserScript(WKUserScript(source: LinuxAppPage.script + TrackPad.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
            m.web.allowsBackForwardNavigationGestures = false
            m.web.scrollView.isScrollEnabled = false
        }
        switch w.kind {
        case .page(let u): m.load(u)
        case .vscode: m.load(VSCode.url)
        default: break
        }
        return m
    }

    /// A new window, cascaded from the last one, sized for its kind.
    func open(_ kind: Kind) {
        if case .shell(let id) = kind, let i = windows.firstIndex(where: { $0.kind == kind }) {
            windows[i].minimized = false; focus(windows[i].id); _ = id; return
        }
        if case .page(let u) = kind, Desktop.isLinuxApp(u), let i = windows.firstIndex(where: { $0.kind == kind }) {
            windows[i].minimized = false; focus(windows[i].id); return
        }
        if Desktop.webProgram(kind) != nil, let i = windows.firstIndex(where: { Desktop.webProgram($0.kind)?.port == Desktop.webProgram(kind)?.port }) {
            windows[i].minimized = false; focus(windows[i].id); return
        }
        if case .editor = kind, let i = windows.firstIndex(where: { $0.kind == kind }) {   // (a second one would show the file without what is typed in the first)
            windows[i].minimized = false; focus(windows[i].id); return
        }
        if kind == .vscode || kind == .codex, let i = windows.firstIndex(where: { $0.kind == kind }) {
            windows[i].minimized = false; focus(windows[i].id); return
        }
        let big: Bool = { switch kind { case .vscode, .page, .codex: return true; default: return false } }()
        let w = min(area.width - 40, big ? max(640, area.width * 0.7) : max(480, area.width * 0.5))
        let h = min(area.height - 40, big ? max(420, area.height * 0.8) : max(320, area.height * 0.6))
        let off = CGFloat(cascade % 6) * 32
        cascade += 1
        let frame = CGRect(x: min(24 + off, area.width - w), y: min(20 + off, area.height - h), width: w, height: h)
        windows.append(Window(kind: kind, frame: frame, maximized: area.width < 700))
        if let l = Desktop.linuxApp(kind), (UserDefaults.standard.stringArray(forKey: "arrowPads") ?? []).contains(l.ofTab ? l.name : l.id) { pads.insert(windows[windows.count - 1].id) }
    }

    /// To the front. The keyboard comes with it only from a tap in the window's content (or
    /// when it is up already): a tap on the title bar, its buttons, never opens it.
    func focus(_ id: UUID, keyboard: Bool = true) {
        guard let i = windows.firstIndex(where: { $0.id == id }) else { return }
        if i != windows.count - 1 {
            let w = windows.remove(at: i)
            windows.append(w)
        }
        for (k, v) in keyboards where k != id { v.hide() }
        if keyboard || keyboardUp { focusShell() }
    }

    private var terminals: [Session] { (Store.shared?.sessions ?? []) + (Store.shared?.services ?? []) }
    var keyboardUp: Bool { terminals.contains { $0.view.isFirstResponder } }

    /// The keyboard follows the front window: its shell takes it; any other window puts it away.
    func focusShell() {
        guard let w = front, case .shell(let id) = w.kind, let s = Store.shared?.session(id) else {
            // only a terminal gives the keyboard back: a web page (VS Code) keeps the one its tap opened
            for t in terminals where t.view.isFirstResponder { _ = t.view.resignFirstResponder() }
            return
        }
        DispatchQueue.main.async { s.showKeyboard() }
    }

    /// The area became smaller (the device was turned, Split View): every title bar stays within reach.
    func keepInside() {
        guard area.width > 100, area.height > 100, !keyboardShownNow else { return }
        for i in windows.indices {
            var f = windows[i].frame
            f.size.width = min(f.width, max(260, area.width)); f.size.height = min(f.height, max(170, area.height))
            f.origin.x = min(max(f.minX, 80 - f.width), area.width - 80)
            f.origin.y = min(max(f.minY, 0), max(0, area.height - 60))
            if f != windows[i].frame { windows[i].frame = f }
        }
    }
    /// (the keyboard makes the area smaller too, for a moment: windows stay where they are)
    var keyboardShownNow = false
    var tall: CGFloat = 0                                          // (the desktop's height without the keyboard)

    /// The fold of an iPhone Duo on the desktop, if it has one.
    @Published var fold: Fold?
    func see(_ f: Fold?) {
        if f == nil, fold != nil, keyboardShownNow { return }      // (the keyboard's part of the display is not the desktop's: the fold is still there)
        if f != fold { fold = f }
    }
    /// Half open: a window on each side of the fold, none across it.
    var folded: Fold? { fold?.active == true ? fold : nil }

    /// Where a window is while the display is half open. Like a laptop: the front one above, the one
    /// before it below. Like a book: the front one and the one before it, the older on the left, so
    /// that a tap changes no places.
    func foldedPlace(_ id: UUID, _ f: Fold, _ area: CGSize) -> CGRect {
        let (first, second) = f.halves(area), shown = windows.filter { !$0.minimized }
        guard let front = shown.last else { return first }
        if f.across { return id == front.id ? first : second }
        guard let other = shown.dropLast().last else { return first }
        let left = front.born < other.born ? front.id : other.id
        return id == left || (id != front.id && other.id == left) ? first : second
    }

    /// Half open like a laptop with a Linux program in front: the lower half is its trackpad.
    var trackPadFor: Window? {
        guard let f = folded, f.across, let w = front, case .page(let u) = w.kind, Desktop.isLinuxApp(u) else { return nil }
        return w
    }

    /// A phone held upright: one window at a time, filling the desktop.
    var compact: Bool { area.width < 700 }

    /// A phone on its side: two windows side by side, no free moving (too little room).
    var halves: Bool { !compact && area.height < 520 && UIDevice.current.userInterfaceIdiom == .phone }

    /// The front window takes the right half; every other the left.
    func rightHalf(_ id: UUID) -> Bool { front?.id == id }

    /// A Linux app that is open is asked to close, as its own Quit would: it may ask about unsaved
    /// work, and its window goes when it has ended. An editor with changes asks too. `force`: now.
    func close(_ id: UUID, force: Bool = false) {
        guard let i = windows.firstIndex(where: { $0.id == id }) else { return }
        if !force {
            if files[id]?.unsaved == true { windows[i].minimized = false; focus(id, keyboard: false); asking = id; return }
            if let l = Desktop.linuxApp(windows[i].kind), let port = l.port, !opening.contains(port), Ports.shared.list.contains(where: { $0.port == port }) {
                windows[i].minimized = false; focus(id, keyboard: false)   // (what it may ask must be seen)
                closing[id] = Date()
                LinuxAppPage.quit(page(windows[windows.count - 1]).web)
                return
            }
        }
        let w = windows.remove(at: i)
        files[id]?.dropDraft(); files[id] = nil; closing[id] = nil
        if let l = Desktop.linuxApp(w.kind) {
            if let p = l.port { opening.remove(p) }
            Store.shared?.endService(l.id)
            LinuxPrograms.shared.ended(l.id)
        }
        if w.kind == .codex { CodexAgent.shared.stop() }
        keyboards[id]?.hide(); keyboards[id] = nil; pads.remove(id)
        pages[id] = nil
        if case .shell(let sid) = w.kind, let store = Store.shared, let s = store.sessions.first(where: { $0.id == sid }) {
            store.close(s, keepOne: false)
        }
    }

    func saveFile(_ id: UUID) -> Bool { files[id]?.save() ?? true }

    func minimize(_ id: UUID) {
        guard let i = windows.firstIndex(where: { $0.id == id }) else { return }
        windows[i].minimized = true
    }

    func toggleMaximize(_ id: UUID) {
        guard let i = windows.firstIndex(where: { $0.id == id }) else { return }
        if windows[i].maximized {                                  // a window again: its own size, or a smaller one if it had none
            let f = windows[i].frame
            unmaximize(id, under: f.width >= area.width - 10 ? area.width / 2 : f.midX)
            if f.width < area.width - 10 && f.height < area.height - 10 { windows[i].frame = f }
        } else {
            windows[i].maximized = true
        }
        focus(id, keyboard: false)
    }

    /// A full-size window dragged down by its title: back to a window's size, under the finger.
    func unmaximize(_ id: UUID, under x: CGFloat) {
        guard let i = windows.firstIndex(where: { $0.id == id }), windows[i].maximized else { return }
        var f = windows[i].frame
        if f.width >= area.width - 10 || f.height >= area.height - 10 {
            f.size = compact ? CGSize(width: area.width * 0.92, height: max(260, area.height * 0.62))
                             : CGSize(width: max(480, area.width * 0.6), height: max(320, area.height * 0.7))
        }
        f.origin = CGPoint(x: min(max(0, x - f.width / 2), max(0, area.width - f.width)), y: 0)
        windows[i].frame = f
        windows[i].maximized = false
    }

    /// A phone: a swipe on the title goes to the next window (left) or the one before (right).
    func cycle(from id: UUID, forward: Bool) {
        let shown = windows.filter { !$0.minimized }
        guard shown.count > 1, let i = windows.firstIndex(where: { $0.id == id }) else { return }
        if forward {
            let w = windows.remove(at: i); windows.insert(w, at: 0)     // this one to the back: the next comes up
            if let f = front { focus(f.id, keyboard: false) }           // (and what is typed goes there)
        } else if let back = shown.first {
            focus(back.id, keyboard: false)                             // the backmost to the front
        }
    }

    func move(_ id: UUID, to frame: CGRect) {
        guard let i = windows.firstIndex(where: { $0.id == id }) else { return }
        var f = frame
        f.size.width = max(260, min(f.width, area.width))
        f.size.height = max(170, min(f.height, area.height))
        f.origin.x = max(-f.width + 80, min(f.minX, area.width - 80))
        f.origin.y = max(0, min(f.minY, area.height - 40))
        windows[i].frame = f
    }

    /// A window let go: against the left or right edge it takes that half, against the top
    /// the whole desktop (as on a Mac or in Stage Manager); anywhere else it stays there.
    func drop(_ id: UUID, finger: CGPoint, in area: CGSize, to frame: CGRect) {
        guard let i = windows.firstIndex(where: { $0.id == id }) else { return }
        let x = finger.x, y = finger.y                                  // (the finger, on the desktop)
        let half = CGSize(width: area.width / 2, height: keyboardShownNow ? max(area.height, tall) : area.height)
        if let f = fold, !f.across, x < 24 || x > area.width - 24 {     // (an iPhone Duo lying flat: up to the fold, not over it)
            let (l, r) = f.halves(CGSize(width: area.width, height: half.height))
            windows[i].frame = x < 24 ? l : r; return
        }
        if x < 24 { windows[i].frame = CGRect(origin: .zero, size: half); return }
        if x > area.width - 24 { windows[i].frame = CGRect(origin: CGPoint(x: area.width / 2, y: 0), size: half); return }
        if y < 12 { windows[i].maximized = true; return }
        move(id, to: frame)
    }

    // MARK: the layout kept between launches (windows, where they were, which in front)

    private static let layoutKey = "desktopLayout"
    private struct Saved: Codable { var kind: String; var arg: String; var x, y, w, h: Double; var min, max: Bool }

    private func saveLayout() {
        let list: [Saved] = windows.compactMap { w in
            let (k, a): (String, String)
            switch w.kind {
            case .shell(let id): (k, a) = ("shell", id)
            case .page(let u) where BrowserView.isLocal(u): return nil   // (nor is this one's)
            case .page(let u): (k, a) = ("page", u.absoluteString)
            case .files(let p): (k, a) = ("files", p)
            case .editor(let p): (k, a) = ("editor", p)
            case .codex: (k, a) = ("codex", "")
            case .vscode: return nil                               // (its server is not running after a launch)
            }
            return Saved(kind: k, arg: a, x: w.frame.minX, y: w.frame.minY, w: w.frame.width, h: w.frame.height, min: w.minimized, max: w.maximized)
        }
        if let d = try? JSONEncoder().encode(list) { UserDefaults.standard.set(d, forKey: Desktop.layoutKey) }
    }

    /// The windows as they were when the app last ran: tabs that are still open, pages, folders, files.
    private func restoreLayout(_ ids: Set<String>) {
        guard let d = UserDefaults.standard.data(forKey: Desktop.layoutKey), let list = try? JSONDecoder().decode([Saved].self, from: d) else { return }
        for v in list {
            let kind: Kind
            switch v.kind {
            case "shell" where ids.contains(v.arg): kind = .shell(v.arg)
            case "page": guard let u = URL(string: v.arg), !BrowserView.isLocal(u) else { continue }; kind = .page(u)
            case "files": kind = .files(v.arg)
            case "editor": kind = .editor(v.arg)
            case "codex": kind = .codex
            default: continue
            }
            guard !windows.contains(where: { $0.kind == kind }) else { continue }
            var f = CGRect(x: v.x, y: v.y, width: v.w, height: v.h)
            f.size.width = max(260, min(f.width, area.width)); f.size.height = max(170, min(f.height, area.height))
            f.origin.x = max(0, min(f.minX, area.width - f.width)); f.origin.y = max(0, min(f.minY, area.height - f.height))
            windows.append(Window(kind: kind, frame: f, minimized: v.min, maximized: v.max || area.width < 700))
        }
    }

    // MARK: workspaces: named layouts ("Work", "School") brought back with one tap

    private static let workspacesKey = "desktopWorkspaces"
    @Published private(set) var workspaces: [String] = UserDefaults.standard.stringArray(forKey: "desktopWorkspaceNames") ?? []

    private func saved(_ w: Window) -> Saved {
        let (k, a): (String, String)
        switch w.kind {
        case .shell(let id): (k, a) = ("shell", Store.shared?.sessions.first { $0.id == id }?.distro.id ?? id)   // (a shell of this distribution)
        case .page(let u):                                         // (a program's page: the program, started again)
            if let l = Desktop.linuxApp(w.kind) ?? Desktop.webProgram(w.kind) { (k, a) = ("program", l.id) } else { (k, a) = ("page", u.absoluteString) }
        case .files(let p): (k, a) = ("files", p)
        case .editor(let p): (k, a) = ("editor", p)
        case .vscode: (k, a) = ("vscode", "")
        case .codex: (k, a) = ("codex", "")
        }
        return Saved(kind: k, arg: a, x: w.frame.minX, y: w.frame.minY, w: w.frame.width, h: w.frame.height, min: w.minimized, max: w.maximized)
    }

    private var workspaceStore: [String: Data] {
        get { (UserDefaults.standard.dictionary(forKey: Desktop.workspacesKey) as? [String: Data]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: Desktop.workspacesKey) }
    }

    func saveWorkspace(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, let d = try? JSONEncoder().encode(windows.filter { if case .shell(let id) = $0.kind { return Store.shared?.sessions.contains { $0.id == id } ?? false } else { return true } }.map(saved)) else { return }
        workspaceStore[n] = d
        if !workspaces.contains(n) { workspaces.append(n) }
        UserDefaults.standard.set(workspaces, forKey: "desktopWorkspaceNames")
    }

    func deleteWorkspace(_ name: String) {
        workspaceStore[name] = nil
        workspaces.removeAll { $0 == name }
        UserDefaults.standard.set(workspaces, forKey: "desktopWorkspaceNames")
    }

    /// The window that shows this already, or a new one.
    private func reuse(_ k: Kind) -> UUID? {
        if let i = windows.lastIndex(where: { $0.kind == k }) { let id = windows[i].id; windows[i].minimized = false; focus(id, keyboard: false); return id }
        open(k)
        return windows.last?.id
    }

    /// The workspace's windows where they were; other windows are minimized, nothing is closed
    /// (a shell keeps running). Its shells reuse open tabs of the same distribution first.
    func openWorkspace(_ name: String, _ store: Store) {
        guard let d = workspaceStore[name], let list = try? JSONDecoder().decode([Saved].self, from: d) else { return }
        for i in windows.indices { windows[i].minimized = true }
        var usedShells = Set<String>()
        for v in list {
            var id: UUID?
            switch v.kind {
            case "shell":
                var sid = store.sessions.first(where: { $0.distro.id == v.arg && !usedShells.contains($0.id) })?.id
                if sid == nil {
                    store.newSession(DistroManager.shared.installed.first { $0.id == v.arg })
                    sid = store.current?.id
                }
                guard let s = sid else { continue }
                usedShells.insert(s); open(.shell(s))
                id = windows.first { $0.kind == .shell(s) }?.id
            case "page": if let u = URL(string: v.arg) { id = reuse(.page(u)) }
            case "program":
                guard let l = (Launcher.linuxApps + LinuxPrograms.shared.installed + Launcher.known).first(where: { $0.id == v.arg }) else { continue }
                launch(l, store)
                id = windows.first { (Desktop.linuxApp($0.kind) ?? Desktop.webProgram($0.kind))?.id == l.id }?.id
            case "files": id = reuse(.files(v.arg))
            case "editor": id = reuse(.editor(v.arg))
            case "codex": open(.codex); id = windows.first { $0.kind == .codex }?.id
            case "vscode": openVSCode(store); id = windows.first { $0.kind == .vscode }?.id
            default: continue
            }
            guard let wid = id, let i = windows.firstIndex(where: { $0.id == wid }) else { continue }
            var f = CGRect(x: v.x, y: v.y, width: v.w, height: v.h)
            f.size.width = max(260, min(f.width, area.width)); f.size.height = max(170, min(f.height, area.height))
            f.origin.x = max(0, min(f.minX, area.width - f.width)); f.origin.y = max(0, min(f.minY, area.height - f.height))
            windows[i].frame = f; windows[i].minimized = v.min; windows[i].maximized = v.max || area.width < 700
        }
    }

    /// A shell window for every open tab (entering the desktop), and none for closed tabs.
    func sync(with store: Store) {
        if !restored { restoreLayout(Set(store.sessions.map(\.id))); restored = true }
        windows.removeAll { if case .shell(let id) = $0.kind { return store.session(id) == nil } else { return false } }
        for s in store.sessions where !windows.contains(where: { $0.kind == .shell(s.id) }) {
            open(.shell(s.id))
        }
    }

    /// Ports of web programs started from the desktop: their window opens by itself, no note.
    var webPorts: Set<Int> = []

    /// A program opened from the desktop: a terminal one in a terminal window, one with a page
    /// or a window of its own in that window, its server or display behind it (Store.services).
    /// One that runs already comes to the front.
    func launch(_ l: Launcher, _ store: Store, again: Bool = false) {
        if l.id == "code-server" { openVSCode(store); return }
        if l.id == "codex" { open(.codex); askNotes(); return }     // (its own chat window; the terminal is in its menu)
        let apps = LinuxAppStore.shared
        guard let d = l.home else {
            if l.isLinuxApp { apps.failure = String(localized: "Programs with windows run in Debian. Add it in Settings › Distributions.") }
            return
        }
        guard let port = l.port else { launchInTerminal(l, store); return }
        let url = URL(string: Ports.url(port).absoluteString + l.path) ?? Ports.url(port)
        webPorts.insert(port)
        if !again, store.serving(l.id) { open(.page(url)); return }
        Task { @MainActor in
            if !again {
                await Ports.shared.scan(fresh: true)
                if store.serving(l.id) || Ports.shared.list.contains(where: { $0.port == port }) { open(.page(url)); return }
            }
            guard l.home == d else { return }
            launchService(l, store, d, port, url)
        }
    }

    private func launchService(_ l: Launcher, _ store: Store, _ d: Distro, _ port: Int, _ url: URL) {
        let apps = LinuxAppStore.shared
        if l.isLinuxApp, !l.linuxAppInstalled, apps.ready(l.short) {   // its ready-made archive first (a minute or two)
            Task { @MainActor in if await apps.install(l.short), l.linuxAppInstalled { self.launch(l, store) } }
            return
        }
        if l.byUser, !apps.hasBase {                               // (the X server and noVNC: ready-made too)
            Task { @MainActor in if await apps.installBase() { self.launch(l, store) } }
            return
        }
        if l.isLinuxApp {
            opening.insert(port)
            try? FileManager.default.removeItem(at: LinuxAppPage.step(port, d.root))
            if l.linuxAppInstalled, !l.byUser { LinuxAppStore.repair(l.short, d.root) }
            if l.short == "gimp" { LinuxAppStore.prepareGimp(d.root) }
        }
        store.startService(l.id, l.command, in: d)
        open(.page(url))                                           // (at once: it says that the program is starting)
    }

    /// What a window's program prints.
    func showTerminal(_ key: String) {
        if let s = Store.shared?.service(key) { open(.shell(s.id)) }
    }

    private func askNotes() { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in } }

    func launchInTerminal(_ l: Launcher, _ store: Store) {
        guard let d = l.home else { return }
        store.run(l.command, in: d)
        if let s = store.current { open(.shell(s.id)); focusShell() }
        if ["claude", "codex", "opencode", "gemini"].contains(l.id) {    // a note when it waits for you in the background
            askNotes()
        }
    }

    /// A new shell (a new tab) in its own window.
    func newShell(_ store: Store, _ d: Distro? = nil) {
        store.newSession(d)
        if let s = store.current { open(.shell(s.id)); focusShell() }
    }

    func title(_ w: Window, _ store: Store) -> String {
        switch w.kind {
        case .shell(let id):
            guard let s = store.session(id) else { return "Shell" }
            guard let k = s.service else { return s.title }
            return (Launcher.anyWindow(k)?.name ?? k) + " · " + String(localized: "Terminal")
        case .page where pages[w.id] == nil && Desktop.webProgram(w.kind) != nil: return Desktop.webProgram(w.kind)?.name ?? ""
        case .page(let u) where Desktop.isLinuxApp(u):   // a Linux app: its name, not noVNC's page title
            return Launcher.at(u.port)?.name ?? "Linux"
        case .page(let u): return pages[w.id]?.title.isEmpty == false ? pages[w.id]!.title : (u.host ?? "") + (u.port.map { ":\($0)" } ?? "")
        case .vscode: return "VS Code"
        case .codex: return "Codex"
        case .files(let s):
            let (d, p) = LinuxPath.split(s)
            return p == "/root" ? String(localized: "Home Folder") : p == "/" ? d.name : (p as NSString).lastPathComponent
        case .editor(let p): return (p as NSString).lastPathComponent
        }
    }

    func icon(_ w: Window) -> String {
        switch w.kind {
        case .shell: return "terminal"
        case .page(let u) where Desktop.isLinuxApp(u): return Launcher.at(u.port)?.symbol ?? "macwindow"
        case .page: return "globe"
        case .vscode: return "chevron.left.forwardslash.chevron.right"
        case .codex: return "brain"
        case .files: return "folder"
        case .editor: return "doc.text"
        }
    }
}

/// VS Code: code-server installed by Programs (a catalog entry the Programs screen does not
/// list), started in a shell of its own, its page in a window.
@MainActor
final class VSCode: ObservableObject {
    static let shared = VSCode()
    static let port = 8080
    /// Through the app's file server (VSCodeProxy) once it listens; code-server itself before.
    /// (build 113 lost VS Code's live connection through it: its WebSocket was not recognised)
    static let useProxy = true             // (a Mac test checks it: tests/proxy, .github/workflows/proxy-test.yml)

    static var url: URL {
        URL(string: "http://localhost:\(VSCode.useProxy && VSCodeProxy.shared.ready ? VSCodeProxy.port : UInt16(port))/?folder=/root")!
    }
    static var program: Program? { Program.all.first { $0.id == "code-server" } }

    /// Programs whose VS Code extension Programs offers next to them (Open VSX ids).
    static let extensions: [String: String] = ["claude": "anthropic.claude-code", "codex": "openai.chatgpt"]
    private var pendingExtensions: [String] = []

    /// A program's VS Code extension, unpacked by the app (VSCodeExtensions), VS Code itself
    /// first if it is not there yet.
    func addExtension(_ ext: String, _ store: Store) {
        if installed {
            ProgramManager.shared.installExtension(ext)
        } else {
            if !pendingExtensions.contains(ext) { pendingExtensions.append(ext) }
            install()
        }
    }

    /// VS Code finished installing: the extensions asked for meanwhile.
    func installedNow(_ store: Store) {
        guard installed, !pendingExtensions.isEmpty else { return }
        for e in pendingExtensions { ProgramManager.shared.installExtension(e) }
        pendingExtensions = []
    }

    @Published var starting = false

    var installed: Bool {
        guard let p = VSCode.program else { return false }
        return ProgramInstaller.installed(p, in: .debian) != nil
    }

    var running: Bool { answers && Store.shared?.serving("code-server") == true }
    private var answers: Bool { Ports.shared.list.contains { $0.port == VSCode.port } }
    /// Its port is another program's (a server of the person's own on 8080).
    var portTaken: Bool { answers && Store.shared?.serving("code-server") != true }
    private var attempt = 0

    func install() {
        guard let p = VSCode.program else { return }
        ProgramManager.shared.install(p, into: .debian)
    }

    /// Starts the server (Store.services), unless it answers already.
    func start(_ store: Store) {
        if VSCode.useProxy { VSCodeProxy.shared.start() }
        guard !running, !starting, !portTaken else { return }
        VSCode.writeDefaults()
        starting = true
        opened = false
        startedAt = Date()
        attempt += 1
        let mine = attempt
        serve(store)
        Task {
            var again = false
            while mine == attempt {                                // (as long as it lives: a slow first start takes minutes)
                await Pause.main(1)
                await Ports.shared.scan(fresh: false)
                guard mine == attempt else { break }
                if running { if let s = startedAt { OpeningTimes.learn("code-server", Date().timeIntervalSince(s)) }; opened = true; break }
                if !store.serving("code-server") {
                    guard !again, store.service("code-server") != nil, Desktop.shared.windows.contains(where: { $0.kind == .vscode }) else { break }
                    again = true                                   // (it ended by itself: once more, its files are in memory now)
                    Diagnostics.note("code-server ended while starting: \(log(store).suffix(300))")
                    serve(store)
                }
            }
            if mine == attempt { starting = false }
        }
    }

    /// It answered in this start; when it stops later, the window says that, not that it never opened.
    @Published private(set) var opened = false

    private func serve(_ store: Store) {
        store.startService("code-server", "VSCODE_CLI=1 code-server --auth none --bind-addr 127.0.0.1:\(VSCode.port) --disable-telemetry --disable-update-check --disable-workspace-trust /root", in: .debian)
    }

    @Published var startedAt: Date?

    /// The chosen theme is a dark one (the app's own default is), as far as its name says.
    static var dark: Bool {
        let file = Distro.debian.root.appendingPathComponent("root/.local/share/code-server/User/settings.json")
        guard let d = try? Data(contentsOf: file), let s = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              s["window.autoDetectColorScheme"] as? Bool != true, let name = s["workbench.colorTheme"] as? String else { return Appearance.dark }
        return !["light", "quiet", "white", "day"].contains { name.lowercased().contains($0) }
    }

    /// VS Code's user settings for a phone or tablet, each only if the person has not set it:
    /// dark, its AI chat off (it wants a GitHub sign-in; Claude Code is in the terminal),
    /// no telemetry, smaller text.
    static func writeDefaults() {
        let dir = Distro.debian.root.appendingPathComponent("root/.local/share/code-server/User", isDirectory: true)
        let file = dir.appendingPathComponent("settings.json")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var settings = (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let leave = FileManager.default.fileExists(atPath: file.path) && settings.isEmpty && ((try? Data(contentsOf: file))?.count ?? 0) > 2   // (comments: leave it alone)
        let defaults: [String: Any] = [
            "window.autoDetectColorScheme": true,                  // (light or dark as its page is: Settings > Appearance)
            "workbench.preferredDarkColorTheme": "Default Dark Modern",
            "workbench.preferredLightColorTheme": "Default Light Modern",
            "workbench.colorTheme": "Default Dark Modern",
            "chat.disableAIFeatures": true,
            "telemetry.telemetryLevel": "off",
            "workbench.startupEditor": "none",
            "workbench.secondarySideBar.defaultVisibility": "hidden",
            "editor.fontSize": 13,
            "editor.minimap.enabled": false,
            "terminal.integrated.fontSize": 12,
            "security.workspace.trust.enabled": false,
            "extensions.autoCheckUpdates": false,
            "update.mode": "none",
        ]
        var changed = false
        // (a theme the person chose stays: it does not follow then)
        if settings["window.autoDetectColorScheme"] == nil, let t = settings["workbench.colorTheme"] as? String, t != "Default Dark Modern" { settings["window.autoDetectColorScheme"] = false; changed = true }
        for (k, v) in defaults where settings[k] == nil { settings[k] = v; changed = true }
        if changed, !leave, let d = try? JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys]) { try? d.write(to: file) }
        // also as the machine's settings (the app's own file, below the person's)
        let machine = Distro.debian.root.appendingPathComponent("root/.local/share/code-server/Machine", isDirectory: true)
        try? FileManager.default.createDirectory(at: machine, withIntermediateDirectories: true)
        if let d = try? JSONSerialization.data(withJSONObject: defaults, options: [.prettyPrinted, .sortedKeys]) { try? d.write(to: machine.appendingPathComponent("settings.json")) }
        patchStartupNote()
        patchPatience()
    }

    /// code-server's first process gives up on its second one after 10 s; a phone's first start
    /// can take longer than that to get there, and VS Code "stopped before it opened".
    static func patchPatience() {
        let file = Distro.debian.root.appendingPathComponent("opt/pocketdistro/code-server/out/node/wrapper.js")
        guard let js = try? String(contentsOf: file, encoding: .utf8), js.contains("const timeoutInterval = 10000;") else { return }
        try? js.replacingOccurrences(of: "const timeoutInterval = 10000;", with: "const timeoutInterval = 600000;").write(to: file, atomically: true, encoding: .utf8)
    }

    /// code-server's page says "The editor failed to load" when VS Code is not up after 10 s;
    /// on a phone the first start takes a minute or more, so it showed every time while it was
    /// still loading. It says so instead (the file as installed; again after an update).
    static func patchStartupNote() {
        let page = Distro.debian.root.appendingPathComponent("opt/pocketdistro/code-server/lib/vscode/out/vs/code/browser/workbench/workbench.html")
        guard var html = try? String(contentsOf: page, encoding: .utf8), html.contains("The editor failed to load") else { return }
        html = html.replacingOccurrences(of: "<h1>The editor failed to load</h1>", with: "<h1>Opening VS Code…</h1>")
        if let a = html.range(of: "<p>A proxy, browser extension"), let b = html.range(of: "</p>", range: a.upperBound..<html.endIndex) {
            html.replaceSubrange(a.lowerBound..<b.upperBound, with: "<p>The first start on a phone takes a minute or two. It opens here by itself.</p>")
        }
        html = html.replacingOccurrences(of: "vscode-startup-fallback-reveal 0s linear 10s forwards", with: "vscode-startup-fallback-reveal 0s linear 2s forwards")
        try? html.write(to: page, atomically: true, encoding: .utf8)
    }
    /// The server's last lines, plain (what it is doing, or why it stopped).
    func log(_ store: Store) -> String {
        guard let s = store.service("code-server") else { return "" }
        let raw = s.tail(4000)
        let plain = raw.replacingOccurrences(of: "\u{1b}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\r", with: "")
        return plain.split(separator: "\n", omittingEmptySubsequences: true).suffix(8).joined(separator: "\n")
    }
}

// MARK: - the desktop

struct DesktopView: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var desk = Desktop.shared
    @ObservedObject private var ports = Ports.shared
    @ObservedObject private var linuxApps = LinuxAppStore.shared
    @AppStorage(Appearance.key) private var appearance = "dark"   // (drawn again when it changes)
    @AppStorage("desktop") private var desktopOn = false
    @State private var showPrograms = false
    @State private var showSettings = false
    @AppStorage("desktopHintShown") private var hintShown = false
    @State private var keyboardShown = false
    @Environment(\.verticalSizeClass) private var vSize

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { proxy in
                ZStack(alignment: .topLeading) {
                    ZStack(alignment: .topLeading) {
                        Wallpaper(mark: desk.trackPadFor == nil)
                        DesktopIcons(showPrograms: $showPrograms)
                            .padding(.top, desk.folded.map { $0.across ? $0.frame.maxY : 0 } ?? 0)   // (like a laptop: below the fold)
                            .opacity(desk.trackPadFor == nil ? 1 : 0)   // (they showed through the trackpad)
                            .accessibilityHidden(desk.trackPadFor != nil)
                    }
                    .onDrop(of: [.item], isTargeted: nil) { desk.dropped($0); return true }   // (files from other apps)
                    ForEach(desk.windows) { w in
                        if !w.minimized {
                            DesktopWindowView(window: w, area: proxy.size)
                                .zIndex(Double(desk.windows.firstIndex(of: w) ?? 0))
                                .transition(.scale(scale: 0.94, anchor: .bottom).combined(with: .opacity))   // (opens, closes, minimizes like a Mac's)
                        }
                    }
                    if let w = desk.trackPadFor, let f = desk.folded, f.halves(proxy.size).1.height > 80 {
                        let r = f.halves(proxy.size).1
                        TrackPad(web: desk.page(w).web)
                            .background(RoundedRectangle(cornerRadius: 18).fill(.regularMaterial))
                            .overlay {
                                Text("Trackpad: tap to click, two fingers to scroll").font(.footnote).foregroundStyle(.secondary).allowsHitTesting(false)
                            }
                            .padding(10)
                            .frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY)
                            .zIndex(1000)
                    }
                }
                .coordinateSpace(name: "desk")                     // (a window's drag measured on the desktop, not on the window that moves)
                .animation(.spring(duration: 0.28), value: desk.windows.map { "\($0.id)\($0.minimized)" })
                .onChange(of: Fold.of(proxy), initial: true) { _, f in desk.see(f) }
                .onAppear {
                    desk.keyboardShownNow = false; desk.area = proxy.size; desk.tall = proxy.size.height
                    desk.sync(with: store); desk.keepInside()      // (the device may have been turned outside the Desktop)
                    if ProcessInfo.processInfo.arguments.contains("-desktop"), desk.windows.count < 3 {   // (CI's screenshot)
                        desk.open(.files(LinuxPath.home)); desk.open(.vscode)
                        #if DEBUG
                        if ProcessInfo.processInfo.arguments.contains("-codexdemo") { CodexAgent.shared.demo(); desk.open(.codex) }
                        #endif
                    }
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("-emptydesk") { for i in desk.windows.indices { desk.windows[i].minimized = true } }
                    #endif
                }
                .onChange(of: proxy.size) { _, s in desk.area = s; if !desk.keyboardShownNow { desk.tall = s.height }; desk.keepInside() }
                .onReceive(NotificationCenter.default.publisher(for: .lxOpenBrowser)) { n in   // a link to a server in Linux
                    if let u = n.object as? URL { desk.open(.page(BrowserView.local(u) ?? u)) }
                }
            }
            .clipped()
            .overlay(alignment: .top) {                            // a new server: a note, opened on a tap
                if let p = ports.announced {
                    PortToast(port: p, open: { ports.announced = nil; desk.open(.page(Ports.url(p.port))) },
                              close: { ports.announced = nil })
                        .padding(.top, 8).padding(.horizontal, 12)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .task(id: p.port) { try? await Task.sleep(for: .seconds(8)); if ports.announced == p { ports.announced = nil } }
                }
            }
            .animation(.spring(duration: 0.3), value: ports.announced)
            .overlay(alignment: .top) { DownloadNote().padding(.top, 8) }
            .modifier(WindowNote())
            .background {
                Color.clear.alert("Could not copy the file", isPresented: Binding(get: { desk.dropProblem != nil }, set: { if !$0 { desk.dropProblem = nil } })) {
                    Button("OK", role: .cancel) {}
                } message: { Text(verbatim: desk.dropProblem ?? "") }
            }
            .overlay(alignment: .bottom) {
                if desk.lowMemory {
                    HStack(spacing: 10) {
                        Image(systemName: "memorychip")
                        Text("Memory is running low. Close programs you do not need.").font(.footnote)
                        Button { desk.lowMemory = false } label: { Image(systemName: "xmark").font(.caption.weight(.bold)).frame(width: 36, height: 36) }
                            .accessibilityLabel(Text("Dismiss"))
                    }
                    .foregroundStyle(.white).padding(.leading, 14)
                    .modifier(PocketGlass(shape: Capsule(), tint: .orange.opacity(0.5), fallback: AnyShapeStyle(Color.orange.opacity(0.85))))
                    .padding(12)
                    .task { try? await Task.sleep(for: .seconds(12)); desk.lowMemory = false }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in desk.memoryWarning() }
            .onReceive(NotificationCenter.default.publisher(for: .lxCloseSheets)) { _ in showPrograms = false; showSettings = false }
            .onReceive(NotificationCenter.default.publisher(for: .lxTour)) { n in showPrograms = n.object as? String == "programs" }   // (CI's screenshot)
            .alert("Save the changes?", isPresented: Binding(get: { desk.asking != nil }, set: { if !$0 { desk.asking = nil } })) {
                Button("Save") { if let id = desk.asking, desk.saveFile(id) { desk.close(id, force: true) } }
                Button("Don't Save", role: .destructive) { if let id = desk.asking { desk.close(id, force: true) } }
                Button("Cancel", role: .cancel) {}
            } message: { Text(verbatim: desk.asking.flatMap { id in desk.windows.first { $0.id == id } }.map { desk.title($0, store) } ?? "") }
            .alert("It could not be downloaded", isPresented: Binding(get: { linuxApps.failure != nil }, set: { if !$0 { linuxApps.failure = nil } })) {
                ReportButton(error: linuxApps.failure)
                Button("OK", role: .cancel) {}
            } message: { Text(verbatim: linuxApps.failure ?? "") }
            .overlay(alignment: .bottomLeading) {                  // the first time: where the menu and the way out are
                if !hintShown {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.down.left").font(.headline)
                        Text("Programs, settings and Leave the Desktop are in the Pocket menu.").font(.footnote)
                        Button { hintShown = true } label: { Image(systemName: "xmark").font(.caption.weight(.bold)) }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .modifier(PocketGlass(shape: Capsule(), tint: .green.opacity(0.55), fallback: AnyShapeStyle(Color.green.opacity(0.85))))
                    .padding(.leading, 12).padding(.bottom, 10)
                    .onTapGesture { hintShown = true }
                    .task { try? await Task.sleep(for: .seconds(12)); hintShown = true }
                    .transition(.opacity)
                }
            }
            // on its side with the keyboard up: every point for the windows. Folded away, not removed:
            // its question boxes (a workspace's name, a server's address) stay open while typing.
            let folded = keyboardShown && (vSize == .compact || desk.compact)   // (a phone upright too: the bar sat between the text and the keys)
            Taskbar(showPrograms: $showPrograms, showSettings: $showSettings)
                .frame(maxHeight: folded ? 0 : nil)
                .opacity(folded ? 0 : 1)
                .clipped()
                .allowsHitTesting(!folded)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardShown = true; desk.keyboardShownNow = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardShown = false; Pause.after(0.6) { desk.keyboardShownNow = false; desk.keepInside() } }
        .background(Color.shade(0).ignoresSafeArea())
        .preferredColorScheme(Appearance.scheme(appearance))
        .onChange(of: store.sessions.map(\.id)) { _, _ in desk.sync(with: store) }
        .onReceive(NotificationCenter.default.publisher(for: .lxFontChanged)) { _ in for s in store.sessions { s.applySettings() } }
        .onChange(of: ports.announced) { _, p in                 // VS Code's own servers: no note
            guard let p else { return }
            if p.port == VSCode.port || Int(VSCodeProxy.port) == p.port || desk.webPorts.contains(p.port) || VSCode.shared.starting || VSCode.shared.running && p.program.contains("node") {
                ports.announced = nil
            }
        }
        .onChange(of: ports.list) { _, list in                   // VS Code's server answers: its window
            desk.portsChanged(list)
            if list.contains(where: { $0.port == VSCode.port }), VSCode.shared.starting {
                desk.open(.vscode)                                 // (in front, also if already open)
            }
        }
        .sheet(isPresented: $showPrograms) {
            NavigationStack {
                ProgramsView().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showPrograms = false } } }
            }
        }
        .sheet(isPresented: $showSettings) { SettingsView().environmentObject(store) }
        .background {                                             // ⌘N, ⌘W, ⌘⇧D with a keyboard
            ZStack {
                Button("New Shell Window") { desk.newShell(store) }.keyboardShortcut("n", modifiers: .command)
                Button("Close Window") { if let w = desk.front { desk.close(w.id) } }.keyboardShortcut("w", modifiers: .command)
                Button("Leave the Desktop") { leaveDesktop(store); desktopOn = false }.keyboardShortcut("d", modifiers: [.command, .shift])
            }
            .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
        }
    }
}

/// The background: Pocket Distro's colours, quiet.
struct Wallpaper: View {
    var mark = true
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        ZStack {
            LinearGradient(colors: scheme == .light ? [Color(red: 0.80, green: 0.90, blue: 0.94), Color(red: 0.74, green: 0.91, blue: 0.85), Color(red: 0.86, green: 0.89, blue: 0.95)]
                            : [Color(red: 0.05, green: 0.09, blue: 0.13), Color(red: 0.02, green: 0.18, blue: 0.16), Color(red: 0.05, green: 0.06, blue: 0.10)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [Color.green.opacity(0.22), .clear], center: .init(x: 0.8, y: 0.25), startRadius: 10, endRadius: 520)
            VStack(spacing: 6) {
                Image(systemName: "terminal").font(.system(size: 64, weight: .ultraLight))
                Text("Pocket Distro").font(.system(size: 30, weight: .thin, design: .rounded))
            }
            .foregroundStyle(.primary.opacity(0.13))
            .opacity(mark ? 1 : 0)
        }
        .ignoresSafeArea()
    }
}

/// An icon's colour: the same one for a program wherever it is shown.
enum AppColor {
    private static let all: [Color] = [.blue, .indigo, .purple, .pink, .orange, .teal, .green, .brown, .cyan, .red]
    private static let set: [String: Color] = [
        "terminal": Color(white: 0.24), "chevron.left.forwardslash.chevron.right": .blue, "folder": .cyan, "shippingbox": .brown,
        "macwindow.on.rectangle": .indigo, "sparkle": .orange, "brain": Color(white: 0.32), "doc.text": .blue, "tablecells": .green,
        "paintbrush": .pink, "note.text": .yellow, "graduationcap": .teal, "globe": .purple]
    static func of(_ symbol: String) -> Color {
        set[symbol] ?? all[symbol.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) & 0xffff } % all.count]
    }
}

/// The title bar's keyboard button, the same in a terminal and a Linux app.
struct KeyboardKey: View {
    var body: some View { BarKey(symbol: "keyboard") }
}

struct BarKey: View {
    let symbol: String
    var on = false
    var body: some View {
        Image(systemName: symbol).font(.footnote.weight(.medium)).foregroundStyle(on ? AnyShapeStyle(Color.onAccent) : AnyShapeStyle(.primary))
            .frame(width: 42, height: 26).background(Capsule().fill(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary.opacity(0.14))))
            .frame(width: 48, height: 40).contentShape(Rectangle())
    }
}

/// The desktop's icons: double-click (or tap) to open.
struct DesktopIcons: View {
    @EnvironmentObject var store: Store
    @Binding var showPrograms: Bool
    @ObservedObject private var desk = Desktop.shared

    var body: some View {
        // down a column, then the next one (as a Mac's desktop): none fall off the bottom
        ScrollView(.horizontal, showsIndicators: false) {          // (more than fit: moved sideways)
        LazyHGrid(rows: [GridItem(.adaptive(minimum: 86), spacing: 10, alignment: .top)], alignment: .top, spacing: 8) {
            icon("terminal", "Terminal") { desk.newShell(store) }
            icon("chevron.left.forwardslash.chevron.right", "VS Code") { openVSCode(store) }
            icon("folder", "Home Folder") { desk.open(.files(LinuxPath.home)) }
            icon("shippingbox", "Programs") { showPrograms = true }
            ForEach(launchers) { l in                              // what is installed, from Programs or otherwise
                icon(l.symbol, LocalizedStringKey(stringLiteral: l.name)) { desk.launch(l, store) }
                    .contextMenu {
                        Button { desk.launch(l, store) } label: { Label("Open", systemImage: "arrow.up.forward.app") }
                        if l.removable { Button(role: .destructive) { l.remove(store) } label: { Label("Remove", systemImage: "trash") } }
                    }
            }
        }
        .padding(18)
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { refresh() }
        .onChange(of: programs.revision) { _, _ in refresh() }
        .onChange(of: mine.installed.map(\.id)) { _, _ in refresh() }
        .task { while !Task.isCancelled { await Pause.main(5); LinuxPrograms.shared.scan() } }   // (apt install in a terminal: its icon comes by itself)
        .onChange(of: store.sessions.count) { _, _ in refresh() }   // (installed from a shell)
        .onChange(of: desk.windows.count) { _, _ in refresh() }     // (a Linux app's window came: it is installed)
    }

    private func refresh() {
        LinuxPrograms.shared.scan()
        launchers = Launcher.withIcons
    }

    @State private var launchers: [Launcher] = []
    @ObservedObject private var mine = LinuxPrograms.shared
    @ObservedObject private var programs = ProgramManager.shared

    private func icon(_ name: String, _ title: LocalizedStringKey, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { iconLabel(name, title) }
        .buttonStyle(.plain)
    }

    private func iconLabel(_ name: String, _ title: LocalizedStringKey) -> some View {
        VStack(spacing: 5) {
            Image(systemName: name).font(.system(size: 25, weight: .medium)).foregroundStyle(.white)
                .frame(width: 56, height: 56)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(AppColor.of(name).gradient))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.3), radius: 5, y: 3)
            Text(title).font(.caption).foregroundStyle(.primary).multilineTextAlignment(.center).lineLimit(2).shadow(color: .shade(0).opacity(0.6), radius: 2)
        }
        .frame(width: 78)
    }
}

/// The usual view shows tabs: one for the default distribution if the desktop closed them all.
@MainActor func leaveDesktop(_ store: Store) {
    if store.sessions.isEmpty { store.newSession() }
}

@MainActor func openVSCode(_ store: Store) {
    if VSCode.useProxy { VSCodeProxy.shared.start() }
    let v = VSCode.shared
    if v.running || v.installed {
        if !v.running { v.start(store) }
        Desktop.shared.open(.vscode)
    } else {
        Desktop.shared.open(.vscode)                               // (it offers the install)
    }
}

/// A desktop icon for a terminal program that is installed: it opens in its own window.
/// Saved SSH servers (user@host or user@host:port): one tap opens a terminal window connected
/// to it. Only the address is kept here; passwords are typed in the terminal, keys live in
/// Linux (~/.ssh), made with My SSH Key.
@MainActor final class SSHServers: ObservableObject {
    static let shared = SSHServers()
    @Published private(set) var list: [String] = UserDefaults.standard.stringArray(forKey: "sshServers") ?? []

    /// Letters, digits and . _ - @ : [ ] only (an address, never shell syntax).
    static func valid(_ s: String) -> Bool {
        !s.isEmpty && s.count < 200 && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-@:[]".contains($0)) } && s.first != "-"
    }

    func add(_ s: String) {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.valid(t), !list.contains(t) else { return }
        list.append(t); UserDefaults.standard.set(list, forKey: "sshServers")
    }

    func remove(_ s: String) { list.removeAll { $0 == s }; UserDefaults.standard.set(list, forKey: "sshServers") }

    private static let client = "command -v ssh >/dev/null 2>&1 || { echo 'Installing the SSH client…'; (apt-get install -y -qq openssh-client || dnf install -y -q openssh-clients || apk add -q openssh-client || zypper -n -q install openssh-clients || pacman -Sy --noconfirm openssh) >/dev/null 2>&1; }; "

    static func command(_ s: String) -> String {
        var target = s, port = "22"                                // (an IPv6 address has colons of its own: its port follows brackets)
        if let r = s.range(of: #":(\d{1,5})$"#, options: .regularExpression), s.filter({ $0 == ":" }).count == 1 || s[..<r.lowerBound].hasSuffix("]") {
            port = String(s[r].dropFirst()); target = String(s[..<r.lowerBound])
        }
        target.removeAll { $0 == "[" || $0 == "]" }
        return client + "exec ssh -o ServerAliveInterval=30 -p \(port) \(target)"
    }

    static let keyCommand = client + "mkdir -p ~/.ssh && chmod 700 ~/.ssh; [ -f ~/.ssh/id_ed25519 ] || ssh-keygen -q -t ed25519 -N '' -f ~/.ssh/id_ed25519; "
        + "echo; echo 'Your public key (add it to ~/.ssh/authorized_keys on the server, or to GitHub):'; echo; cat ~/.ssh/id_ed25519.pub; "
        + "command -v pbcopy >/dev/null && pbcopy < ~/.ssh/id_ed25519.pub && echo && echo '(copied to the clipboard)'"
}

struct Launcher: Identifiable {
    let id: String
    let name: String
    let symbol: String
    let command: String
    var port: Int? = nil                                           // a web program: its page opens as a window
    var bin: String? = nil                                         // (the command it is installed as, if not the first word)
    var path: String = ""                                          // (its page's path and query, after the port)
    /// The smallest display its window fits (measured in CI on 2026-12-21): a smaller one shows it smaller.
    var smallest = CGSize(width: 390, height: 300)
    func needs(_ w: CGFloat, _ h: CGFloat) -> Launcher { var l = self; l.smallest = CGSize(width: w, height: h); return l }
    var packages: String? = nil                                    // (a Linux app: its Debian packages)
    var xprog: String? = nil                                       // (a Linux app: its program, there once installed)

    /// Linux programs with windows (X11): each on a display of its own, shown through noVNC as
    /// a window on the Desktop (pocket-x, Distros.swift). Measured in CI on 2026-12-21: each one's
    /// window up in 1-10 s; installed (apt) on the first open.
    static func linuxApp(_ k: Int, _ id: String, _ name: String, _ symbol: String, _ packages: String, _ command: String) -> Launcher {
        let port = 7010 + k
        return Launcher(id: "x-" + id, name: name, symbol: symbol, command: "pocket-x \(port) '\(packages)' \(command)", port: port,
                        path: "vnc.html?autoconnect=true&resize=remote&reconnect=true&reconnect_delay=1000",
                        packages: packages, xprog: String(command.split(separator: " ").first ?? ""))
    }

    /// Left out of the app for now, everything of them stays (code, archive, speed tables): take the
    /// name out here and it is back. Dillo: App Store guideline 2.5.6 wants WebKit in browsers.
    /// wxMaxima: about 100 s of work to start, then a quarter of a core for good, also when left alone.
    static let hidden: Set<String> = ["dillo", "gimp", "wxmaxima"]
    static let linuxApps = allLinuxApps.filter { !hidden.contains($0.short) }

    private static let allLinuxApps: [Launcher] = [
        linuxApp(0, "thonny", "Thonny", "graduationcap", "thonny", "thonny").needs(480, 400),
        linuxApp(1, "gnumeric", "Gnumeric", "tablecells", "gnumeric", "gnumeric").needs(500, 300),
        linuxApp(2, "abiword", "AbiWord", "doc.richtext", "abiword", "abiword").needs(526, 300),
        linuxApp(3, "writer", "LibreOffice Writer", "doc.text", "libreoffice-writer libreoffice-gtk3", "/usr/bin/libreoffice --writer").needs(390, 300),
        linuxApp(4, "gimp", "GIMP", "paintbrush", "gimp", "/usr/bin/gimp").needs(540, 420),
        linuxApp(5, "sqlitebrowser", "DB Browser for SQLite", "cylinder.split.1x2", "sqlitebrowser", "sqlitebrowser").needs(636, 716),   // (Qt: opens since the futex WAKE_OP fix)
        linuxApp(6, "mousepad", "Mousepad", "note.text", "mousepad", "mousepad").needs(461, 300),
        linuxApp(7, "geany", "Geany", "curlybraces.square", "geany", "geany").needs(482, 300),
        linuxApp(8, "meld", "Meld", "rectangle.split.2x1", "meld", "meld").needs(474, 406),
        linuxApp(9, "qalculate", "Qalculate!", "function", "qalculate-gtk", "qalculate-gtk").needs(788, 520),
        linuxApp(10, "wxmaxima", "wxMaxima", "sum", "wxmaxima", "wxmaxima").needs(719, 400),
        linuxApp(11, "librecad", "LibreCAD", "pencil.and.ruler", "librecad", "librecad").needs(720, 600),   // (its panels lay over each other when lower; it asks for 704, too small to read above a fold)
        linuxApp(12, "filezilla", "FileZilla", "arrow.up.arrow.down.circle", "filezilla", "filezilla").needs(696, 506),
        linuxApp(13, "dia", "Dia", "flowchart", "dia", "dia").needs(536, 423),
        linuxApp(14, "ghex", "GHex", "number", "ghex", "ghex").needs(418, 300),
        linuxApp(15, "mines", "Mines", "flag.checkered", "sgt-puzzles", "/usr/games/sgt-mines").needs(300, 300),
        linuxApp(16, "pcmanfm", "PCManFM", "folder", "pcmanfm", "pcmanfm /root").needs(408, 300),
        linuxApp(17, "dillo", "Dillo", "globe", "dillo", "dillo").needs(390, 300),
    ]

    /// What it is, in a few words (Programs).
    private static let abouts: [String: LocalizedStringResource] = [
        "x-thonny": "Write Python, made for learning",
        "x-gnumeric": "Spreadsheets, light and quick",
        "x-abiword": "Letters and documents, light",
        "x-writer": "Documents, Word files too",
        "x-gimp": "Edit photos and pictures",
        "x-sqlitebrowser": "Look into and edit databases",
        "x-mousepad": "Simple text editor",
        "x-geany": "Small code editor",
        "x-meld": "Compare files and folders",
        "x-qalculate": "Calculator with units and currencies",
        "x-wxmaxima": "Algebra and calculus",
        "x-librecad": "Technical drawings in 2D",
        "x-filezilla": "Files over FTP and SFTP",
        "x-dia": "Diagrams and flowcharts",
        "x-ghex": "Edit files byte by byte",
        "x-mines": "The mine field game",
        "x-pcmanfm": "File manager",
        "x-dillo": "Very small web browser",
    ]
    var about: LocalizedStringResource { Launcher.abouts[id] ?? "" }
    var aboutText: String { String(localized: about) }

    /// A Linux app's program file is in the distribution (its packages are installed).
    var linuxAppInstalled: Bool {
        guard let prog = xprog, Distro.debian.installed else { return false }
        let root = Distro.debian.root
        if FileManager.default.fileExists(atPath: LinuxAppStore.partialFile(root, short).path) { return false }   // (its install was cut off)
        let path = prog.hasPrefix("/") ? String(prog.dropFirst()) : "usr/bin/" + prog
        return FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
    }

    var isLinuxApp: Bool { id.hasPrefix("x-") }
    var short: String { isLinuxApp ? String(id.dropFirst(2)) : id }
    var windowed: Bool { port != nil || id == "code-server" }      // (it opens on the Desktop only)

    /// Any program the app can open, by its id.
    static func any(_ id: String) -> Launcher? { (known + linuxApps + [vscode]).first { $0.id == id } }
    /// (also the person's own and those of tabs)
    @MainActor static func anyWindow(_ id: String) -> Launcher? { any(id) ?? windows.first { $0.id == id } }
    static let vscode = Launcher(id: "code-server", name: "VS Code", symbol: "chevron.left.forwardslash.chevron.right", command: "code-server")

    /// The distribution it runs in: Debian for those with windows, else the default one if it is
    /// there, else any that has it (Programs may have put it into another one).
    var home: Distro? {
        if isLinuxApp || id == "code-server" { return Distro.debian.installed ? .debian : nil }
        let all = [Distro.preferred].compactMap { $0 } + Distro.installed
        return all.first(where: isIn) ?? Distro.preferred
    }

    private static let dirs = ["usr/local/bin", "usr/bin", "root/.local/bin", "root/.npm-global/bin", "root/.bun/bin", "root/.cargo/bin"]
    func isIn(_ d: Distro) -> Bool {
        Launcher.dirs.contains { (try? FileManager.default.attributesOfItem(atPath: d.root.appendingPathComponent($0).appendingPathComponent(bin ?? command).path)) != nil }
    }

    /// Got from Programs: it can be taken away there and from its icon.
    var removable: Bool {
        if byUser || ofTab { return false }                        // (apt put it there, apt takes it away)
        if isLinuxApp { return true }
        guard let p = Program.all.first(where: { $0.id == id }), let d = home else { return false }
        return ProgramInstaller.installed(p, in: d) != nil
    }

    @MainActor func remove(_ store: Store) {
        if isLinuxApp {
            for w in Desktop.shared.windows where Desktop.linuxApp(w.kind)?.id == id { Desktop.shared.close(w.id, force: true) }
            store.endService(id)
            LinuxAppStore.shared.remove(self, store)
        } else if let p = Program.all.first(where: { $0.id == id }), let d = home {
            store.endService(id)
            ProgramManager.shared.remove(p, from: d)
        }
    }

    static let known: [Launcher] = [
        Launcher(id: "filebrowser", name: "File Browser", symbol: "externaldrive.connected.to.line.below",
                 command: "filebrowser -r /root -p 8090 -a 127.0.0.1 --noauth -d /root/.filebrowser.db", port: 8090, bin: "filebrowser"),
        Launcher(id: "jupyter", name: "JupyterLab", symbol: "book.pages",
                 command: "jupyter-lab --no-browser --allow-root --ip 127.0.0.1 --port 8888 --IdentityProvider.token= --ServerApp.password= /root", port: 8888, bin: "jupyter-lab"),
        Launcher(id: "claude", name: "Claude Code", symbol: "sparkle", command: "claude"),
        Launcher(id: "codex", name: "Codex", symbol: "brain", command: "codex"),
        // (its background server takes about a minute to start on the interpreter and the
        // interface gives up first; with its own server it waits, and draws)
        Launcher(id: "opencode", name: "opencode", symbol: "curlybraces", command: "opencode --standalone", bin: "opencode"),
        Launcher(id: "gemini", name: "Gemini CLI", symbol: "diamond", command: "gemini"),
        Launcher(id: "lazygit", name: "lazygit", symbol: "arrow.triangle.branch", command: "lazygit"),
        Launcher(id: "nvim", name: "Neovim", symbol: "pencil.and.outline", command: "nvim"),
        Launcher(id: "htop", name: "htop", symbol: "gauge.with.dots.needle.33percent", command: "htop"),
    ]

    /// Those that are in a distribution (Programs, npm, apt or pip put them there).
    static func installed() -> [Launcher] {
        let all = Distro.installed
        return known.filter { l in all.contains(where: l.isIn) }
    }
}

// MARK: - a window

struct DesktopWindowView: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var desk = Desktop.shared
    let window: Desktop.Window
    let area: CGSize
    @State private var drag: CGSize = .zero
    @State private var dragBase: CGSize = .zero                    // (where a full-size window became a window)
    @State private var resize: CGSize = .zero

    private var frame: CGRect {
        if let f = desk.folded { return desk.foldedPlace(window.id, f, area) }
        if window.maximized { return CGRect(origin: .zero, size: area) }      // (a phone too: green makes it a window you move)
        if desk.halves {                                           // a phone on its side: the front window right, the one before it left
            let w = (area.width - 6) / 2
            return CGRect(x: desk.rightHalf(window.id) ? w + 6 : 0, y: 0, width: w, height: area.height)
        }
        var f = CGRect(x: window.frame.minX + drag.width, y: window.frame.minY + drag.height,
                       width: max(260, window.frame.width + resize.width), height: max(170, window.frame.height + resize.height))
        if desk.keyboardShownNow, isFront {                        // (an iPad's keyboard: the window typed in stays in sight, and goes back)
            f.size.height = min(f.height, max(170, area.height))
            f.origin.y = min(f.minY, max(0, area.height - f.height))
        }
        return f
    }

    private var isFront: Bool { desk.front?.id == window.id }

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.shade(0))
                .simultaneousGesture(TapGesture().onEnded { if !isFront { desk.focus(window.id) } else if case .shell = window.kind { desk.focusShell() } })
        }
        .clipShape(RoundedRectangle(cornerRadius: window.maximized ? 0 : 10))
        .overlay(RoundedRectangle(cornerRadius: window.maximized ? 0 : 10).stroke(.primary.opacity(isFront ? 0.25 : 0.1), lineWidth: 1))
        .overlay(alignment: .bottomTrailing) { if !window.maximized && !fixedPlace { resizeHandle } }
        .scaleEffect(drag == .zero ? 1 : 1.015)                  // lifted while it moves, set down with a little spring
        .shadow(color: .black.opacity(drag != .zero ? 0.65 : isFront ? 0.55 : 0.3), radius: drag != .zero ? 28 : isFront ? 18 : 8, y: drag != .zero ? 12 : 6)
        .animation(.spring(duration: 0.3, bounce: 0.25), value: drag == .zero)
        .frame(width: frame.width, height: frame.height)
        .opacity(frame.height < 60 ? 0 : 1)                       // (half open like a laptop, the keyboard covers the lower one)
        .offset(x: frame.minX + (fixedPlace || window.maximized ? drag.width : 0), y: frame.minY + (fixedPlace ? drag.height : 0))
    }

    /// A phone on its side (two halves): a drag only hints (a swipe to the next window, down to put it away).
    private var fixedPlace: Bool { desk.halves || desk.folded != nil }

    private var titleBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 0) {
                dot(.red, "xmark", "Close") { desk.close(window.id) }
                dot(.yellow, "minus", "Put Away") { desk.minimize(window.id) }
                dot(.green, window.maximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", window.maximized ? "Make It a Window" : "Full Size") { desk.toggleMaximize(window.id) }
            }
            Image(systemName: desk.icon(window)).font(.caption).foregroundStyle(.secondary)
            Text(verbatim: desk.title(window, store)).font(.footnote.weight(.semibold)).lineLimit(1)
            Spacer(minLength: 0)
            if case .shell = window.kind {                         // the keyboard, on purpose (a tap on the title never opens it)
                Button { desk.focus(window.id) } label: {
                    KeyboardKey()
                }
                .buttonStyle(.plain).accessibilityLabel(Text("Show keyboard"))
            }
            if case .page(let u) = window.kind, Desktop.isLinuxApp(u) {
                Button { if !isFront { desk.focus(window.id, keyboard: false) }; desk.togglePad(window) } label: {
                    BarKey(symbol: "dpad", on: desk.pads.contains(window.id))
                }
                .buttonStyle(.plain).accessibilityLabel(Text("Arrow keys"))
                Button { if !isFront { desk.focus(window.id) }; desk.keyboard(window).toggle() } label: {
                    KeyboardKey()
                }
                .buttonStyle(.plain).accessibilityLabel(Text("Show keyboard"))
            }
        }
        .padding(.horizontal, 6)
        .frame(height: desk.compact ? 40 : 36)
        .modifier(PocketGlass(shape: Rectangle(), tint: Color.shade(isFront ? 0.22 : 0.12).opacity(0.75),
                              fallback: AnyShapeStyle(isFront ? Color.shade(0.2) : Color.shade(0.14))))
        .background(Color.shade(0.1).opacity(window.maximized ? 1 : 0.9))   // (the title of the window behind showed through)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .named("desk"))
                .onChanged { v in
                    if fixedPlace {                                // follows the finger a little: a swipe, or down to put it away
                        drag = CGSize(width: v.translation.width * 0.3, height: max(0, v.translation.height) * 0.3)
                        return
                    }
                    if window.maximized {                          // pulled down: a window again, under the finger
                        if v.translation.height > 28 && v.translation.height > abs(v.translation.width) { desk.unmaximize(window.id, under: v.location.x); dragBase = v.translation }
                        else if desk.compact { drag = CGSize(width: v.translation.width * 0.3, height: 0) }   // (a phone: sideways to the next window)
                        return
                    }
                    drag = CGSize(width: v.translation.width - dragBase.width, height: v.translation.height - dragBase.height)
                }
                .onEnded { v in
                    defer { dragBase = .zero }
                    if fixedPlace {
                        withAnimation(.spring(duration: 0.32, bounce: 0.2)) {
                            if v.translation.height > 90 && abs(v.translation.height) > abs(v.translation.width) { desk.minimize(window.id) }
                            else if abs(v.translation.width) > 70 { desk.cycle(from: window.id, forward: v.translation.width < 0) }
                            drag = .zero
                        }
                        return
                    }
                    if window.maximized {
                        withAnimation(.spring(duration: 0.32, bounce: 0.2)) {
                            if desk.compact && abs(v.translation.width) > 70 && abs(v.translation.width) > v.translation.height { desk.cycle(from: window.id, forward: v.translation.width < 0) }
                            drag = .zero
                        }
                        return
                    }
                    withAnimation(.spring(duration: 0.3)) {
                        desk.drop(window.id, finger: v.location, in: area, to: window.frame.offsetBy(dx: drag.width, dy: drag.height))
                        drag = .zero
                    }
                }
        )
        .onTapGesture(count: 2) { desk.toggleMaximize(window.id) }
        .onTapGesture { if !isFront { desk.focus(window.id, keyboard: false) } }   // (its buttons take their own taps)
    }

    private func dot(_ c: Color, _ symbol: String, _ name: LocalizedStringKey, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Circle().fill(c.opacity(0.9)).frame(width: 16, height: 16)
                .overlay(Image(systemName: symbol).font(.system(size: 8, weight: .black)).foregroundStyle(.black.opacity(0.6)))
                .frame(width: 40, height: 40).contentShape(Rectangle())   // (a finger's room: 40 points)
        }
        .buttonStyle(.plain).accessibilityLabel(Text(name))
    }

    private var resizeHandle: some View {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
            .font(.system(size: 10, weight: .bold)).rotationEffect(.degrees(90))
            .foregroundStyle(.primary.opacity(0.5))
            .frame(width: 26, height: 26)
            .frame(width: 38, height: 38, alignment: .bottomTrailing)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("desk"))
                    .onChanged { v in resize = v.translation }
                    .onEnded { v in
                        var f = window.frame
                        f.size.width += v.translation.width; f.size.height += v.translation.height
                        desk.move(window.id, to: f)
                        resize = .zero
                    }
            )
    }

    @ViewBuilder private var content: some View {
        switch window.kind {
        case .shell(let id):
            if let s = store.session(id) { ShellView(session: s, focus: false).id(s.id) } else { Color.black }
        case .page(let u) where Desktop.isLinuxApp(u):
            LinuxAppPage(model: desk.page(window), app: Launcher.at(u.port), keyboard: desk.keyboard(window),
                         opened: { if let p = u.port { desk.opening.remove(p) } },
                         again: { l in desk.launch(l, store, again: true) },
                         closing: desk.closing[window.id], closeNow: { desk.close(window.id, force: true) }, stay: { desk.closing[window.id] = nil },
                         pad: desk.pads.contains(window.id))
        case .page where Desktop.webProgram(window.kind) != nil:
            WebProgramPage(window: window, program: Desktop.webProgram(window.kind)!)
        case .page:
            DesktopPage(model: desk.page(window))
        case .vscode:
            VSCodeWindow(window: window)
        case .codex:
            CodexChat()
        case .files(let path):
            FilesWindow(place: path) { to in if let i = desk.windows.firstIndex(where: { $0.id == window.id }) { desk.windows[i].kind = .files(to) } }
        case .editor(let path):
            EditorWindow(file: desk.file(window, path))
        }
    }
}

/// A page in a window (WKWebView), with a thin address row.
struct DesktopPage: View {
    @ObservedObject var model: BrowserModel

    private var addressRow: some View {
            HStack(spacing: 0) {
                Button { model.web.goBack() } label: { Image(systemName: "chevron.backward").finger() }.disabled(!model.canBack).accessibilityLabel(Text("Back"))
                Button { model.web.reload() } label: { Image(systemName: "arrow.clockwise").finger() }.accessibilityLabel(Text("Reload"))
                Text(verbatim: model.url?.absoluteString ?? "").font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
                if model.loading { ProgressView().controlSize(.mini) }
            }
            .buttonStyle(.plain).font(.footnote)
            .padding(.horizontal, 4).frame(height: 36)
            .background(Color.shade(0.11))
    }

    var body: some View {
        VStack(spacing: 0) {
            addressRow
            DesktopWeb(model: model)
                .overlay {
                    if let f = model.failed {
                        ContentUnavailableView { Label("Nothing answers here", systemImage: "network.slash") } description: { Text(f) } actions: {
                            Button("Try again") { model.again() }
                        }
                        .background(Color.shade(0.08))
                    }
                }
        }
    }
}

/// A program with a page (JupyterLab, File Browser): its page once its server answers; until
/// then that it is starting, or that it stopped.
struct WebProgramPage: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var desk = Desktop.shared
    @ObservedObject private var ports = Ports.shared
    let window: Desktop.Window
    let program: Launcher
    @State private var began = Date()
    @State private var waited = false

    var body: some View {
        if ports.list.contains(where: { $0.port == program.port }) {
            DesktopPage(model: desk.page(window))
                .onAppear { if waited { waited = false; OpeningTimes.learn(program.id, Date().timeIntervalSince(began)) }; let m = desk.page(window); if m.failed != nil { m.again() } }
        } else {
            VStack(spacing: 14) {
                Image(systemName: program.symbol).font(.system(size: 44, weight: .light)).foregroundStyle(.tint)
                if store.serving(program.id) {
                    Text("Opening \(program.name)…").font(.headline)
                    OpeningBar(id: program.id, began: began)
                    Text("It appears here by itself. The first start can take a minute.").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                } else {
                    Text("\(program.name) has stopped.").font(.headline)
                    Button("Open again") { began = Date(); desk.launch(program, store, again: true) }.buttonStyle(.borderedProminent).foregroundStyle(Color.onAccent)
                }
                if store.service(program.id) != nil { Button("Show the Terminal") { desk.showTerminal(program.id) }.font(.footnote) }
            }
            .padding().frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.shade(0.08))
            .onAppear { waited = store.serving(program.id); began = Date() }
        }
    }
}

struct DesktopWeb: UIViewRepresentable {
    let model: BrowserModel
    var retry: (() -> Bool)?                                       // (its server is still starting: asked again until it answers, while it runs)
    final class Coordinator: NSObject, WKNavigationDelegate {
        let model: BrowserModel
        let retry: (() -> Bool)?
        init(_ m: BrowserModel, _ r: (() -> Bool)?) { model = m; retry = r }
        private func later(_ u: URL) {
            Pause.after(1) { [weak self] in
                guard let self else { return }
                if self.retry?() == true { self.model.load(u) } else { self.later(u) }
            }
        }
        func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) {
            if (e as NSError).code == NSURLErrorCancelled || BrowserModel.becameDownload(e) { return }
            if retry != nil, let u = (e as NSError).userInfo[NSURLErrorFailingURLErrorKey] as? URL { later(u); return }
            Task { @MainActor in model.failed = (e as NSError).code == NSURLErrorCannotConnectToHost
                ? String(localized: "No server is listening on this port. Start one in a shell, then try again.") : e.localizedDescription }
        }
        func webView(_ w: WKWebView, didFinish n: WKNavigation!) { Task { @MainActor in model.failed = nil } }
        @objc(webView:decidePolicyForNavigationAction:decisionHandler:)
        func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) { decisionHandler(BrowserModel.policy(a)) }
        @objc(webView:decidePolicyForNavigationResponse:decisionHandler:)
        func webView(_ w: WKWebView, decidePolicyFor r: WKNavigationResponse, decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) { decisionHandler(BrowserModel.policy(r)) }
        func webView(_ w: WKWebView, navigationAction: WKNavigationAction, didBecome d: WKDownload) { d.delegate = model }
        func webView(_ w: WKWebView, navigationResponse: WKNavigationResponse, didBecome d: WKDownload) { d.delegate = model }
        /// iOS ended the page's own process (memory, or the app was away): white until it loads again.
        func webViewWebContentProcessDidTerminate(_ w: WKWebView) {
            Diagnostics.note("a desktop page's process ended")
            Pause.after(0.5) { w.reload() }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(model, retry) }
    func makeUIView(context: Context) -> WKWebView { model.web.navigationDelegate = context.coordinator; return model.web }
    func updateUIView(_ w: WKWebView, context: Context) {}
}

/// VS Code's window: its page once the server answers; before that, install or start it.
/// VS Code's server answers, its page has not drawn yet (it was an empty white one meanwhile).
private struct VSCodeOpening: View {
    @ObservedObject var model: BrowserModel
    @State private var drawn = false
    @State private var began = Date()

    var body: some View {
        Group {
            if !drawn, model.failed == nil {
                VStack(spacing: 14) {
                    Image(systemName: "chevron.left.forwardslash.chevron.right").font(.system(size: 44, weight: .light)).foregroundStyle(.tint)
                    Text("Opening \("VS Code")…").font(.headline)
                    OpeningBar(id: "vscode-page", began: began)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.shade(0.08))
            }
        }
        .task {
            let start = Date()
            began = start
            while !Task.isCancelled, Date().timeIntervalSince(start) < 90 {   // (never for good: whatever the page says is seen then)
                if (try? await model.web.evaluateJavaScript("!!document.querySelector('.monaco-workbench .part.activitybar, .monaco-workbench .part.editor')")) as? Bool == true { break }
                await Pause.main(0.3)
            }
            guard !Task.isCancelled else { return }
            OpeningTimes.learn("vscode-page", Date().timeIntervalSince(start))
            drawn = true
        }
    }
}

struct VSCodeWindow: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var v = VSCode.shared
    @ObservedObject private var ports = Ports.shared
    @ObservedObject private var programs = ProgramManager.shared
    @ObservedObject private var desk = Desktop.shared
    let window: Desktop.Window

    var body: some View {
        let _ = programs.revision
        if v.running {
            DesktopPage(model: desk.page(window)).overlay { VSCodeOpening(model: desk.page(window)) }
        } else {
            VStack(spacing: 14) {
                Image(systemName: "chevron.left.forwardslash.chevron.right").font(.system(size: 44, weight: .light)).foregroundStyle(.tint)
                Text("VS Code").font(.title2.bold())
                if let p = VSCode.program, let f = programs.progress[programs.key(p, .debian)] {
                    ProgressView(value: f).frame(maxWidth: 260)
                    Text("Downloading VS Code (about 220 MB)…").font(.footnote).foregroundStyle(.secondary)
                } else if v.starting {
                    OpeningBar(id: "code-server", began: v.startedAt ?? Date())
                    Text("VS Code is starting. The first start takes a few minutes.").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    serverLog
                } else if v.portTaken {
                    Text("Port 8080 is used by another program. Stop it, then start VS Code.").font(.footnote).foregroundStyle(.orange).multilineTextAlignment(.center)
                } else if v.startedAt != nil {
                    Text(v.opened ? "VS Code has stopped." : "VS Code stopped before it opened.").font(.footnote.weight(.semibold)).foregroundStyle(.orange)
                    serverLog
                    Button("Start VS Code Again") { v.start(store) }.buttonStyle(.borderedProminent)
                } else if v.installed {
                    Button("Start VS Code") { v.start(store) }.buttonStyle(.borderedProminent)
                } else {
                    Text("VS Code as code-server, running in Debian on this device. About 220 MB.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 320)
                    Button("Download VS Code") { v.install() }.buttonStyle(.borderedProminent)
                }
                if let f = programs.failure { Text(verbatim: f).font(.caption).foregroundStyle(.red) }
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.shade(0.08))
            .onChange(of: programs.revision) { _, _ in if v.installed, !v.running, !v.starting, v.startedAt == nil { v.start(store) } }
            .onChange(of: v.running) { _, r in if r { desk.page(window).load(VSCode.url) } }
        }
    }
}

extension VSCodeWindow {
    /// The server shell's last lines, refreshed every second.
    var serverLog: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let text = VSCode.shared.log(store)
            if !text.isEmpty {
                Text(verbatim: text)
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    .frame(maxWidth: 520, alignment: .leading)
                    .padding(10).background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
                    .lineLimit(8)
            }
        }
    }
}

// MARK: - the taskbar

struct Taskbar: View {
    /// (the store's pictures: the time of the status bar there)
    private static func clock(_ now: Date) -> Date {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-showcase") { return Calendar.current.date(bySettingHour: 9, minute: 41, second: 0, of: now) ?? now }
        #endif
        return now
    }

    @EnvironmentObject var store: Store
    @ObservedObject private var desk = Desktop.shared
    @ObservedObject private var ports = Ports.shared
    @ObservedObject private var distros = DistroManager.shared
    @AppStorage("desktop") private var desktopOn = false
    @Binding var showPrograms: Bool
    @Binding var showSettings: Bool
    @State private var showAbout = false
    @State private var naming = false
    @State private var addingServer = false
    @State private var serverAddress = ""
    @ObservedObject private var ssh = SSHServers.shared

    // Home folder backup: /root as one .tar.gz, saved where you choose (iCloud Drive, Files…);
    // caches and VS Code's extensions are left out (they come back by themselves).
    @State private var restoring = false
    @State private var restoreReady = false
    @State private var backupFailed = false
    @State private var unsaved: URL?

    private func backUp() {
        guard let d = Distro.preferred else { return }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd-HHmm"
        let name = "pocketdistro-home-\(f.string(from: Date())).tar.gz"
        let done = d.root.appendingPathComponent("tmp/" + name)
        runInWindow("echo \(said("Backing up the home folder, without caches and VS Code extensions…")); cd / && tar czf /tmp/\(name).part --exclude=root/.cache --exclude=root/.npm "
                    + "--exclude=root/.local/share/code-server/extensions --exclude=root/.bun/install/cache --exclude='root/Files/pocketdistro-home-*' root; "
                    + "r=$?; if [ $r = 1 ] && tar --version 2>/dev/null | grep -q GNU; then r=0; fi; if [ $r = 0 ]; then mv /tmp/\(name).part /tmp/\(name); echo \(said("The backup is ready. Choose where to save it.")); "   // (GNU tar's 1: a file changed while it was read)
                    + "else rm -f /tmp/\(name).part; echo \(said("The backup failed.")); fi")
        Task { @MainActor in
            for _ in 0..<3600 {
                if FileManager.default.fileExists(atPath: done.path) { share(done); return }
                await Pause.main(1)
            }
        }
    }

    /// Offered again until it is saved, or the person says to delete it.
    private func share(_ url: URL) {
        guard UIApplication.shared.applicationState == .active else { Pause.after(1) { share(url) }; return }
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive }),
              var top = scene.keyWindow?.rootViewController else { unsaved = url; return }
        while let p = top.presentedViewController { top = p }
        let vc = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        vc.completionWithItemsHandler = { how, saved, _, e in
            if saved, e == nil, how != .copyToPasteboard { try? FileManager.default.removeItem(at: url) } else { unsaved = url }
        }
        vc.popoverPresentationController?.sourceView = top.view
        vc.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.maxY - 40, width: 1, height: 1)
        top.present(vc, animated: true)
    }

    private func picked(_ r: Result<URL, Error>) {
        guard case .success(let u) = r, let d = Distro.preferred else { backupFailed = true; return }
        let ok = u.startAccessingSecurityScopedResource(); defer { if ok { u.stopAccessingSecurityScopedResource() } }
        let dst = d.root.appendingPathComponent("tmp/pocketdistro-restore.tar.gz")
        try? FileManager.default.removeItem(at: dst)
        do { try FileManager.default.copyItem(at: u, to: dst); restoreReady = true } catch { backupFailed = true }
    }

    /// A line for `echo`, in the person's language.
    private func said(_ s: String.LocalizationValue) -> String { "'" + String(localized: s).replacingOccurrences(of: "'", with: "’") + "'" }

    private func runInWindow(_ command: String) {
        guard let d = Distro.preferred else { return }
        store.run(command, in: d)
        if let s = store.current { desk.open(.shell(s.id)); desk.focusShell() }
    }
    @State private var workspaceName = ""

    /// The servers the desktop started itself, by name, and the ones started in shells.
    private var serving: [Launcher] { store.services.filter { !$0.exited }.compactMap { $0.service.flatMap(Launcher.anyWindow) }.filter { !$0.isLinuxApp } }
    private var others: [Ports.Port] {
        ports.shown.filter { p in p.port != VSCode.port && p.port != Int(VSCodeProxy.port) && !serving.contains { $0.port == p.port } }
    }
    @ViewBuilder private var servers: some View {
        ForEach(serving) { l in
            Menu {
                Button { desk.launch(l, store) } label: { Label("Open", systemImage: "arrow.up.forward.app") }
                Button { desk.showTerminal(l.id) } label: { Label("Show the Terminal", systemImage: "terminal") }
                Button(role: .destructive) {
                    for w in desk.windows where Desktop.webProgram(w.kind)?.id == l.id || l.id == "code-server" && w.kind == .vscode { desk.close(w.id, force: true) }
                    store.endService(l.id)
                } label: { Label("Stop", systemImage: "stop.circle") }
            } label: { Label { Text(verbatim: l.name) } icon: { Image(systemName: l.symbol) } }
        }
        ForEach(others) { p in
            Button { desk.open(.page(Ports.url(p.port))) } label: { Text(verbatim: p.program.isEmpty ? "localhost:\(p.port)" : "localhost:\(p.port) · \(p.program)") }
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Color.clear.frame(width: 0, height: 0)
                .alert("Save This Layout", isPresented: $naming) {
                    TextField("Name, for example Work", text: $workspaceName)
                    Button("Save") { desk.saveWorkspace(workspaceName); workspaceName = "" }
                    Button("Cancel", role: .cancel) { workspaceName = "" }
                } message: { Text("The open windows and where they are. Open it again from Workspaces in the Pocket menu.") }
                .fileImporter(isPresented: $restoring, allowedContentTypes: [.gzip, .data]) { picked($0) }
                .alert("Restore the Home Folder?", isPresented: $restoreReady) {
                    Button("Restore", role: .destructive) {
                        runInWindow("cd / && f=/tmp/pocketdistro-restore.tar.gz; echo \(said("Checking the backup…")); if ! tar tzf $f > /dev/null 2>&1; then echo \(said("This backup is damaged or incomplete. Nothing was changed.")); "
                                    + "elif tar xzf $f root; then echo \(said("The home folder is restored.")); else echo \(said("Not everything could be restored.")); fi; rm -f $f")
                    }
                    Button("Cancel", role: .cancel) {}
                } message: { Text("Files from the backup replace the ones with the same name in /root. Other files stay.") }
                .alert("The backup is not saved yet", isPresented: Binding(get: { unsaved != nil }, set: { if !$0 { unsaved = nil } })) {
                    Button("Save…") { if let u = unsaved { Pause.after(0.4) { share(u) } } }
                    Button("Delete the Backup", role: .destructive) { if let u = unsaved { try? FileManager.default.removeItem(at: u) } }
                }
                .alert("The backup could not be read. Choose a file named pocketdistro-home-….tar.gz.", isPresented: $backupFailed) { Button("OK", role: .cancel) {} }
                .alert("Add Server", isPresented: $addingServer) {
                    TextField("user@host or user@host:port", text: $serverAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Add") { ssh.add(serverAddress); serverAddress = "" }
                    Button("Cancel", role: .cancel) { serverAddress = "" }
                } message: { Text("It opens in a terminal window. A password is typed there; with My SSH Key on the server, none is needed.") }
                .alert("What Runs Here", isPresented: $showAbout) { Button("OK", role: .cancel) {} } message: {
                    Text("Terminal programs (Claude Code, Codex, Python, git…) and anything with a web page (VS Code, Jupyter, your own sites) open in windows. Linux programs with windows (LibreOffice Writer, Thonny…) each open in a window of their own. All of them are in Programs.")
                }
            Menu {
                Section {
                    ForEach(distros.installed) { d in
                        Button { desk.newShell(store, d) } label: { Label(d.name, systemImage: "terminal") }
                    }
                }
                Button { openVSCode(store) } label: { Label("VS Code", systemImage: "chevron.left.forwardslash.chevron.right") }
                Button { desk.open(.files(LinuxPath.home)) } label: { Label("Home Folder", systemImage: "folder") }
                Menu {
                    ForEach(Launcher.withIcons) { l in
                        Button { desk.launch(l, store) } label: { Label { Text(verbatim: l.name) } icon: { Image(systemName: l.symbol) } }
                    }
                    Divider()
                    Button { showPrograms = true } label: { Label("Install More Programs…", systemImage: "arrow.down.circle") }
                } label: { Label("Programs", systemImage: "shippingbox") }
                if !ports.shown.isEmpty || !serving.isEmpty {
                    Menu { servers } label: { Label("Servers", systemImage: "globe") }
                }
                Menu {
                    ForEach(desk.workspaces, id: \.self) { n in
                        Button { desk.openWorkspace(n, store) } label: { Text(verbatim: n) }
                    }
                    Button { naming = true } label: { Label("Save This Layout…", systemImage: "plus.rectangle.on.rectangle") }
                    if !desk.workspaces.isEmpty {
                        Menu {
                            ForEach(desk.workspaces, id: \.self) { n in
                                Button(role: .destructive) { desk.deleteWorkspace(n) } label: { Text(verbatim: n) }
                            }
                        } label: { Label("Delete", systemImage: "trash") }
                    }
                } label: { Label("Workspaces", systemImage: "rectangle.3.group") }
                Menu {
                    ForEach(ssh.list, id: \.self) { h in
                        Button { runInWindow(SSHServers.command(h)) } label: { Label(h, systemImage: "server.rack") }
                    }
                    Button { addingServer = true } label: { Label("Add Server…", systemImage: "plus") }
                    Button { runInWindow(SSHServers.keyCommand) } label: { Label("My SSH Key", systemImage: "key") }
                    if !ssh.list.isEmpty {
                        Menu {
                            ForEach(ssh.list, id: \.self) { h in Button(role: .destructive) { ssh.remove(h) } label: { Text(verbatim: h) } }
                        } label: { Label("Delete", systemImage: "trash") }
                    }
                } label: { Label("SSH", systemImage: "network") }
                Menu {
                    Button { backUp() } label: { Label("Back Up the Home Folder", systemImage: "externaldrive.badge.icloud") }
                    Button { restoring = true } label: { Label("Restore from a Backup…", systemImage: "arrow.counterclockwise") }
                } label: { Label("Backup", systemImage: "externaldrive.badge.timemachine") }
                Divider()
                Button { showAbout = true } label: { Label("What Runs Here", systemImage: "info.circle") }
                Button { showSettings = true } label: { Label("Settings", systemImage: "gearshape") }
                Button { leaveDesktop(store); desktopOn = false } label: { Label("Leave the Desktop", systemImage: "rectangle.portrait.and.arrow.right") }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "terminal.fill")
                    Text("Pocket").font(.subheadline.weight(.semibold))
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .modifier(PocketGlass(shape: Capsule(), tint: .green.opacity(0.35), interactive: true, fallback: AnyShapeStyle(Color.green.opacity(0.28))))
            }
            ScrollViewReader { bar in ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(desk.inOrder) { w in
                        Button {
                            if let i = desk.windows.firstIndex(of: w) {
                                if desk.front?.id == w.id { desk.minimize(w.id) } else { desk.windows[i].minimized = false; desk.focus(w.id) }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: desk.icon(w)).font(.caption)
                                Text(verbatim: desk.title(w, store)).font(.caption).lineLimit(1)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .frame(maxWidth: 170)
                            .opacity(w.minimized ? 0.6 : 1)
                            .modifier(PocketGlass(shape: Capsule(), tint: desk.front?.id == w.id ? Color.primary.opacity(0.18) : nil, interactive: true,
                                                  fallback: AnyShapeStyle(desk.front?.id == w.id ? Color.primary.opacity(0.2) : Color.primary.opacity(w.minimized ? 0.04 : 0.1))))
                        }
                        .buttonStyle(.plain)
                        .contextMenu {                             // (held: without bringing it to the front first)
                            Button { desk.toggleMaximize(w.id) } label: { Label(w.maximized ? "Make It a Window" : "Full Size", systemImage: "arrow.up.left.and.arrow.down.right") }
                            Button { desk.minimize(w.id) } label: { Label("Put Away", systemImage: "minus") }
                            Button(role: .destructive) { desk.close(w.id) } label: { Label("Close", systemImage: "xmark") }
                        }
                        .id(w.id)
                    }
                }
            }
            .onChange(of: desk.front?.id, initial: true) { _, id in if let id { withAnimation { bar.scrollTo(id, anchor: .center) } } }   // (the front one's button in sight)
            }
            Spacer(minLength: 0)
            if !ports.shown.isEmpty || !serving.isEmpty {          // the servers that run: tapped, their list
                Menu { servers } label: {
                    Label("\(serving.count + others.count)", systemImage: "dot.radiowaves.left.and.right").font(.caption).foregroundStyle(.green)
                        .frame(minWidth: 40, minHeight: 40).contentShape(Rectangle())
                }
                .accessibilityLabel(Text("Servers"))
            }
            TimelineView(.everyMinute) { ctx in
                Text(Self.clock(ctx.date), style: .time).font(.caption.monospacedDigit())
            }
            .padding(.trailing, 8)
        }
        .padding(.horizontal, 8)
        .frame(height: 44)
        .background(.ultraThinMaterial)
        .foregroundStyle(.primary)
    }
}

/// A drawing of the desktop for the Pro screen (no live shells in it).
struct DesktopPreview: View {
    var body: some View {
        ZStack(alignment: .topLeading) {
            Wallpaper()
            fakeWindow("VS Code", x: 0.04, y: 0.07, w: 0.6, h: 0.68) {
                HStack(spacing: 0) {
                    Rectangle().fill(Color(white: 0.16)).frame(width: 34)
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(0..<7) { i in
                            RoundedRectangle(cornerRadius: 2).fill([Color.purple, .blue, .green, .orange, .blue, .cyan, .gray][i].opacity(0.75))
                                .frame(width: CGFloat([90, 140, 60, 120, 80, 150, 70][i]), height: 5)
                        }
                    }
                    .padding(8)
                    Spacer()
                }
            }
            fakeWindow("Terminal", x: 0.5, y: 0.3, w: 0.46, h: 0.55) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: "$ python3 app.py").foregroundStyle(.green)
                    Text(verbatim: "Serving on port 8000").foregroundStyle(.orange)
                    Text(verbatim: "GET /index.html 200").foregroundStyle(.white.opacity(0.8))
                }
                .font(.system(size: 8, design: .monospaced)).padding(8)
            }
            VStack {
                Spacer()
                HStack {
                    Capsule().fill(Color.green.opacity(0.35)).frame(width: 46, height: 14)
                    RoundedRectangle(cornerRadius: 4).fill(.white.opacity(0.18)).frame(width: 44, height: 12)
                    RoundedRectangle(cornerRadius: 4).fill(.white.opacity(0.1)).frame(width: 44, height: 12)
                    Spacer()
                }
                .padding(6).background(.ultraThinMaterial)
            }
        }
    }

    private func fakeWindow<C: View>(_ title: String, x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat, @ViewBuilder _ c: () -> C) -> some View {
        let content = c()
        return GeometryReader { g in
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    Circle().fill(.red).frame(width: 6); Circle().fill(.yellow).frame(width: 6); Circle().fill(.green).frame(width: 6)
                    Text(verbatim: title).font(.system(size: 8, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
                    Spacer()
                }
                .padding(.horizontal, 6).frame(height: 14).background(Color(white: 0.2))
                content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(Color(white: 0.07))
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .shadow(radius: 6)
            .frame(width: g.size.width * w, height: g.size.height * h)
            .offset(x: g.size.width * x, y: g.size.height * y)
        }
    }
}
