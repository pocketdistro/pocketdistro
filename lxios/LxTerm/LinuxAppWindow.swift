import SwiftUI
import UIKit
import WebKit

/// A Linux app's window: its display (noVNC's page) and nothing else. It opens at once and says
/// that the program is starting until the program has drawn something; a program wider than
/// the window is shown smaller, whole; the keyboard comes with the title bar's button.
struct LinuxAppPage: View {
    @ObservedObject var model: BrowserModel
    let app: Launcher?
    let keyboard: LinuxKeyboard
    var opened: () -> Void = {}
    var again: (Launcher) -> Void = { _ in }
    var closing: Date? = nil                                       // (asked to close, then)
    var closeNow: () -> Void = {}
    var stay: () -> Void = {}
    var pad = false                                                // (arrow keys on the window)
    @State private var drawn = false
    @State private var step = ""                                  // (pocket-x: installing, starting, failed, ended)
    @State private var tries = 0
    @State private var late = false
    @State private var began = Date()
    @State private var settling = 0
    @State private var watcher: Timer?
    @EnvironmentObject private var store: Store
    @ObservedObject private var ports = Ports.shared
    @AppStorage("linuxKeyboardHint") private var hintShown = false

    var body: some View {
        GeometryReader { g in
            // The keyboard covers the lower part of the program and the program moves up as far as
            // the last tap needs (its display keeps its size: a new one at each keyboard made
            // the program draw itself again, black for seconds, and some never grew back).
            let up = full.width == g.size.width && full.height > g.size.height && (keyboard.isFirstResponder || typing)
            let size = up ? full : g.size
            DesktopWeb(model: model, retry: { app.map { a in Store.shared?.serving(a.id) == true || Ports.shared.list.contains { $0.port == a.port } } ?? true })
                .frame(width: size.width, height: size.height)
                .offset(y: up ? -shift(g.size.height) : 0)
                .frame(width: g.size.width, height: g.size.height, alignment: .top)
                .clipped()
                .animation(.easeOut(duration: 0.2), value: tapped)
                .onAppear { hold(); full = g.size; room = g.size; fit(g.size) }
                .onChange(of: g.size) { _, s in
                    room = s
                    if keyboard.isFirstResponder || typing, s.width == full.width, s.height < full.height { typing = true; return }
                    let back = typing
                    typing = false
                    if s != full || back { full = s; fit(s) }
                }
                // The keyboard says that it is gone before the window has its height back: until
                // then the display keeps its size (it got a short one for a moment, and stayed so).
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
                    Pause.after(0.6) {
                        guard typing, !keyboard.isFirstResponder else { return }
                        typing = false; full = room; fit(room)     // (made smaller while the keyboard was there)
                    }
                }
                .onChange(of: model.loading) { _, l in if !l { fit(full) } }
                .task(id: up) {
                    while up && !Task.isCancelled {
                        if let y = (try? await model.web.evaluateJavaScript("window.pocketTap||0")) as? Double, y != tapped { tapped = y }
                        await Pause.main(0.4)
                    }
                }
        }
        .overlay { if !drawn { starting } }
        .overlay(alignment: .topTrailing) {
            if drawn && !hintShown {
                Label("Tap the keyboard button above to type.", systemImage: "arrow.up")
                    .font(.footnote).foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .modifier(PocketGlass(shape: Capsule(), tint: .green.opacity(0.55), fallback: AnyShapeStyle(Color.green.opacity(0.85))))
                    .padding(8)
                    .onTapGesture { hintShown = true }
                    .task { await Pause.main(10); hintShown = true }
            }
        }
        .overlay(alignment: .bottom) { if pad && drawn { KeyPad(web: model.web).padding(10) } }
        .overlay(alignment: .bottom) { if closing != nil && slow { ending } }
        .task(id: closing) {                                       // (most end at once: said only when one takes longer)
            slow = false
            guard closing != nil else { return }
            await Pause.main(2); if Task.isCancelled { return }
            withAnimation { slow = true }
            await Pause.main(25); if !Task.isCancelled { stay() }
        }
        .onAppear(perform: watch)
        .onChange(of: tries) { watch() }
        .onDisappear { watcher?.invalidate() }
        .task(id: tries) {
            guard let app, app.byUser || app.ofTab else { return }
            while !Task.isCancelled {
                if let w = asked(), w != wants { wants = w; fit(full) }
                await Pause.main(1.5)
            }
        }
    }

    @State private var wants: CGSize?

    @State private var slow = false
    @State private var full = CGSize.zero                          // (the window without the keyboard)
    @State private var room = CGSize.zero                          // (the window as it is now)
    @State private var typing = false                              // (the keyboard takes, or still took, a part of it)
    @State private var tapped = 0.0                                // (where, 0 top … 1 bottom)

    /// So far up that the last tap is in the middle of what the keyboard leaves.
    private func shift(_ visible: CGFloat) -> CGFloat {
        min(max(0, full.height * tapped - visible * 0.5), full.height - visible)
    }

    /// Asked to close and still there: it saves, or asks about unsaved work.
    private var ending: some View {
        HStack(spacing: 10) {
            Text("Closing…").font(.footnote)
            Button("Close Now", action: closeNow).font(.footnote.weight(.semibold)).buttonStyle(.bordered).controlSize(.small)
            Button(action: stay) { Image(systemName: "xmark").font(.caption.weight(.bold)).frame(width: 36, height: 36) }.accessibilityLabel(Text("Dismiss"))
        }
        .foregroundStyle(.primary).padding(.leading, 16)
        .modifier(PocketGlass(shape: Capsule(), fallback: AnyShapeStyle(.regularMaterial)))
        .padding(10)
    }

    /// Asks the program in front to close, as Alt-F4 does on a computer (JWM: pocket-x's jwmrc).
    static func quit(_ web: WKWebView) { Task { await alt(web, 0xffc1, "F4") } }

    /// A key with Alt held, for JWM.
    @MainActor private static func alt(_ web: WKWebView, _ sym: Int, _ code: String) async {
        let js = """
        const m = await import('/app/ui.js'), r = m.default.rfb;
        if (!r) return false;
        for (const [k, c, d] of [[0xffe9, 'AltLeft', true], [\(sym), '\(code)', true], [\(sym), '\(code)', false], [0xffe9, 'AltLeft', false]]) r.sendKey(k, c, d);
        return true;
        """
        let r = try? await web.callAsyncJavaScript(js, arguments: [:], in: nil, contentWorld: .page)
        if r as? Bool != true { Diagnostics.note("Alt-\(code) did not reach a Linux app") }
    }

    private var starting: some View {
        VStack(spacing: 14) {
            Image(systemName: app?.symbol ?? "macwindow").font(.system(size: 44, weight: .light)).foregroundStyle(.tint)
            if stopped { failed } else { going }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.shade(0.08))
    }

    private var stopped: Bool { step == "failed" || step == "ended" }

    /// What pocket-x says about its start (Distros.swift).
    static func step(_ port: Int, _ root: URL) -> URL { root.appendingPathComponent("tmp/pocket-x-\(port - 7000).step") }
    static func size(_ port: Int, _ root: URL) -> URL { root.appendingPathComponent("tmp/pocket-x-\(port - 7000).size") }
    /// The smallest its main window can be, as pocket-x-screen reads it (programs the app does not know).
    private func asked() -> CGSize? {
        guard let app, app.byUser || app.ofTab, let p = app.port,
              let t = try? String(contentsOf: Distro.debian.root.appendingPathComponent("tmp/pocket-x-\(p - 7000).window"), encoding: .utf8) else { return nil }
        let n = t.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "x").compactMap { Int($0) }
        return n.count == 2 && n[0] < 4000 && n[1] < 4000 ? CGSize(width: n[0], height: n[1]) : nil
    }

    @ViewBuilder private var failed: some View {
        Text("\(app?.name ?? "Linux") did not open.").font(.headline)
        if let w = lastWords {
            Text(verbatim: w).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                .lineLimit(8).frame(maxWidth: 520, alignment: .leading)
        }
        if let app {
            if !app.ofTab { Button("Open again") { step = ""; late = false; again(app); tries += 1 }
                .buttonStyle(.borderedProminent).foregroundStyle(Color.onAccent) }
            if !app.byUser, !app.ofTab { ReportButton(error: String(localized: "\(app.name) did not open.")).font(.footnote) }
        }
        terminal
    }

    /// The last lines it printed: they say why it did not open.
    private var lastWords: String? {
        guard let app, let s = store.service(app.id) else { return nil }
        let l = Headless.plain(s.tail(2000)).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.contains(" is on display :") }.suffix(4)
        return l.isEmpty ? nil : l.joined(separator: "\n")
    }

    /// What it prints (its first lines say why it did not open).
    @ViewBuilder private var terminal: some View {
        if let app, store.service(app.id) != nil { Button("Show the Terminal") { Desktop.shared.showTerminal(app.id) }.font(.footnote) }
    }

    @ViewBuilder private var going: some View {
            Text("Opening \(app?.name ?? "Linux")…").font(.headline)
            if step == "installing" { ProgressView() }             // (apt: it does not say how far it is)
            else { OpeningBar(id: app?.id, began: began, known: known) }
            Text(step == "installing" ? "Installing the parts it needs. This can take several minutes." : late ? "Still starting." : "It appears here by itself. The first start can take a minute.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if app?.byUser == true {
                Text("You installed this one yourself. Not every Linux program works here.").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            if late || step == "installing" || app?.byUser == true { terminal }
    }

    /// What is known to be done: its display is there, its page answers.
    private func known() -> Double {
        guard let p = app?.port else { return 0 }
        if ports.list.contains(where: { $0.port == p }) { return 0.25 }
        return ports.list.contains(where: { $0.port == p - 1100 }) ? 0.12 : 0   // (its display: 5900 + n, the page 7000 + n)
    }

    /// The display is at least as large as the program needs (JWM cannot fit a window whose
    /// smallest width is larger than its display: it stayed small, with black around it).
    private func fit(_ size: CGSize) {
        guard size.width > 50, size.height > 50 else { return }
        var need = app?.smallest ?? CGSize(width: 390, height: 300)
        if let w = wants { need = CGSize(width: max(need.width, w.width), height: max(need.height, w.height)) }
        let s = max(wants == nil ? 0.5 : 0.25, min(1, size.width / (need.width + 6), size.height / (need.height + 6)))   // (6: rounding; JWM leaves a window small that is one pixel wider than its display)
        if let p = app?.port {                                     // (pocket-x starts the display with this size: none to change while the program starts)
            try? Data("\(Int(size.width / s))x\(Int(size.height / s))".utf8).write(to: Self.size(p, Distro.debian.root))
        }
        model.web.evaluateJavaScript("window.pocketScale&&pocketScale(\(s))", completionHandler: nil)
        settling += 1
        let mine = settling
        for wait in [0.4, 1.6, 4, 8, 13] {                         // (the keyboard's animation, then the program's own drawing)
            Pause.after(wait) {
                guard settling == mine, Self.holds else { return }
                let v = model.web.scrollView
                if v.contentInset != .zero { v.contentInset = .zero }
                if v.contentOffset != .zero { v.contentOffset = .zero }
                model.web.evaluateJavaScript("window.pocketFit&&pocketFit();0", completionHandler: nil)
            }
        }
    }

    /// The display fills the window and nothing in it scrolls: when the keyboard comes, the
    /// window gets smaller, and WebKit must not also move the page out of the keyboard's way
    /// (it did, and did not always move it back).
    private func hold() {
        guard Self.holds else { return }
        let w = model.web
        for n in [UIResponder.keyboardWillShowNotification, UIResponder.keyboardDidShowNotification, UIResponder.keyboardWillHideNotification,
                  UIResponder.keyboardDidHideNotification, UIResponder.keyboardWillChangeFrameNotification, UIResponder.keyboardDidChangeFrameNotification] {
            NotificationCenter.default.removeObserver(w, name: n, object: nil)
        }
        w.scrollView.contentInsetAdjustmentBehavior = .never
        w.scrollView.isScrollEnabled = false
        w.scrollView.showsVerticalScrollIndicator = false
        w.scrollView.showsHorizontalScrollIndicator = false
        w.allowsBackForwardNavigationGestures = false              // (a drag from the edge is the program's)
    }

    #if DEBUG
    static let holds = !ProcessInfo.processInfo.arguments.contains("-nohold")   // (CI: how it was before)
    #else
    static let holds = true
    #endif

    /// Seconds a small picture must stay to be a window (GIMP and Writer show a splash for long).
    private var splash: Int { ["x-gimp", "x-writer"].contains(app?.id) ? 60 : 8 }

    /// Until something other than the empty (black) display is there. A plain timer and
    /// WebKit's own answer, no Swift task: on a busy device a task went on minutes late, and
    /// "Opening…" stayed over a program that was there (CI, 2026-12-22).
    private func watch() {
        watcher?.invalidate()
        guard !drawn else { return }
        began = Date()
        let cold = !ports.list.contains { $0.port == app?.port }   // (not one that runs already: that takes no time)
        let start = began
        look(start, cold)
        let t = Timer(timeInterval: 0.7, repeats: true) { t in
            MainActor.assumeIsolated { if drawn || stopped { t.invalidate() } else { look(start, cold) } }
        }
        RunLoop.main.add(t, forMode: .common)
        watcher = t
    }

    private func look(_ start: Date, _ cold: Bool) {
        model.web.evaluateJavaScript("!!(window.pocketDrawn&&pocketDrawn(\(splash)))") { r, _ in
            guard r as? Bool == true, !drawn, began == start else { return }
            watcher?.invalidate()
            if cold, app?.ofTab != true { OpeningTimes.learn(app?.id, Date().timeIntervalSince(start)) }
            withAnimation { drawn = true }
            opened()
        }
        if let p = app?.port {
            let now = ((try? String(contentsOf: Self.step(p, Distro.debian.root), encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if now != step { step = now }
        }
        if let app, let s = store.service(app.id), s.exited, !stopped { step = "ended" }   // (ended without a word)
        if !late, Date().timeIntervalSince(start) > 90 { late = true }
    }

    /// Added to noVNC's page: its side handle hidden (the title bar has the keyboard), its
    /// size, whether the program has drawn, and keys from LinuxKeyboard.
    static let script = """
    (function(){
    var s=document.createElement('style');s.textContent='#noVNC_control_bar_anchor,#noVNC_control_bar_hint,#noVNC_hint_anchor,#noVNC_transition,#noVNC_status{display:none!important}';
    (document.head||document.documentElement).appendChild(s);
    window.pocketScale=function(k){var v=document.querySelector('meta[name=viewport]');
      if(!v){v=document.createElement('meta');v.name='viewport';document.head.appendChild(v);}
      var c='width=device-width, initial-scale='+k+', minimum-scale='+k+', maximum-scale='+k+', user-scalable=no';if(v.content!==c){scaled=Date.now();v.content=c;}};
    var scaled=0;   // (a page that scales itself hears of a new size too: that is no turn of the phone)
    document.addEventListener('pointerdown',function(e){window.pocketTap=e.clientY/Math.max(1,window.innerHeight);},true);
    function canvas(){return document.querySelector('#noVNC_container canvas');}
    // The display hears of a new size once it has stayed for 0.7 s. A phone being turned gives several
    // soon after each other, and the window manager (JWM) can miss the last one: the program stayed
    // small, with a black strip (50 of 88 turns in CI; none of 88 with this).
    var still=0,was=null;(function(){var b=document.getElementById('noVNC_container');if(!b||!window.ResizeObserver)return;
      new ResizeObserver(function(){if(!still)was=b.getBoundingClientRect();}).observe(b);
      window.addEventListener('resize',function(){
        if(!still&&Date.now()-scaled<300)return;
        if(!still){if(!was||was.width<40||was.height<40)return;b.style.flex='none';b.style.width=was.width+'px';b.style.height=was.height+'px';}
        clearTimeout(still);still=setTimeout(function(){still=0;b.style.flex=b.style.width=b.style.height='';},700);},true);})();
    window.pocketFit=function(){window.scrollTo(0,0);var c=canvas(),b=document.getElementById('noVNC_container');if(!c||!b)return;
      if(asking||still)return;var r=b.getBoundingClientRect();
      if(Math.abs(c.width-Math.floor(r.width))<2&&Math.abs(c.height-Math.floor(r.height))<2){
        // The display is right: is the program's window? Two sizes soon after each other (a phone turned)
        // and it can miss the second: a black strip stays. Another size for a moment, then this one again
        // (one pixel: it may stay one size behind).
        var k=c.width+'x'+c.height;if(!strip(c)){told='';return;}if(told===k+k)return;told=told===k?k+k:k;
        asking=true;b.style.height=(r.height-1)+'px';setTimeout(function(){if(!still)b.style.height='';setTimeout(function(){asking=false;},900);},1500);return;}
      b.style.height=(r.height-1)+'px';setTimeout(function(){if(!still)b.style.height='';},250);};
    var asking=false,told='';
    function strip(c){var x=c.getContext('2d'),w=c.width,h=c.height;if(w<40||h<40)return false;
      function black(d){for(var i=0;i<d.length;i+=4)if(d[i]+d[i+1]+d[i+2])return false;return true;}
      if(black(x.getImageData(0,0,w,Math.floor(h/2)).data))return false;   // (nothing drawn yet)
      return black(x.getImageData(0,h-4,w,4).data)||black(x.getImageData(w-4,0,4,h).data);}
    var since=0;window.pocketDrawn=function(wait){var c=canvas();if(!c||!c.width||!c.height)return false;
      var t=document.createElement('canvas');t.width=t.height=24;var x=t.getContext('2d');x.drawImage(c,0,0,24,24);
      var d=x.getImageData(0,0,24,24).data,n=0;for(var i=0;i<d.length;i+=4)if(d[i]+d[i+1]+d[i+2]>60)n++;
      if(n<=30){since=0;return false;}if(n>230)return true;since=since||Date.now();return Date.now()-since>wait*1000;};   // (a small one: a splash goes again, a question stays)
    function send(type,key,code){var c=canvas();if(c)c.dispatchEvent(new KeyboardEvent(type,{key:key,code:code,bubbles:true,cancelable:true}));}
    window.pocketKey=function(key,code,ctrl){if(ctrl)send('keydown','Control','ControlLeft');
      send('keydown',key,code);if(code)send('keyup',key,code);if(ctrl)send('keyup','Control','ControlLeft');};
    window.pocketHold=function(key,code,down){send(down?'keydown':'keyup',key,code);};
    window.pocketText=function(t){Array.from(t).forEach(function(ch){if(ch==='\\n')pocketKey('Enter','Enter',false);else pocketKey(ch,'',false);});};
    })();
    """
}

/// Arrow keys, Space, Enter and Esc on a program's window, for games and whatever else wants a
/// keyboard's: down as long as the finger is, two at once too.
struct KeyPad: View {
    let web: WKWebView

    var body: some View {
        HStack(alignment: .bottom) {
            VStack(spacing: 4) {
                key("arrowtriangle.up.fill", "ArrowUp", "ArrowUp", "Up arrow")
                HStack(spacing: 4) {
                    key("arrowtriangle.left.fill", "ArrowLeft", "ArrowLeft", "Left arrow")
                    key("arrowtriangle.down.fill", "ArrowDown", "ArrowDown", "Down arrow")
                    key("arrowtriangle.right.fill", "ArrowRight", "ArrowRight", "Right arrow")
                }
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 4) {
                    key("escape", "Escape", "Escape", "Escape")
                    key("return", "Enter", "Enter", "Enter")
                }
                key("space", " ", "Space", "Space", width: 108)
            }
        }
    }

    private func key(_ symbol: String, _ k: String, _ code: String, _ label: LocalizedStringKey, width: CGFloat = 52) -> some View {
        HoldKey(symbol: symbol, label: label, width: width) { down in
            web.evaluateJavaScript("window.pocketHold&&pocketHold('\(k)','\(code)',\(down));0", completionHandler: nil)
        }
    }
}

private struct HoldKey: View {
    let symbol: String, label: LocalizedStringKey, width: CGFloat
    let send: (Bool) -> Void
    @GestureState private var held = false                         // (false again also when iOS takes the touch away)
    @State private var again: Timer?

    var body: some View {
        Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(.primary)
            .frame(width: width, height: 52)
            .modifier(PocketGlass(shape: RoundedRectangle(cornerRadius: 13), tint: held ? .green.opacity(0.5) : nil,
                                  fallback: held ? AnyShapeStyle(Color.green.opacity(0.6)) : AnyShapeStyle(.regularMaterial)))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).updating($held) { _, s, _ in s = true })
            .onChange(of: held) { _, on in
                again?.invalidate(); again = nil
                send(on)
                guard on else { return }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                // (a keyboard repeats a key held down, after a moment)
                let t = Timer(fire: Date().addingTimeInterval(0.4), interval: 0.06, repeats: true) { _ in MainActor.assumeIsolated { send(true) } }
                RunLoop.main.add(t, forMode: .common)
                again = t
            }
            .onDisappear { again?.invalidate(); if held { send(false) } }
            .accessibilityLabel(Text(label)).accessibilityAddTraits(.isButton)
            .accessibilityAction { send(true); send(false) }
    }
}

/// Waits. On a busy device iOS gives an app's shared threads no turn for up to minutes, and a task
/// that waits (Task.sleep, any continuation) needs one to go on; the main thread's own timers and
/// blocks are not held up (measured in CI, 2026-12-22). So what a person waits for uses `after`.
enum Pause {
    @MainActor static func after(_ seconds: Double, _ f: @escaping @MainActor () -> Void) {
        RunLoop.main.add(Timer(timeInterval: seconds, repeats: false) { _ in MainActor.assumeIsolated { f() } }, forMode: .common)
    }
    @MainActor static func main(_ seconds: Double) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            // (the main run loop's own timer: asyncAfter needs a thread of libdispatch's to fire, late on a busy device)
            RunLoop.main.add(Timer(timeInterval: seconds, repeats: false) { _ in c.resume() }, forMode: .common)
        }
    }
    /// Long work on a thread of its own, one at a time, instead of on the shared ones.
    private static let files = DispatchQueue(label: "pocketdistro.files", qos: .userInitiated)
    static func work<T: Sendable>(_ f: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { c in files.async { c.resume(with: Result { try f() }) } }
    }
    /// What a window waits for to show itself: not behind the long work.
    private static let views = DispatchQueue(label: "pocketdistro.views", qos: .userInitiated)
    static func look<T: Sendable>(_ f: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { c in views.async { c.resume(with: Result { try f() }) } }
    }
}

/// How long each program takes to open here, for its bar. No program says how far it is, so: what
/// it took the last times on this device; for one never opened yet, what it took in our tests,
/// at the speed this device showed with the others (the first opening is a longer one).
enum OpeningTimes {
    private static let key = "linuxAppOpening", speedKey = "openingSpeed"
    /// Seconds in CI's simulator (2026-12-22): the first opening, the later ones.
    private static let tests: [String: (Double, Double)] = [
        "x-thonny": (55, 38), "x-gnumeric": (36, 26), "x-abiword": (52, 28), "x-writer": (85, 48), "x-gimp": (170, 100),
        "x-sqlitebrowser": (36, 23), "x-mousepad": (34, 26), "x-geany": (44, 28), "x-meld": (58, 50), "x-qalculate": (38, 32),
        "x-wxmaxima": (140, 110), "x-librecad": (34, 26), "x-filezilla": (46, 26), "x-dia": (45, 26), "x-ghex": (55, 32),
        "x-mines": (19, 14), "x-pcmanfm": (40, 17), "x-dillo": (22, 12), "code-server": (120, 45), "jupyterlab": (90, 50), "filebrowser": (12, 8),
    ]
    private static var all: [String: Double] { UserDefaults.standard.dictionary(forKey: key) as? [String: Double] ?? [:] }
    private static var speed: Double { let v = UserDefaults.standard.double(forKey: speedKey); return v > 0 ? v : 0.6 }   // (a phone is faster than CI)

    /// 0..0.99: how far an opening is after `t` of about `e` seconds.
    static func guess(_ t: Double, _ e: Double) -> Double { t < e ? 0.9 * t / e : 0.9 + 0.09 * (1 - exp(-(t - e) / e)) }
    static func expected(_ id: String?) -> Double {
        guard let id else { return 30 }
        return max(2, all[id] ?? (tests[id]?.0 ?? 40) * speed)
    }
    static func learn(_ id: String?, _ s: Double) {
        guard let id, s > 0.5, s < 600 else { return }
        var a = all
        let known = a[id], test = tests[id]
        if let test { UserDefaults.standard.set(min(4, max(0.05, (speed + s / (known == nil ? test.0 : test.1)) / 2)), forKey: speedKey) }
        if let known { a[id] = (known + 2 * s) / 3 }               // (mostly the last time: battery and heat change it)
        else { a[id] = test.map { s * $0.1 / $0.0 } ?? s }         // (the next one is not a first one)
        UserDefaults.standard.set(a, forKey: key)
    }
    /// Taken away: the next opening is a first one again.
    static func forget(_ id: String) {
        var a = all
        a[id] = nil
        UserDefaults.standard.set(a, forKey: key)
    }
}

/// The bar of an opening: it moves with the time this program takes here, never goes back,
/// and is full only when the program is there.
struct OpeningBar: View {
    let id: String?
    let began: Date
    var known: () -> Double = { 0 }                                // (what is certainly done)
    private final class Furthest { var value = 0.0; var since = Date.distantPast }
    @State private var furthest = Furthest()

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { t in
            ProgressView(value: at(t.date)).frame(maxWidth: 220)   // (no animation: drawing it 60 times a second held up everything else on a busy device)
        }
    }

    private func at(_ now: Date) -> Double {
        if furthest.since != began { furthest.since = began; furthest.value = 0 }
        let byTime = OpeningTimes.guess(max(0, now.timeIntervalSince(began)), OpeningTimes.expected(id))
        furthest.value = min(0.99, max(furthest.value, byTime, known()))
        return furthest.value
    }
}

/// The iPhone's keyboard for a Linux app: an unseen text field whose text goes to the display
/// as keys. Any language (composed text is sent once it is chosen), dictation too.
final class LinuxKeyboard: UITextView, UITextViewDelegate {
    private weak var web: WKWebView?
    private static let blank = "\u{200B}"                          // (something for Backspace to take away)
    private var ctrl = false { didSet { ctrlButton.configuration?.baseBackgroundColor = ctrl ? .systemGreen : nil } }
    private let ctrlButton = UIButton(type: .system)
    private var leaving = false

    init(_ web: WKWebView) {
        self.web = web
        super.init(frame: CGRect(x: 0, y: 0, width: 1, height: 1), textContainer: nil)
        text = LinuxKeyboard.blank
        delegate = self
        alpha = 0.02
        isScrollEnabled = false
        autocorrectionType = .no; autocapitalizationType = .none; spellCheckingType = .no
        smartQuotesType = .no; smartDashesType = .no; smartInsertDeleteType = .no
        accessibilityElementsHidden = true
        inputAccessoryView = bar()
        web.addSubview(self)
    }

    required init?(coder: NSCoder) { nil }

    func toggle() { if isFirstResponder { hide() } else { leaving = false; becomeFirstResponder() } }
    func hide() { leaving = true; _ = resignFirstResponder(); ctrl = false }

    /// A tap in the program moves its cursor and must not put the keyboard away.
    func textViewShouldEndEditing(_ v: UITextView) -> Bool {
        leaving || window == nil || window?.rootViewController?.presentedViewController != nil
    }

    func textViewDidChange(_ v: UITextView) {
        guard markedTextRange == nil else { return }               // (still being composed: Chinese, Japanese…)
        let t = v.text ?? ""
        if t == LinuxKeyboard.blank { return }
        if t.isEmpty { key("Backspace", "Backspace") } else { type(t.replacingOccurrences(of: LinuxKeyboard.blank, with: "")) }
        v.text = LinuxKeyboard.blank
        v.selectedRange = NSRange(location: 1, length: 0)
    }

    private func type(_ t: String) {
        guard !t.isEmpty else { return }
        if ctrl, let c = t.lowercased().first, c.isASCII, c.isLetter {
            ctrl = false
            js("pocketKey('\(c)','Key\(c.uppercased())',true)")
            return
        }
        guard let d = try? JSONSerialization.data(withJSONObject: [t]), let s = String(data: d, encoding: .utf8) else { return }
        js("pocketText(\(s)[0])")
    }

    private func key(_ k: String, _ code: String) { js("pocketKey('\(k)','\(code)',\(ctrl))"); ctrl = false }
    private func js(_ s: String) { web?.evaluateJavaScript(s, completionHandler: nil) }

    /// Esc, Ctrl, Tab, the arrows, and a key that puts the keyboard away.
    private func bar() -> UIView {
        let v = UIInputView(frame: CGRect(x: 0, y: 0, width: 390, height: 46), inputViewStyle: .keyboard)
        v.autoresizingMask = [.flexibleWidth]
        let row = UIStackView()
        row.spacing = 6; row.distribution = .fillEqually
        row.translatesAutoresizingMaskIntoConstraints = false
        func add(_ b: UIButton, _ title: String, _ icon: String?, _ label: String, _ action: @escaping () -> Void) {
            var c = UIButton.Configuration.gray()
            c.cornerStyle = .medium
            c.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 4)
            if let icon { c.image = UIImage(systemName: icon, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)) }
            else { c.attributedTitle = AttributedString(title, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 15, weight: .medium)])) }
            b.configuration = c
            b.accessibilityLabel = label
            b.addAction(UIAction { _ in UIDevice.current.playInputClick(); action() }, for: .primaryActionTriggered)
            row.addArrangedSubview(b)
        }
        func plain() -> UIButton { UIButton(type: .system) }
        add(plain(), "Esc", nil, "Escape") { [weak self] in self?.key("Escape", "Escape") }
        add(ctrlButton, "Ctrl", nil, "Control") { [weak self] in self?.ctrl.toggle() }
        add(plain(), "", "arrow.right.to.line", "Tab") { [weak self] in self?.key("Tab", "Tab") }
        add(plain(), "", "arrow.left", String(localized: "Left arrow")) { [weak self] in self?.key("ArrowLeft", "ArrowLeft") }
        add(plain(), "", "arrow.up", String(localized: "Up arrow")) { [weak self] in self?.key("ArrowUp", "ArrowUp") }
        add(plain(), "", "arrow.down", String(localized: "Down arrow")) { [weak self] in self?.key("ArrowDown", "ArrowDown") }
        add(plain(), "", "arrow.right", String(localized: "Right arrow")) { [weak self] in self?.key("ArrowRight", "ArrowRight") }
        add(plain(), "", "keyboard.chevron.compact.down", String(localized: "Hide keyboard")) { [weak self] in self?.hide() }
        v.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: v.safeAreaLayoutGuide.leadingAnchor, constant: 6),
            row.trailingAnchor.constraint(equalTo: v.safeAreaLayoutGuide.trailingAnchor, constant: -6),
            row.topAnchor.constraint(equalTo: v.topAnchor, constant: 5),
            row.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -5),
        ])
        return v
    }
}
