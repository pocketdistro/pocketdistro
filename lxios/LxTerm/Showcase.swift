#if DEBUG
import SwiftUI
import WebKit

/// The Desktop's App Store pictures and video (launch arguments -desktop -emptydesk -showcase,
/// scripts/sim-showcase.sh): real programs with real files open in windows, laid out scene by
/// scene. Each scene's name goes to Documents/shots/ready; the script answers in shots/next.
@MainActor enum Showcase {
    private static let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    private static var dir: URL { docs.appendingPathComponent("shots") }
    private static var text = ""
    private static func say(_ s: String) { text += "\(Date()) \(s)\n"; try? Data(text.utf8).write(to: dir.appendingPathComponent("tour.log")) }

    private static func shot(_ name: String) async {
        Ports.shared.announced = nil
        await Pause.main(1.5)
        try? Data(name.utf8).write(to: dir.appendingPathComponent("ready"))
        let t = Date()
        while (try? String(contentsOf: dir.appendingPathComponent("next"), encoding: .utf8)) != name, Date().timeIntervalSince(t) < 180 { await Pause.main(0.2) }
        say("shot \(name)")
    }

    private static func until(_ secs: Double, _ f: () -> Bool) async -> Bool {
        let t = Date()
        while Date().timeIntervalSince(t) < secs { if f() { return true }; await Pause.main(0.5) }
        return f()                                                 // (a busy Mac may wake this much too late)
    }

    static func run(_ store: Store) {
        let desk = Desktop.shared
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let home = Distro.debian.root.appendingPathComponent("root")
        func app(_ id: String) -> Launcher { Launcher.linuxApps.first { $0.short == id }! }
        func id(_ f: (Desktop.Window) -> Bool) -> UUID? { desk.windows.first(where: f)?.id }
        func linux(_ s: String) -> UUID? { id { Desktop.linuxApp($0.kind)?.short == s } }
        /// Only these are shown, the last one in front, each in its part of the desktop (0...1).
        func lay(_ list: [(UUID?, CGRect)]) {
            for i in desk.windows.indices { desk.windows[i].minimized = !list.contains { $0.0 == desk.windows[i].id } }
            for (w, r) in list {
                guard let w, let i = desk.windows.firstIndex(where: { $0.id == w }) else { say("a window is missing"); continue }
                desk.windows[i].maximized = r == .null
                if r != .null { desk.move(w, to: CGRect(x: r.minX * desk.area.width, y: r.minY * desk.area.height, width: r.width * desk.area.width, height: r.height * desk.area.height)) }
                desk.focus(w, keyboard: false)
            }
        }
        /// A window carried from where it is to `to`, as a finger would.
        func carry(_ w: UUID?, to r: CGRect, _ secs: Double) async {
            guard let w, let from = desk.windows.first(where: { $0.id == w })?.frame else { return }
            let to = CGRect(x: r.minX * desk.area.width, y: r.minY * desk.area.height, width: r.width * desk.area.width, height: r.height * desk.area.height)
            let t = Date()
            while true {
                let p = min(1, Date().timeIntervalSince(t) / secs), e = p * p * (3 - 2 * p)
                func m(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * e }
                desk.move(w, to: CGRect(x: m(from.minX, to.minX), y: m(from.minY, to.minY), width: m(from.width, to.width), height: m(from.height, to.height)))
                if p >= 1 { return }
                await Pause.main(1.0 / 60)
            }
        }
        func open(_ l: Launcher, _ command: String) async {
            guard let port = l.port else { return }
            if !l.linuxAppInstalled { let ok = await LinuxAppStore.shared.install(l.short); say("installed \(l.short): \(ok)") }
            desk.opening.insert(port)
            try? FileManager.default.removeItem(at: LinuxAppPage.step(port, Distro.debian.root))
            store.startService(l.id, "cd /root; " + command, in: .debian)
            desk.open(.page(URL(string: Ports.url(port).absoluteString + l.path)!))
            let ok = await until(400) { !desk.opening.contains(port) }
            say("\(l.short) drawn: \(ok)")
            await Pause.main(12)                                   // (its file read, its chart drawn)
        }
        func turn(_ m: UIInterfaceOrientationMask) async {
            let s = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
            s?.requestGeometryUpdate(.iOS(interfaceOrientations: m)) { e in Task { @MainActor in say("turn: \(e)") } }
            await Pause.main(3)
            say("desktop \(desk.area)")
        }
        /// VS Code with the script open, next to another window (left; VS Code right and in front).
        func vscode(beside other: UUID?, _ left: CGRect, _ right: CGRect) async {
            VSCode.shared.install()
            guard await until(900, { VSCode.shared.installed }) else { say("VS Code was not installed"); return }
            openVSCode(store)
            let up = await until(1000) { VSCode.shared.running }
            say("VS Code runs: \(up), starting: \(VSCode.shared.starting)")
            if !up { say(store.service("code-server")?.tail(3000).debugDescription ?? "no server shell") }
            guard let w = desk.windows.first(where: { $0.kind == .vscode }) else { say("no VS Code window"); return }
            lay([(other, left), (w.id, right)])
            let at = VSCode.url
            var c = URLComponents(url: at, resolvingAgainstBaseURL: false)!
            c.queryItems = [URLQueryItem(name: "folder", value: "/root"), URLQueryItem(name: "payload", value: "[[\"openFile\",\"vscode-remote://localhost:\(at.port ?? 8080)/root/sunflower.py\"]]")]
            desk.page(w).load(c.url!)
            // (its theme and Python's colours come once its extensions run: minutes on a busy Mac)
            var seen = ""
            let t = Date()
            while Date().timeIntervalSince(t) < 900 {
                seen = (try? await desk.page(w).web.evaluateJavaScript("(document.querySelector('.monaco-workbench.vs-dark')?'dark':'light')+' '+new Set([...document.querySelectorAll('.view-line span span')].map(e=>e.className)).size")) as? String ?? ""
                if seen.hasPrefix("dark"), Int(seen.dropFirst(5)) ?? 0 > 2 { break }
                await Pause.main(5)
            }
            say("VS Code shows: \(seen) after \(Int(Date().timeIntervalSince(t))) s")
            await Pause.main(20)
        }
        Task { @MainActor in
            await Pause.main(4)
            let phone = UIDevice.current.userInterfaceIdiom == .phone, duo = ProcessInfo.processInfo.arguments.contains("-duo"), fm = FileManager.default
            for f in ["sunflower.py", "snake.py", "trip-budget-wide.xlsx", "trip-budget.xlsx", "sunflower-notes.odt"] { try? fm.copyItem(at: docs.appendingPathComponent("showcase/" + f), to: home.appendingPathComponent(f)) }
            let conf = home.appendingPathComponent(".local/share/code-server/User")
            try? fm.createDirectory(at: conf, withIntermediateDirectories: true)
            try? Data(#"{"workbench.startupEditor":"none","workbench.colorTheme":"Default Dark Modern","editor.fontSize":14,"editor.minimap.enabled":false,"chat.commandCenter.enabled":false,"workbench.secondarySideBar.defaultVisibility":"hidden","files.exclude":{"**/.*":true}}"#.utf8).write(to: conf.appendingPathComponent("settings.json"))
            if !phone { await turn(.landscapeRight) }
            if ProcessInfo.processInfo.arguments.contains("-laptop") {   // (the fold runs across the upright display)
                await turn(.portrait)
                if desk.area.width > desk.area.height { say("not upright: no laptop scenes"); await shot("done"); return }
            }

            if duo {                                               // (fewer names in the taskbar; Thonny: the code alone)
                for w in desk.windows { desk.close(w.id, force: true) }
                let conf = home.appendingPathComponent(".config/Thonny")
                try? fm.createDirectory(at: conf, withIntermediateDirectories: true)
                let f = conf.appendingPathComponent("configuration.ini"), had = (try? String(contentsOf: f, encoding: .utf8)) ?? ""
                if !had.contains("[view]") { try? Data((had + "\n[general]\nui_mode = regular\n[view]\nShellView.visible = False\n").utf8).write(to: f) }
            }

            // the shell: the script run, its page served
            store.newSession(.debian)
            guard let sh = store.current else { say("no shell"); return }
            desk.open(.shell(sh.id))
            await Pause.main(8)
            @MainActor func type(_ s: String, _ wait: Double) async { for c in s.utf8 { sh.sendKeys([c]); await Pause.main(0.05) }; await Pause.main(wait) }
            await type("clear; python3 sunflower.py\r", 12)
            store.startService("showcase-page", "cd /root; python3 -m http.server 8000", in: .debian)
            _ = await until(60) { Ports.shared.list.contains { $0.port == 8000 } }
            let url = URL(string: "http://localhost:8000/index.html")!
            desk.open(.page(url))
            let page = id { $0.kind == .page(url) }, shell = id { $0.kind == .shell(sh.id) }
            await Pause.main(4)

            await open(app("gnumeric"), "pocket-x 7011 'gnumeric' gnumeric /root/" + (ProcessInfo.processInfo.arguments.contains("-laptop") ? "trip-budget-wide.xlsx" : "trip-budget.xlsx"))
            await open(app("thonny"), "pocket-x 7010 'thonny' thonny /root/" + (duo ? "snake.py" : "sunflower.py"))
            let sheet = linux("gnumeric"), code = linux("thonny")

            @MainActor func front(_ w: UUID?, _ secs: Double) async { if let w { withAnimation(.spring(duration: 0.3)) { desk.focus(w, keyboard: false) } }; await Pause.main(secs) }
            if duo {
                // iPhone Duo's large display. A name with "@112" asks the script to fold it to 112 degrees.
                var turns = 0
                @MainActor func fold(_ to: String, _ pose: String) async {
                    turns += 1
                    await shot("hinge-\(turns)@\(to)")
                    if !(await until(12) { pose == "flat" ? desk.folded == nil : desk.folded?.across == (pose == "laptop") }) {
                        UserDefaults.standard.set(pose, forKey: "fakefold")
                        say("the fold was not seen: \(pose) is laid out without it")
                    }
                    say("\(pose): fold \(String(describing: desk.fold)), desktop \(desk.area)")
                }
                let full = CGRect.null
                await open(app("writer"), "pocket-x 7013 'libreoffice-writer libreoffice-gtk3' /usr/bin/libreoffice --writer /root/sunflower-notes.odt")
                let notes = linux("writer")
                store.startService("showcase-game", "cd /root; python3 snake.py", in: .debian)
                _ = await until(60) { Ports.shared.list.contains { $0.port == 8137 } }
                let at = URL(string: "http://localhost:8137/")!
                desk.open(.page(at))
                let game = id { $0.kind == .page(at) }
                await type("clear; uname -sm; grep PRETTY /etc/os-release; tail -n 17 sunflower.py; python3 sunflower.py\r", 6)

                if ProcessInfo.processInfo.arguments.contains("-laptop") {   // the program above, its trackpad below
                    say("upright: \(desk.area)")
                    await fold("112", "laptop")
                    lay([(sheet, full)]); await Pause.main(25); await shot("laptop-sheet")
                    lay([(notes, full)]); await Pause.main(25); await shot("laptop-notes")
                    lay([(code, full)]); await Pause.main(25); await shot("laptop-code")
                } else {
                    // flat: windows over one another
                    lay([(sheet, CGRect(x: 0.02, y: 0.03, width: 0.55, height: 0.94)), (code, CGRect(x: 0.47, y: 0.07, width: 0.50, height: 0.56)),
                         (game, CGRect(x: 0.60, y: 0.27, width: 0.36, height: 0.70))])
                    await Pause.main(40); await shot("flat")
                    // like a book: a window on each side of the fold (the older one on the left)
                    await fold("125", "book")
                    lay([(code, full), (game, full)]); await Pause.main(25); await shot("book-game")
                    lay([(sheet, full), (notes, full)]); await Pause.main(25); await shot("book-notes")
                    lay([(shell, full), (page, full)]); await Pause.main(12); await shot("book-shell")
                }
                UserDefaults.standard.removeObject(forKey: "fakefold")
            } else if phone {
                // Upright: windows over one another on the desktop, as they are used.
                lay([(sheet, CGRect(x: 0.02, y: 0.02, width: 0.93, height: 0.62)), (page, CGRect(x: 0.36, y: 0.55, width: 0.62, height: 0.42))])
                await Pause.main(12); await shot("sheet")
                lay([(code, CGRect(x: 0.02, y: 0.02, width: 0.93, height: 0.64)), (page, CGRect(x: 0.36, y: 0.55, width: 0.62, height: 0.42))])
                await Pause.main(12); await shot("code")
                await type("clear; uname -sm; grep PRETTY /etc/os-release; tail -n 17 sunflower.py; python3 sunflower.py\r", 6)
                lay([(shell, .null)]); await Pause.main(3); await shot("shell")

                // The video: four windows on the desktop, none put away (one that comes back is drawn anew).
                let all: [(UUID?, CGRect)] = [(sheet, CGRect(x: 0.02, y: 0.02, width: 0.90, height: 0.52)), (code, CGRect(x: 0.08, y: 0.12, width: 0.90, height: 0.56)),
                                              (page, CGRect(x: 0.34, y: 0.42, width: 0.64, height: 0.40)), (shell, CGRect(x: 0.02, y: 0.56, width: 0.84, height: 0.40))]
                lay(all); await type("clear\r", 14)
                await shot("video-start")
                await type("python3 sunflower.py\r", 2.5)
                await front(page, 1.5)
                await carry(page, to: CGRect(x: 0.18, y: 0.16, width: 0.64, height: 0.40), 1.2); await Pause.main(2)
                await front(code, 4)
                await front(sheet, 1.5)
                await carry(sheet, to: CGRect(x: 0.05, y: 0.05, width: 0.90, height: 0.52), 1.0); await Pause.main(3)
                await front(page, 0.6)
                await carry(page, to: CGRect(x: 0.32, y: 0.52, width: 0.64, height: 0.40), 1.2); await Pause.main(2.5)
                await shot("video-stop")

                // On its side: two windows beside each other.
                let half = CGRect(x: 0, y: 0, width: 0.5, height: 1)
                await open(app("writer"), "pocket-x 7013 'libreoffice-writer libreoffice-gtk3' /usr/bin/libreoffice --writer /root/sunflower-notes.odt")
                let notes = linux("writer")
                await turn(.landscapeRight)
                lay([(code, half), (page, half)]); await Pause.main(14); await shot("side-code")
                lay([(page, half), (notes, half)]); await Pause.main(20); await shot("side-notes")
                lay([(shell, half), (sheet, half)]); await Pause.main(14); await shot("side-sheet")
                await vscode(beside: notes, half, half)
                await shot("side-vscode")
            } else {
                let half = CGRect(x: 0, y: 0, width: 0.5, height: 1), other = CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
                await type("clear; uname -sm; grep PRETTY /etc/os-release; tail -n 17 sunflower.py; python3 sunflower.py\r", 6)
                // The desktop as it is used: four windows over one another.
                let all: [(UUID?, CGRect)] = [(code, CGRect(x: 0.40, y: 0.03, width: 0.56, height: 0.74)), (sheet, CGRect(x: 0.02, y: 0.05, width: 0.52, height: 0.70)),
                                              (shell, CGRect(x: 0.10, y: 0.50, width: 0.46, height: 0.46)), (page, CGRect(x: 0.60, y: 0.36, width: 0.37, height: 0.60))]
                lay(all); await Pause.main(25); await shot("desk")

                // The video: the windows are brought to the front and carried, never made another size.
                await type("clear\r", 3)
                await shot("video-start")
                await front(shell, 0.8)
                await type("python3 sunflower.py\r", 2.5)
                await front(page, 1)
                await carry(page, to: CGRect(x: 0.32, y: 0.18, width: 0.37, height: 0.60), 1.3); await Pause.main(2)
                await front(code, 3.5)
                await front(sheet, 1.2)
                await carry(sheet, to: CGRect(x: 0.05, y: 0.10, width: 0.52, height: 0.70), 1.1); await Pause.main(3)
                await front(page, 0.6)
                await carry(page, to: CGRect(x: 0.60, y: 0.34, width: 0.37, height: 0.60), 1.3); await Pause.main(2.5)
                await shot("video-stop")

                lay([(page, other), (code, half)]); await Pause.main(25); await shot("code")
                // VS Code on the right, a program on the left (last: its download is the longest)
                await vscode(beside: sheet, half, other)
                await shot("vscode")
            }
            await shot("done")
        }
    }
}
#endif
