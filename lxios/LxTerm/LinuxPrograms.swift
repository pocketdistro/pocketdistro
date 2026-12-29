import SwiftUI

/// Programs with windows that the app does not know. Two ways in: one the person installed (apt puts
/// its menu entry into /usr/share/applications) has an icon on the Desktop; one started in a tab
/// (python3 game.py, or Claude Code running it) gets a display when it connects to one: each tab's
/// DISPLAY is a number nobody serves until then (engine.c, lx_engine_displays).
@MainActor final class LinuxPrograms: ObservableObject {
    static let shared = LinuxPrograms()

    /// Installed by the person, by name.
    @Published private(set) var installed: [Launcher] = []
    /// The displays of tabs, while they are there: number -> what opened it.
    @Published private(set) var tabs: [Int: Launcher] = [:]

    /// What the app says about a program that wants a window.
    struct Note: Equatable {
        enum Kind { case opening, open, parts, pro }
        let kind: Kind, display: Int, program: String
    }
    @Published var note: Note?

    private static let page = "vnc.html?autoconnect=true&resize=remote&reconnect=true&reconnect_delay=1000"

    // MARK: started in a tab

    func start() {
        lx_engine_displays { display, name in                      // (on the program's own thread)
            let n = Int(display), program = name.map { String(cString: $0) } ?? ""
            DispatchQueue.main.async { MainActor.assumeIsolated { LinuxPrograms.shared.wanted(n, program) } }
        }
        load()
    }

    private var told = Set<String>()                               // (without Pro: said once for each program)

    private func wanted(_ d: Int, _ program: String) {
        Diagnostics.note("\(program) wants a window (display \(d))")
        guard Distro.debian.installed, let store = Store.shared else { lx_engine_no_display(Int32(d)); return }
        guard Pro.shared.unlocked else {
            lx_engine_no_display(Int32(d))
            if told.insert(program).inserted { note = Note(kind: .pro, display: d, program: program) }
            return
        }
        guard LinuxAppStore.shared.hasBase else {                  // (it waits a minute for the answer)
            let n = Note(kind: .parts, display: d, program: program)
            note = n
            Pause.after(60) { if self.note == n { self.dismiss() } }
            return
        }
        open(d, program, store)
    }

    /// The parts every window needs (the X server, noVNC), then the program that waits for them.
    func getParts() {
        guard let n = note, n.kind == .parts else { return }
        note = nil
        Task { @MainActor in
            if await LinuxAppStore.shared.installBase(), let store = Store.shared { self.open(n.display, n.program, store) }
            else { lx_engine_no_display(Int32(n.display)) }
        }
    }

    func dismiss() {
        if let n = note, n.kind == .parts { lx_engine_no_display(Int32(n.display)) }
        note = nil
    }

    private func open(_ d: Int, _ program: String, _ store: Store) {
        let port = 7000 + d, root = Distro.debian.root
        let l = Launcher(id: "x-tab-\(d)", name: program.isEmpty ? "Linux" : program, symbol: "macwindow", command: "pocket-x \(port) '' pocket-x-screen",
                         port: port, path: LinuxPrograms.page).needs(500, 360)
        tabs[d] = l
        let a = UserDefaults.standard.bool(forKey: "desktop") ? Desktop.shared.area : (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen.bounds.size ?? CGSize(width: 1024, height: 768)
        let s = max(1, l.smallest.width / max(200, a.width))       // (its first size; the window corrects it once it is there)
        try? Data("\(Int(a.width * s))x\(Int(max(200, a.height - 120) * s))".utf8).write(to: LinuxAppPage.size(port, root))
        try? FileManager.default.removeItem(at: LinuxAppPage.step(port, root))
        store.startService(l.id, l.command, in: .debian)
        let n = Note(kind: .opening, display: d, program: l.name)
        note = n
        Pause.after(30) { if self.note == n { self.note = nil } }  // (one that only asked for a display, or takes long: its window still comes)
        look(d, l)
    }

    /// Its window comes once the program has one: one that only asked for a display shows nothing.
    private func look(_ d: Int, _ l: Launcher) {
        Pause.after(0.5) {
            guard self.tabs[d]?.id == l.id, let store = Store.shared, store.serving(l.id) else { return }
            let step = (try? String(contentsOf: LinuxAppPage.step(7000 + d, Distro.debian.root), encoding: .utf8)) ?? ""
            guard step.hasPrefix("open") else { self.look(d, l); return }
            if Desktop.shown { self.note = nil; self.show(d) } else { self.note = Note(kind: .open, display: d, program: l.name) }
        }
    }

    func show(_ d: Int) {
        guard let l = tabs[d], let u = l.url else { return }
        note = nil
        if Desktop.shown { Desktop.shared.open(.page(u)); return }
        NotificationCenter.default.post(name: .lxCloseSheets, object: nil)
        UserDefaults.standard.set(true, forKey: "desktop")
        Pause.after(0.6) { Desktop.shared.open(.page(u)) }         // (once it knows its size)
    }

    /// A display ended: the last window on it was closed, or it did not start.
    func ended(_ id: String) {
        guard let d = tabs.first(where: { $0.value.id == id })?.key else { return }
        lx_engine_no_display(Int32(d))
        if let n = note, n.display == d, n.kind == .opening || n.kind == .open { note = nil }
        tabs[d] = nil
    }

    // MARK: installed by the person

    private struct Entry: Codable, Equatable { let file: String; let name: String; let exec: String; let program: String; let symbol: String; let slot: Int }
    private static let key = "linuxPrograms"
    private var entries: [Entry] = [] { didSet { installed = entries.map(LinuxPrograms.launcher) } }

    private static func launcher(_ e: Entry) -> Launcher {
        Launcher(id: "x-u-" + e.file, name: e.name, symbol: e.symbol, command: "pocket-x \(7060 + e.slot) '' pocket-x-screen \(e.exec)",
                 port: 7060 + e.slot, path: page, xprog: e.program).needs(500, 360)
    }

    private func load() {
        if let d = UserDefaults.standard.data(forKey: LinuxPrograms.key), let l = try? JSONDecoder().decode([Entry].self, from: d) { entries = l }
        scan()
    }

    private var scanning = false
    private var seen = ""

    /// Reads the menu entries again if a package changed them.
    func scan() {
        guard !scanning, Distro.debian.installed else { if !Distro.debian.installed, !entries.isEmpty { entries = [] }; return }
        scanning = true
        let root = Distro.debian.root, old = entries, before = seen, language = Locale.preferredLanguages.first ?? "en"
        Task { @MainActor in
            defer { scanning = false }
            guard let r = try? await Pause.look({ LinuxPrograms.read(root, old, before, language) }) else { return }
            seen = r.mark
            guard r.entries != entries else { return }
            entries = r.entries
            if let d = try? JSONEncoder().encode(entries) { UserDefaults.standard.set(d, forKey: LinuxPrograms.key) }
        }
    }

    /// Menu entries that come with the app's own programs and with the parts every window needs.
    nonisolated private static let ours: Set<String> = ["abiword", "filezilla", "geany", "librecad", "libreoffice-startcenter", "libreoffice-writer", "libreoffice-xsltfilter",
        "org.gnome.Dia", "org.gnome.GHex", "org.gnome.Meld", "org.gnumeric.gnumeric", "org.thonny.Thonny", "org.xfce.mousepad-settings", "org.xfce.mousepad",
        "pcmanfm-desktop-pref", "pcmanfm", "qalculate-gtk", "rxvt-unicode", "sqlitebrowser"]

    nonisolated private static func read(_ root: URL, _ old: [Entry], _ before: String, _ language: String) -> (entries: [Entry], mark: String) {
        let fm = FileManager.default
        let dirs = ["usr/share/applications", "usr/local/share/applications", "root/.local/share/applications"]
        let mark = dirs.map { d in ((try? fm.attributesOfItem(atPath: root.appendingPathComponent(d).path))?[.modificationDate] as? Date).map { "\($0.timeIntervalSince1970)" } ?? "-" }.joined(separator: " ")
        if mark == before { return (old, mark) }
        var found: [String: (name: String, exec: String, program: String, symbol: String)] = [:]
        for d in dirs {
            for f in (try? fm.contentsOfDirectory(atPath: root.appendingPathComponent(d).path)) ?? [] where f.hasSuffix(".desktop") {
                let id = String(f.dropLast(8))
                if ours.contains(id) || id.hasPrefix("sgt-") || id.contains("'") { continue }
                guard let text = try? String(contentsOf: root.appendingPathComponent(d).appendingPathComponent(f), encoding: .utf8) else { continue }
                found[id] = entry(text, language) { p in exists(p, root) }
            }
        }
        var slots = Set(old.filter { found[$0.file] != nil }.map(\.slot)), out: [Entry] = []
        for (id, e) in found.sorted(by: { $0.key < $1.key }) {
            guard let slot = old.first(where: { $0.file == id })?.slot ?? (0..<40).first(where: { !slots.contains($0) }) else { continue }
            slots.insert(slot)
            out.append(Entry(file: id, name: e.name, exec: e.exec, program: e.program, symbol: e.symbol, slot: slot))
        }
        return (out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }, mark)
    }

    /// Where the program is in the distribution, or nil (its links may be absolute ones: not followed).
    nonisolated private static func exists(_ p: String, _ root: URL) -> String? {
        let places = p.hasPrefix("/") ? [p] : ["/usr/local/bin/", "/usr/bin/", "/usr/games/", "/bin/", "/root/.local/bin/"].map { $0 + p }
        return places.first { (try? FileManager.default.attributesOfItem(atPath: root.path + $0)) != nil }
    }

    /// One menu entry (freedesktop.org's Desktop Entry): nil if it is not for a menu, runs in a terminal, or its program is not there.
    nonisolated static func entry(_ text: String, _ language: String, _ exists: (String) -> String?) -> (name: String, exec: String, program: String, symbol: String)? {
        var f: [String: String] = [:], on = false
        for raw in text.split(whereSeparator: \.isNewline) {
            let l = raw.trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("[") { on = l == "[Desktop Entry]"; continue }
            guard on, !l.hasPrefix("#"), let e = l.firstIndex(of: "=") else { continue }
            let k = l[..<e].trimmingCharacters(in: .whitespaces)
            if f[k] == nil { f[k] = l[l.index(after: e)...].trimmingCharacters(in: .whitespaces) }
        }
        func yes(_ k: String) -> Bool { f[k]?.lowercased() == "true" }
        let kinds = Set((f["Categories"] ?? "").split(separator: ";").map(String.init))
        guard f["Type"] ?? "Application" == "Application", !yes("NoDisplay"), !yes("Hidden"), !yes("Terminal"), f["OnlyShowIn"] == nil,
              !kinds.contains("Settings"), let name = f["Name"], !name.isEmpty, let line = f["Exec"] else { return nil }
        if let t = f["TryExec"], exists(t) == nil { return nil }
        // Exec: %f, %U … stand for files (none here), %% is a percent sign; the rest is as a shell reads it
        var exec = "", it = line.makeIterator()
        while let c = it.next() {
            if c == "%" { if it.next() == "%" { exec.append("%") } } else { exec.append(c) }
        }
        exec = exec.split(separator: " ").joined(separator: " ")
        let words = exec.split(separator: " ").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
        guard let first = words.first(where: { $0 != "env" && !$0.contains("=") }), let program = exists(first), !exec.contains("'") || exec.filter({ $0 == "'" }).count % 2 == 0 else { return nil }
        if ["chromium", "google-chrome-stable", "brave-browser"].contains((first as NSString).lastPathComponent) { exec += " --no-sandbox" }   // (Linux here has one user, root: they refuse to start without it)
        let lang = language.split(separator: "-").first.map(String.init) ?? "en"
        let own = f["Name[\(language.replacingOccurrences(of: "-", with: "_"))]"] ?? f["Name[\(lang)]"] ?? name
        let symbols = [("Game", "gamecontroller"), ("WebBrowser", "globe"), ("Development", "hammer"), ("Graphics", "paintbrush"), ("AudioVideo", "play.rectangle"),
                       ("Spreadsheet", "tablecells"), ("Office", "doc.text"), ("Calculator", "function"), ("Education", "graduationcap"), ("Science", "atom"),
                       ("TerminalEmulator", "terminal"), ("TextEditor", "note.text"), ("FileManager", "folder"), ("Network", "network"), ("System", "gearshape"), ("Utility", "wrench.and.screwdriver")]
        return (own, exec, program, symbols.first { kinds.contains($0.0) }?.1 ?? "macwindow")
    }
}

extension Launcher {
    /// Installed by the person, not one of the app's own list.
    var byUser: Bool { id.hasPrefix("x-u-") }
    /// The display of a tab's programs.
    var ofTab: Bool { id.hasPrefix("x-tab-") }
    @MainActor var url: URL? { port.flatMap { URL(string: Ports.url($0).absoluteString + path) } }

    /// Every program with a window of its own: the app's list, the person's, and those of tabs.
    @MainActor static var windows: [Launcher] { linuxApps + LinuxPrograms.shared.installed + LinuxPrograms.shared.tabs.values }
    @MainActor static func at(_ port: Int?) -> Launcher? { port.flatMap { p in windows.first { $0.port == p } } }
    /// Those with an icon.
    @MainActor static var withIcons: [Launcher] { installed() + linuxApps.filter(\.linuxAppInstalled) + LinuxPrograms.shared.installed }
}

/// "snake.py opened a window · Open", and why it does not open one.
struct WindowNote: ViewModifier {
    @ObservedObject private var programs = LinuxPrograms.shared
    @State private var showPro: String?
    var top: CGFloat = 8

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if let n = programs.note { card(n).padding(.top, top).padding(.horizontal, 12).transition(.move(edge: .top).combined(with: .opacity)) }
            }
            .animation(.spring(duration: 0.3), value: programs.note)
            .sheet(isPresented: Binding(get: { showPro != nil }, set: { if !$0 { showPro = nil } })) {
                ProView(program: showPro) { UserDefaults.standard.set(true, forKey: "desktop") }.font(nil)
            }
    }

    private func card(_ n: LinuxPrograms.Note) -> some View {
        HStack(spacing: 12) {
            if n.kind == .opening { ProgressView() } else { Image(systemName: "macwindow").foregroundStyle(.tint) }
            VStack(alignment: .leading, spacing: 1) {
                switch n.kind {
                case .opening: Text("Opening \(n.program)…").font(.subheadline.weight(.semibold))
                case .open: Text("\(n.program) opened a window").font(.subheadline.weight(.semibold))
                case .parts:
                    Text("\(n.program) wants to open a window").font(.subheadline.weight(.semibold))
                    Text("Windows need parts that are downloaded once: \(LinuxAppStore.shared.baseMegabytes) MB.").font(.caption).foregroundStyle(.secondary)
                case .pro:
                    Text("\(n.program) wants to open a window").font(.subheadline.weight(.semibold))
                    Text("Windows open on the Desktop, which is part of Pro.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .lineLimit(3)
            Spacer(minLength: 8)
            switch n.kind {
            case .opening: EmptyView()
            case .open: small("Open") { programs.show(n.display) }
            case .parts: small("Download") { programs.getParts() }
            case .pro: small("See the Desktop") { showPro = n.program; programs.dismiss() }
            }
            Button { programs.dismiss() } label: { Image(systemName: "xmark").font(.caption.bold()).finger() }
                .foregroundStyle(.secondary).accessibilityLabel(Text("Dismiss"))
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .modifier(PocketGlass(shape: RoundedRectangle(cornerRadius: 14), interactive: true, fallback: AnyShapeStyle(.regularMaterial)))
        .shadow(radius: 8, y: 2)
        .task(id: n) {
            guard n.kind == .pro else { return }
            await Pause.main(12)
            if !Task.isCancelled, programs.note == n { programs.dismiss() }
        }
    }

    private func small(_ t: LocalizedStringKey, _ f: @escaping () -> Void) -> some View {
        Button(t, action: f).buttonStyle(.borderedProminent).controlSize(.small)
    }
}
