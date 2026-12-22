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
                try? await Task.sleep(for: .milliseconds(1200))
                let noise = "for i in 1 2 3; do (while :; do printf '\\033]0;x\\007%s\\n' aaaaaaaaaaaaaaaaaaaaaaaa; done) & done; wait\r"
                for s in open { s.sendKeys(Array(noise.utf8)) }
                try? await Task.sleep(for: .milliseconds(1200))
                for s in open { s.close(); gone.append(Gone(session: s)) }
                open = []
                try? await Task.sleep(for: .milliseconds(300))
            }
            try? await Task.sleep(for: .seconds(2))
            say("done: \(gone.count) closed, \(gone.filter { $0.session == nil }.count) freed")
        }
    }
}

/// CI (launch arguments -desktop -keytest): two Linux apps got and opened at once, then the
/// keyboard opened and closed over Dillo. Documents/keytest.txt says what the page measures;
/// it waits at each "look" for CI's screenshot.
@MainActor enum KeyTest {
    static func run(_ store: Store) {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let file = docs.appendingPathComponent("keytest.txt")
        var text = ""
        func say(_ s: String) { text += s + "\n"; try? Data(text.utf8).write(to: file) }
        let desk = Desktop.shared
        func app(_ id: String) -> Launcher { Launcher.linuxApps.first { $0.id == "x-" + id }! }
        func window(_ l: Launcher) -> Desktop.Window? { desk.windows.first { if case .page(let u) = $0.kind { return u.port == l.port }; return false } }
        func step(_ l: Launcher) -> String {
            guard let r = Distro.preferred?.root, let p = l.port else { return "?" }
            return ((try? String(contentsOf: LinuxAppPage.step(p, r), encoding: .utf8)) ?? "none").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func drawn(_ ls: [Launcher], _ secs: Int) async {
            let t = Date()
            for l in ls {
                while Date().timeIntervalSince(t) < Double(secs) {
                    if let w = window(l), let p = l.port, !desk.opening.contains(p) { _ = w; break }
                    try? await Task.sleep(for: .milliseconds(500))
                }
                let ok = window(l) != nil && !desk.opening.contains(l.port ?? 0)
                say("\(ok ? "PASS" : "FAIL") \(l.name) \(ok ? "drawn" : "not drawn") after \(Int(Date().timeIntervalSince(t))) s, step \(step(l)), \(Diagnostics.footprintMB()) MB")
            }
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            if ProcessInfo.processInfo.arguments.contains("-two") {
                desk.launch(app("qalculate"), store); desk.launch(app("pcmanfm"), store)
                await drawn([app("qalculate"), app("pcmanfm")], 200)
                say("look two"); try? await Task.sleep(for: .seconds(5))
                say("done"); return
            }
            let d = app("dillo")
            desk.launch(d, store)
            await drawn([d], 150)
            guard let w = window(d) else { say("done"); return }
            let web = desk.page(w).web
            func measure(_ tag: String) async {
                let js = "(function(){var c=document.querySelector('#noVNC_container canvas'),b=document.getElementById('noVNC_container').getBoundingClientRect(),r=c.getBoundingClientRect();return 'canvas '+c.width+'x'+c.height+' at '+r.left+','+r.top+' shown '+r.width+'x'+r.height+' container '+b.width+'x'+b.height+' inner '+innerWidth+'x'+innerHeight+' scroll '+scrollX+','+scrollY;})()"
                let m = (try? await web.evaluateJavaScript(js)) as? String ?? "no answer"
                let v = web.scrollView
                say("\(tag): \(m) view \(v.bounds.size) offset \(v.contentOffset) inset \(v.adjustedContentInset)")
                say("look \(tag)"); try? await Task.sleep(for: .seconds(4))
            }
            await measure("0-open")
            let k = desk.keyboard(w)
            for i in 1...4 { k.toggle(); try? await Task.sleep(for: .seconds(5)); await measure("\(i)-\(i % 2 == 1 ? "keyboard" : "closed")") }
            for _ in 1...4 { k.toggle(); try? await Task.sleep(for: .milliseconds(700)) }
            try? await Task.sleep(for: .seconds(5)); await measure("5-quick")
            say("done")
        }
    }
}
#endif
