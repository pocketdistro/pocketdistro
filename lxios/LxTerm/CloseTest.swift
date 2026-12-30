#if DEBUG
import SwiftUI
import WebKit

/// CI (launch argument -closetest): terminals closed while programs in them still print (build
/// 133 crashed there: the engine wrote to a Session that was gone). Documents/closetest.txt
/// says how far it got.
@MainActor enum CloseTest {
    private struct Gone { weak var session: Session? }

    static func run(_ d: Distro) {
        let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("closetest.txt")
        func say(_ s: String) { try? Data(s.utf8).write(to: file) }
        Task { @MainActor in
            var gone: [Gone] = []
            for round in 1...12 {
                say("round \(round)")
                var open = (0..<3).map { _ in Session(distro: d) }
                for s in open { s.start() }
                await Pause.main(1.2)
                let noise = "for i in 1 2 3; do (while :; do printf '\\033]0;x\\007%s\\n' aaaaaaaaaaaaaaaaaaaaaaaa; done) & done; wait\r"
                for s in open { s.sendKeys(Array(noise.utf8)) }
                await Pause.main(1.2)
                for s in open { s.close(); gone.append(Gone(session: s)) }
                open = []
                await Pause.main(0.3)
            }
            await Pause.main(2)
            say("done: \(gone.count) closed, \(gone.filter { $0.session == nil }.count) freed")
        }
    }
}

/// CI (launch arguments -desktop -keytest): two Linux apps got and opened at once, then the
/// keyboard opened and closed over Mousepad. Documents/keytest.txt says what the page measures;
/// it waits at each "look" for CI's screenshot.
@MainActor enum KeyTest {
    /// One in three of the Linux apps: got, opened, typed into, closed as a person closes it,
    /// opened again, the last one taken away. Part 0 also tries files, the editor and Jupyter's kind of page.
    private static func tour(_ what: String, _ store: Store, _ say: @escaping (String) -> Void, _ drawn: @MainActor ([Launcher], Int) async -> Void, _ step: (Launcher) -> String) async {
        let desk = Desktop.shared
        let part = Int(what)
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        var ticks = 0
        // Each way to go on, asked every second while its last one was answered: which ones stand still in a stall?
        var asked: [String: Date] = [:], told = Set<String>(), opening = Set<Int>(), steps = ""
        func back(_ n: String) {
            if let d = asked.removeValue(forKey: n), told.remove(n) != nil { say(String(format: "  LATE: %@ after %.0f s", n, Date().timeIntervalSince(d))) }
        }
        func probe(_ n: String, _ go: () -> Void) {
            if let d = asked[n] {
                if Date().timeIntervalSince(d) > 8, told.insert(n).inserted { say("  STUCK: \(n)") }
            } else { asked[n] = Date(); go() }
        }
        RunLoop.main.add(Timer(timeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated {
                ticks += 1
                if desk.opening != opening { opening = desk.opening; say("  \(Date()) opening now: \(opening.sorted())") }
                for w in desk.windows {                            // (each step of an opening, when it came)
                    guard let l = Desktop.linuxApp(w.kind), let p = l.port else { continue }
                    let m = desk.page(w), up = Ports.shared.list.map(\.port)
                    let s = "\(l.short): \((try? String(contentsOf: LinuxAppPage.step(p, Distro.debian.root), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "no step"), display \(up.contains(p - 1100)), page's server \(up.contains(p)), page \(m.web.isLoading ? "loading" : "still") \(Int(m.web.estimatedProgress * 100))% \(m.web.url == nil ? "nothing" : "there")"
                    if s != steps { steps = s; say("  \(Date()) \(s)") }
                }
                probe("run loop block") { RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { back("run loop block") } } }
                probe("main queue") { DispatchQueue.main.async { back("main queue") } }
                probe("main actor task") { Task { @MainActor in back("main actor task") } }
                probe("unsafe continuation") { Task { @MainActor in
                    await withUnsafeContinuation { (c: UnsafeContinuation<Void, Never>) in RunLoop.main.perform(inModes: [.common]) { c.resume() } }
                    back("unsafe continuation")
                } }
                for (n, q) in [("global queue, initiated", DispatchQoS.QoSClass.userInitiated), ("global queue, utility", .utility)] {
                    probe(n) { DispatchQueue.global(qos: q).async { RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { back(n) } } } }
                }
                for (n, q) in [("detached task, initiated", TaskPriority.userInitiated), ("detached task, utility", .utility)] {
                    probe(n) { Task.detached(priority: q) { RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { back(n) } } } }
                }
            }
        }, forMode: .common)
        Task { @MainActor in                                       // (CI looks at what holds the main thread when this stops)
            while !Task.isCancelled {
                do { try Data("\(Date())".utf8).write(to: docs.appendingPathComponent("beat.txt")) } catch { say("  LATE: beat.txt: \(error)") }
                let t0 = Date(); var fired = t0
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    RunLoop.main.add(Timer(timeInterval: 1, repeats: false) { _ in fired = Date(); c.resume() }, forMode: .common)
                }
                let a = fired.timeIntervalSince(t0), b = Date().timeIntervalSince(fired)
                if a + b > 4 { say(String(format: "  LATE: a 1 s timer fired after %.1f s, its task went on %.1f s later, a repeating timer fired %d times", a, b, ticks)) }
                ticks = 0
            }
        }
        let ack = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("shots.txt")
        var looks = 0
        @MainActor func look(_ name: String) async {               // (CI answers with how many pictures it has taken)
            looks += 1; say("look \(name)")
            for _ in 0..<40 { if (Int(((try? String(contentsOf: ack, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0) >= looks { return }; await Pause.main(0.5) }
        }
        func cpu() -> Double { var r = rusage(); getrusage(RUSAGE_SELF, &r); return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6 }
        @MainActor func why(_ l: Launcher) async {                 // (it did not open)
            await look("\(l.short)-failed")
            let c = cpu(); await Pause.main(3)
            say("  busy \(Int((cpu() - c) / 3 * 100))%")
            say("  " + Headless.plain(store.service(l.id)?.tail(1500) ?? "no terminal").replacingOccurrences(of: "\n", with: "\n  "))
            let n = (l.port ?? 7000) - 7000
            let ps = (try? await Headless.run("tail -5 /tmp/pocket-x-\(n).log; cd /proc; for p in [0-9]*; do echo \"$p $(cut -d' ' -f3-6,14 $p/stat) $(tr '\\0' ' ' < $p/cmdline | cut -c1-90)\"; done", root: nil, seconds: 40)) ?? "no answer"
            say("  " + ps.replacingOccurrences(of: "\n", with: "\n  "))
        }
        func window(_ l: Launcher) -> Desktop.Window? { desk.windows.first { Desktop.linuxApp($0.kind)?.id == l.id } }
        func check(_ ok: Bool, _ s: String) { say((ok ? "PASS " : "FAIL ") + s) }
        @MainActor func until(_ secs: Double, _ f: () -> Bool) async -> Double? {
            let t = Date()
            while Date().timeIntervalSince(t) < secs { if f() { return Date().timeIntervalSince(t) }; await Pause.main(0.3) }
            return nil
        }
        if what == "cut" {
            guard let s = store.sessions.first else { check(false, "a tab"); return }
            s.cut = .init(agent: "claude", folder: "/root"); s.showKeyboard()
            (s.view.inputAccessoryView as? KeyBar)?.setMicrophone(true)
            await Pause.main(3); await look("cut"); s.dictate(); await Pause.main(2); await look("dictation"); return
        }
        if what == "fold" {
            let l = Launcher.linuxApps.first { $0.short == "mousepad" }!
            desk.open(.files("/root"))
            desk.launch(l, store); await drawn([l], 300)
            say("  fold \(String(describing: desk.fold)), area \(desk.area)")
            guard let w = window(l) else { await why(l); return }
            await Pause.main(12); await look("1-front")
            let web = desk.page(w).web
            @MainActor func mouse(_ s: String) async -> Any? { try? await web.evaluateJavaScript("pocketMouse.\(s)") }
            func sum() async -> Double { (try? await web.evaluateJavaScript("(function(){var c=document.querySelector('#noVNC_container canvas'),d=c.getContext('2d').getImageData(0,0,Math.min(300,c.width),Math.min(300,c.height)).data,n=0;for(var i=0;i<d.length;i+=4)n+=d[i]+d[i+1]+d[i+2];return n;})()")) as? Double ?? 0 }
            let before = await sum()
            _ = await mouse("move(-5000,-5000)"); _ = await mouse("move(16,12)"); await Pause.main(1); _ = await mouse("click(0)"); await Pause.main(4)
            let after = await sum()
            say("  pointer at \(String(describing: await mouse("at()"))), picture \(before) then \(after)")
            check(abs(after - before) > 20000, "a click with the trackpad opens the menu")
            await look("2-menu")
            _ = await mouse("click(0)"); await Pause.main(1)
            if let f = desk.windows.last(where: { $0.id != w.id && !$0.minimized }) { desk.focus(f.id, keyboard: false) }
            await Pause.main(4); await look("3-files-front")
            desk.focus(w.id, keyboard: false); desk.keyboard(w).toggle(); await Pause.main(4); await look("4-keyboard")
            check((await mouse("at()") as? [Double])?.first.map { $0 < 40 } == true, "the pointer stays at the edge"); return
        }
        if what == "user" { await user(store, say, look, check, until, why); return }
        if part == 0 {
            let fm = FileManager.default, r = Distro.debian.root
            check(LinuxPath.host("/root/Files").path == SharedFiles.shared.root.path, "/root/Files is the shared folder")
            check(LinuxPath.host("/bin/sh").path.hasPrefix(r.path + "/usr/bin/"), "links are followed: \(LinuxPath.host("/bin/sh").path.suffix(20))")
            let f = r.appendingPathComponent("root/a b'c.sh")
            try? Data("#!/bin/sh\necho one\n".utf8).write(to: f); try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.path)
            desk.open(.editor("/root/a b'c.sh"))
            if let w = desk.windows.last {
                let e = desk.file(w, "/root/a b'c.sh")
                e.text += "echo two\n"
                check(e.unsaved, "the editor knows it is not saved")
                desk.close(w.id); check(desk.asking == w.id && desk.windows.contains { $0.id == w.id }, "closing it asks")
                await look("0-asks"); desk.asking = nil
                check(e.save() && ((try? fm.attributesOfItem(atPath: f.path))?[.posixPermissions] as? Int) == 0o755, "saved, still a program")
                desk.close(w.id); check(!desk.windows.contains { $0.id == w.id }, "closed once saved")
            }
            desk.open(.files("/root")); await look("0-files"); if let w = desk.front { desk.close(w.id) }
            let n = store.sessions.count
            store.startService("filebrowser", "python3 -m http.server 8090 || sleep 1", in: .debian)
            if let l = Launcher.known.first(where: { $0.id == "filebrowser" }) {
                desk.launch(l, store); await look("0-starting")
                let up = await until(60) { Ports.shared.list.contains { $0.port == 8090 } }
                check(up != nil && store.sessions.count == n, "a server with a page is up and is not a tab")
                await Pause.main(3); await look("0-page")
                for w in desk.windows where Desktop.webProgram(w.kind) != nil { desk.close(w.id) }
                store.endService("filebrowser")
                check(await until(15) { !Ports.shared.list.contains { $0.port == 8090 } } != nil, "and stops")
            }
            NotificationCenter.default.post(name: .lxTour, object: "programs"); await Pause.main(3)
            await look("0-programs"); NotificationCenter.default.post(name: .lxCloseSheets, object: nil)
        }
        let mine = part.map { n in Launcher.linuxApps.enumerated().filter { $0.offset % 3 == n }.map(\.element) } ?? what.split(separator: ",").compactMap { s in Launcher.linuxApps.first { $0.short == s } }
        for l in mine {
            desk.launch(l, store); desk.launch(l, store)           // (two taps: one start)
            await drawn([l], 300)
            guard let w = window(l), !desk.opening.contains(l.port ?? 0) else {
                await why(l)
                for w in desk.windows { desk.close(w.id, force: true) }
                continue
            }
            check(store.services.filter { $0.service == l.id }.count == 1, "\(l.name): two taps, one start")
            await Pause.main(4); await look("\(l.short)-1")
            let k = desk.keyboard(w)
            k.toggle(); await Pause.main(2); k.insertText("12"); await Pause.main(3)
            await look("\(l.short)-2-keyboard")
            for _ in 0..<3 { k.toggle(); await Pause.main(0.9); k.toggle(); await Pause.main(0.9) }
            // (the page drawn again in every moment of the keyboard's going: it must not take the short size)
            for i in 1...40 { Pause.after(Double(i) * 0.05) { Ports.shared.objectWillChange.send() } }
            k.toggle(); await Pause.main(9)
            let js = "(function(){var c=document.querySelector('#noVNC_container canvas'),b=document.getElementById('noVNC_container').getBoundingClientRect();return Math.abs(c.width-b.width)<3&&Math.abs(c.height-b.height)<3&&scrollY===0})()"
            check((try? await desk.page(w).web.evaluateJavaScript(js)) as? Bool == true, "\(l.name): fills its window after the keyboard")
            let low = "(function(){var c=document.querySelector('#noVNC_container canvas'),t=document.createElement('canvas');t.width=20;t.height=1;var x=t.getContext('2d');x.drawImage(c,0,c.height*0.9,c.width,4,0,0,20,1);var d=x.getImageData(0,0,20,1).data,n=0;for(var i=0;i<80;i+=4)if(d[i]+d[i+1]+d[i+2]>60)n++;return n>8})()"
            let t = Date(); var full = false; say("  \(Date())")
            while !full, Date().timeIntervalSince(t) < 20 { full = (try? await desk.page(w).web.evaluateJavaScript(low)) as? Bool == true; await Pause.main(0.4) }
            say("  \(l.name) is as tall as its window again \(full ? "after \(Int(Date().timeIntervalSince(t)) + 4) s" : "NOT")")
            await look("\(l.short)-3-after")
            desk.close(w.id)
            if let s = await until(12, { window(l) == nil }) { say("PASS \(l.name): closed by itself after \(Int(s)) s") }
            else { say("ASKS \(l.name): still open after 12 s"); await look("\(l.short)-4-asks"); desk.close(w.id, force: true) }
            check(await until(10) { !Ports.shared.list.contains { $0.port == l.port } } != nil && store.service(l.id) == nil, "\(l.name): nothing of it runs any more, \(Diagnostics.footprintMB()) MB")
            let c = cpu(); await Pause.main(2); say("  busy after closing: \(Int((cpu() - c) / 2 * 100))%")
            desk.launch(l, store); await drawn([l], 240)           // (again)
            if desk.opening.contains(l.port ?? 0) { await why(l) }
            for w in desk.windows where Desktop.linuxApp(w.kind) != nil { desk.close(w.id, force: true) }
            _ = await until(10) { !Ports.shared.list.contains { $0.port == l.port } }
        }
        if what.contains("mousepad") {                             // (damaged as builds up to 135 could leave it: found, got again)
            let r = Distro.debian.root, fm = FileManager.default, info = r.appendingPathComponent("var/lib/dpkg/info")
            let ours = Set(LinuxAppStore.shared.manifest?.apps["mousepad"]?.packages ?? [])
            check(LinuxAppStore.damaged(r, ours).isEmpty, "nothing is damaged after an install: \(LinuxAppStore.damaged(r, ours).sorted().prefix(5))")
            let bin = r.appendingPathComponent("usr/bin/mousepad"), list = info.appendingPathComponent("mousepad.list"), was = try? Data(contentsOf: bin)
            try? Data("x".utf8).write(to: bin); try? Data("/usr/bin/mouse".utf8).write(to: list)
            check(LinuxAppStore.damaged(r, ours) == ["mousepad"], "a damaged program is found")
            UserDefaults.standard.set(false, forKey: "linuxAppsChecked")
            LinuxAppStore.shared.checkOnce()
            let s = await until(300) { UserDefaults.standard.bool(forKey: "linuxAppsChecked") }
            check(s != nil && was != nil && fm.contents(atPath: bin.path) == was && LinuxAppStore.damaged(r, ours).isEmpty, "and got again in \(Int(s ?? -1)) s")
        }
        if part != nil, let l = mine.last {
            let others = mine.dropLast().filter(\.linuxAppInstalled)
            l.remove(store)
            let s = await until(60) { !l.linuxAppInstalled && LinuxAppStore.shared.removing.isEmpty }
            check(s != nil && others.allSatisfy(\.linuxAppInstalled), "\(l.name) taken away in \(Int(s ?? -1)) s, the others stay")
            if let o = others.first {
                desk.launch(o, store); await drawn([o], 120)
                check(step(o) == "starting", "\(o.name) still opens, nothing missing")
                if let w = window(o) { desk.close(w.id, force: true) }
            }
            let audit = (try? await Headless.run("dpkg --audit | head -20; apt-get check 2>&1 | tail -3", root: nil, seconds: 100)) ?? "no answer"
            check(!audit.contains("E:") && !audit.contains("Unmet"), "apt finds nothing wrong: \(audit.suffix(300))")
            desk.launch(l, store); await drawn([l], 300)
        }
    }

    /// Programs the app does not know: started in a tab, and installed by the person (LinuxPrograms).
    @MainActor private static func user(_ store: Store, _ say: (String) -> Void, _ look: (String) async -> Void, _ check: (Bool, String) -> Void,
                                        _ until: (Double, () -> Bool) async -> Double?, _ why: (Launcher) async -> Void) async {
        let desk = Desktop.shared, mine = LinuxPrograms.shared, root = Distro.debian.root
        func type(_ s: String) { store.newSession(.debian); if let t = store.current { desk.open(.shell(t.id)); t.typeWhenStarted(s + "\r") } }
        func shown(_ l: Launcher?) async -> Bool {
            guard let l, let w = desk.windows.first(where: { Desktop.linuxApp($0.kind)?.id == l.id }) else { return false }
            for _ in 0..<60 { if (try? await desk.page(w).web.evaluateJavaScript("!!(window.pocketDrawn&&pocketDrawn(1))")) as? Bool == true { return true }; await Pause.main(0.5) }
            return false
        }
        func end(_ l: Launcher) async {
            if let w = desk.windows.first(where: { Desktop.linuxApp($0.kind)?.id == l.id }) { desk.close(w.id) }
            let s = await until(30) { store.service(l.id) == nil && !desk.windows.contains { Desktop.linuxApp($0.kind)?.id == l.id } && !Ports.shared.list.contains { $0.port == l.port } }
            check(s != nil, "\(l.name): closed, nothing of it runs any more, after \(Int(s ?? -1)) s")
            if s == nil { await why(l); for w in desk.windows where Desktop.linuxApp(w.kind) != nil { desk.close(w.id, force: true) } }
        }
        // in a tab, the parts for windows not there yet
        type("xmessage -buttons Fine:0 'Hello from a tab'; echo back-$?")
        if !LinuxAppStore.shared.hasBase {                         // (xmessage comes with those parts: something else asks for the display first)
            type("python3 -c \"import socket; s=socket.socket(socket.AF_UNIX); s.connect('/tmp/.X11-unix/X'+__import__('os').environ['DISPLAY'][1:]); print('conn'+'ected')\"")
            check(await until(60) { mine.note?.kind == .parts } != nil, "a program that wants a window: the parts are offered"); await look("user-1-parts")
            let waits = store.current
            mine.getParts(); await Pause.main(6); await look("user-2-getting")
            let s = await until(400) { LinuxAppStore.shared.hasBase }
            check(s != nil, "the parts are there after \(Int(s ?? -1)) s")
            check(await until(60) { waits?.tail(2000).contains("connected") == true } != nil, "and the program that waited goes on")
            let n = await until(120) { mine.tabs.isEmpty }
            check(n != nil, "a display nobody uses ends after \(Int(n ?? -1)) s, no window came: \(!desk.windows.contains { Desktop.linuxApp($0.kind) != nil })")
        }
        type("xmessage -buttons Fine:0 'Hello from a tab'; echo back-$?")
        let tab = store.current, s1 = await until(90) { mine.tabs.values.contains { l in desk.windows.contains { Desktop.linuxApp($0.kind)?.id == l.id } } }
        check(s1 != nil, "xmessage from a tab: a window after \(Int(s1 ?? -1)) s")
        if let l = mine.tabs.values.first {
            check(l.name == "xmessage", "it has the program's name: \(l.name)")
            check(await shown(l), "and shows it"); await Pause.main(3); await look("user-3-xmessage"); await end(l)
            check(await until(10) { tab?.tail(2000).range(of: "back-[0-9]", options: .regularExpression) != nil } != nil, "the tab has its prompt again")
        }
        type("xev | grep --line-buffered -o 'keysym.*, [A-Z][a-z]*'")
        let keys = store.current, s2 = await until(90) { mine.tabs.values.contains { l in desk.windows.contains { Desktop.linuxApp($0.kind)?.id == l.id } } }
        check(s2 != nil, "the next one after \(Int(s2 ?? -1)) s")
        if let l = mine.tabs.values.first, let w = desk.windows.first(where: { Desktop.linuxApp($0.kind)?.id == l.id }) {
            _ = await shown(l); desk.togglePad(w); await Pause.main(3); await look("user-4-pad")
            for (k, d) in [("ArrowUp", true), ("ArrowLeft", true), ("ArrowUp", false), ("ArrowLeft", false)] {
                _ = try? await desk.page(w).web.evaluateJavaScript("pocketHold('\(k)','\(k)',\(d));0"); await Pause.main(0.5)
            }
            check(await until(10) { let t = keys?.tail(3000) ?? ""; return t.contains(", Up") && t.contains(", Left") } != nil, "arrow keys arrive")
            await end(l)
        }
        // installed by the person: an icon, a window
        let entry = "[Desktop Entry]\nType=Application\nName=Font Chooser\nName[tr]=Yazı Tipi Seçici\nExec=xfontsel %U\nCategories=Utility;\n[Desktop Action x]\nExec=false\n"
        try? FileManager.default.createDirectory(at: root.appendingPathComponent("usr/share/applications"), withIntermediateDirectories: true)
        try? Data(entry.utf8).write(to: root.appendingPathComponent("usr/share/applications/xfontsel.desktop"))
        let s3 = await until(20) { mine.installed.contains { $0.id == "x-u-xfontsel" } }
        check(s3 != nil, "an installed program is on the Desktop after \(Int(s3 ?? -1)) s: \(mine.installed.map(\.name))")
        if let l = mine.installed.first(where: { $0.id == "x-u-xfontsel" }) {
            for w in desk.windows { desk.minimize(w.id) }; await Pause.main(2); await look("user-5-icon")
            desk.launch(l, store); await Pause.main(2); await look("user-6-opening")
            check(await shown(l), "\(l.name) opens"); await Pause.main(3); await look("user-7-open")
            for c in ["light", "dark"] {
                UserDefaults.standard.set(c, forKey: Appearance.key); Appearance.changed(); await Pause.main(4); await look("user-8-\(c)")
                check(((UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow?.rootViewController?.traitCollection.userInterfaceStyle == .light) == (c == "light"), "the app is \(c)")
                check((try? String(contentsOf: root.appendingPathComponent("var/lib/pocketdistro/appearance"), encoding: .utf8)) == c + "\n", "Linux knows: \(c)")
            }
            await end(l)
        }
        UserDefaults.standard.set("light", forKey: Appearance.key); Appearance.changed()
        for w in desk.windows { desk.minimize(w.id) }; await Pause.main(2); await look("user-9-light-desk")
        check(store.sessions.allSatisfy { ($0.view.nativeBackgroundColor.cgColor.components?.first ?? 0) > 0.9 }, "terminals are light")
        if let w = desk.windows.first { desk.windows[0].minimized = false; desk.focus(w.id); await Pause.main(2); await look("user-9-light-shell") }
        UserDefaults.standard.set("dark", forKey: Appearance.key); Appearance.changed()
    }

    static func run(_ store: Store) {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let file = docs.appendingPathComponent("keytest.txt")
        var text = ""
        func say(_ s: String) { text += s + "\n"; try? Data(text.utf8).write(to: file) }
        let desk = Desktop.shared
        func app(_ id: String) -> Launcher { Launcher.linuxApps.first { $0.id == "x-" + id }! }
        func window(_ l: Launcher) -> Desktop.Window? { desk.windows.first { if case .page(let u) = $0.kind { return u.port == l.port }; return false } }
        func step(_ l: Launcher) -> String {
            guard let p = l.port else { return "?" }
            let r = Distro.debian.root
            return ((try? String(contentsOf: LinuxAppPage.step(p, r), encoding: .utf8)) ?? "none").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        @MainActor func drawn(_ ls: [Launcher], _ secs: Int) async {
            let t = Date()
            for l in ls {
                while Date().timeIntervalSince(t) < Double(secs) {
                    if let w = window(l), let p = l.port, !desk.opening.contains(p) { _ = w; break }
                    await Pause.main(0.5)
                }
                let ok = window(l) != nil && !desk.opening.contains(l.port ?? 0)
                say("\(ok ? "PASS" : "FAIL") \(l.name) \(ok ? "drawn" : "not drawn") after \(Int(Date().timeIntervalSince(t))) s, step \(step(l)), \(Diagnostics.footprintMB()) MB")
            }
        }
        Task { @MainActor in
            await Pause.main(4)
            if ProcessInfo.processInfo.arguments.contains("-two") {
                desk.launch(app("qalculate"), store); desk.launch(app("pcmanfm"), store)
                await drawn([app("qalculate"), app("pcmanfm")], 200)
                say("look two"); await Pause.main(5)
                say("done"); return
            }
            if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-tour"), i + 1 < ProcessInfo.processInfo.arguments.count {
                let part = ProcessInfo.processInfo.arguments[i + 1]
                await tour(part, store, say, drawn, step)
                say("done"); return
            }
            let d = app("mousepad")
            desk.launch(d, store)
            await drawn([d], 150)
            guard let w = window(d) else { say("done"); return }
            let web = desk.page(w).web
            @MainActor func measure(_ tag: String) async {
                let js = "(function(){var c=document.querySelector('#noVNC_container canvas'),b=document.getElementById('noVNC_container').getBoundingClientRect(),r=c.getBoundingClientRect();return 'canvas '+c.width+'x'+c.height+' at '+r.left+','+r.top+' shown '+r.width+'x'+r.height+' container '+b.width+'x'+b.height+' inner '+innerWidth+'x'+innerHeight+' scroll '+scrollX+','+scrollY;})()"
                let m = (try? await web.evaluateJavaScript(js)) as? String ?? "no answer"
                let v = web.scrollView
                say("\(tag): \(m) view \(v.bounds.size) offset \(v.contentOffset) inset \(v.adjustedContentInset)")
                say("look \(tag)"); await Pause.main(4)
            }
            await measure("0-open")
            let k = desk.keyboard(w)
            for i in 1...4 { k.toggle(); await Pause.main(5); await measure("\(i)-\(i % 2 == 1 ? "keyboard" : "closed")") }
            for _ in 1...4 { k.toggle(); await Pause.main(0.7) }
            await Pause.main(5); await measure("5-quick")
            say("done")
        }
    }
}
#endif
