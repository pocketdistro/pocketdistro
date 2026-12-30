import StoreKit
import SwiftTerm
import SwiftUI

@main
struct LxTermApp: App {
    @StateObject private var store = Store()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .onAppear {
                    Diagnostics.shared.start(); store.boot()
                    DispatchQueue.global(qos: .utility).async { _ = ProgramInstaller.Downloader.shared }   // (what was downloaded without the app comes now)
                }
                .modifier(CrashQuestion())
                .task { await LookTest.run() }
                .onChange(of: phase) { old, p in
                    if old == .active, p == .inactive { KeepRunning.shared.leaving(store) }   // (still foreground)
                    if p == .active { KeepRunning.shared.back(); LinkedFolders.shared.lookAgain(); if VSCode.shared.running { VSCodeProxy.shared.start() } }
                    if p == .background { store.saveAll(); Desktop.shared.keepDrafts(); Diagnostics.note("to background, footprint \(Diagnostics.footprintMB()) MB") }
                    if p == .active { Diagnostics.note("active") }
                }
                .onOpenURL { url in store.receive(url) }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var store: Store
    @AppStorage("desktop") private var desktopOn = ProcessInfo.processInfo.arguments.contains("-desktop")
    @ObservedObject private var pro = Pro.shared
    @Environment(\.colorScheme) private var scheme
    @AppStorage(Appearance.key) private var appearance = "dark"   // (drawn again when it changes)

    var body: some View {
        switch store.phase {
        case .unpacking(let f): SetupView(progress: f)
        case .failed(let e): FailedView(error: e)
        case .ready:
            Group { if desktopOn && Pro.shared.unlocked { DesktopView() } else { MainView() } }
                .onChange(of: scheme) { _, _ in if Appearance.choice == "auto" { Appearance.changed() } }   // (the iPhone turned light or dark)
                .onChange(of: pro.unlocked) { _, on in if !on, desktopOn { leaveDesktop(store); desktopOn = false } }   // (a purchase given back)
        }
    }
}

/// First launch: Debian is unpacked into the app's own storage.
struct SetupView: View {
    let progress: Double
    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: "terminal")
                .font(.system(size: 54, weight: .light))
                .foregroundStyle(.green)
            Text("Preparing Debian").font(.title2.bold())
            ProgressView(value: progress).frame(maxWidth: 260)
            Text("Debian 13 is unpacked onto this device once. It takes a few seconds.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 300)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(Theme.all[0].background))
        .preferredColorScheme(.dark)
    }
}

struct FailedView: View {
    @EnvironmentObject var store: Store
    let error: String
    var body: some View {
        ContentUnavailableView {
            Label("Debian could not be prepared", systemImage: "exclamationmark.triangle")
        } description: { Text(verbatim: error) } actions: {
            Button("Try again") { store.boot() }.buttonStyle(.borderedProminent)
            ReportButton(error: error)
        }
    }
}

/// Tabs on top, the terminal below. On an iPhone Duo the fold is never crossed: half open
/// like a laptop the terminal stays above the fold; open like a book two shells sit side
/// by side, one on each half.
struct MainView: View {
    @State private var cannotStart: Distro?
    @EnvironmentObject var store: Store
    @State private var showSettings = false
    @State private var themeTick = 0
    @State private var browser: BrowserPage?
    @State private var showPorts = false
    @ObservedObject private var ports = Ports.shared
    @Environment(\.colorScheme) private var scheme
    @AppStorage(Appearance.key) private var appearance = "dark"   // (drawn again when it changes)
    @Environment(\.horizontalSizeClass) private var hsize
    @Environment(\.verticalSizeClass) private var vsize
    @AppStorage("split") private var split = false
    @State private var showSearch = false
    @State private var showDistros = false
    @State private var showSnippets = false
    @State private var showPrograms = false
    @Environment(\.requestReview) private var requestReview

    var body: some View {
        let theme = Theme.of(store.current?.distro ?? .debian)
        VStack(spacing: 0) {
            TabStrip(showSettings: $showSettings, showPorts: $showPorts, showSearch: $showSearch, showSnippets: $showSnippets, showPrograms: $showPrograms)
            GeometryReader { proxy in
                let fold = foldFrame(proxy)
                if let fold, fold.width > fold.height {                // laptop: above the fold
                    terminal(store.current)
                        .frame(height: max(120, fold.minY))
                        .frame(maxHeight: .infinity, alignment: .top)
                } else if let fold, fold.height > fold.width, store.sessions.count > 0 {   // book: one shell per half
                    HStack(spacing: 0) {
                        terminal(store.current).frame(width: max(100, fold.minX))
                        Color.clear.frame(width: fold.width)
                        secondHalf.frame(width: max(100, proxy.size.width - fold.maxX))
                    }
                } else if store.sessions.isEmpty {                       // every distribution removed
                    ContentUnavailableView {
                        Label("No distribution", systemImage: "shippingbox")
                    } description: {
                        Text("Add Debian again or download another distribution.")
                    } actions: {
                        Button("Distributions") { showDistros = true }.buttonStyle(.borderedProminent)
                    }
                } else if hsize == .regular || vsize == .compact, split, proxy.size.width > 640 {   // iPad, or an iPhone on its side: two shells side by side
                    HStack(spacing: 0) {
                        terminal(store.current).frame(width: (proxy.size.width - 1) / 2)
                        Rectangle().fill(Color.secondary.opacity(0.35)).frame(width: 1)
                        secondHalf
                    }
                } else {
                    terminal(store.current)
                }
            }
        }
        .background { KeyCommands(showSettings: $showSettings, showPorts: $showPorts, split: $split, showSearch: $showSearch, showSnippets: $showSnippets) }
        .background(Color(theme.background).ignoresSafeArea())
        .preferredColorScheme(Appearance.scheme(appearance))
        .overlay(alignment: .top) {
            if let p = ports.announced {
                PortToast(port: p, open: { ports.announced = nil; browser = BrowserPage(url: Ports.url(p.port)) },
                          close: { ports.announced = nil })
                    .padding(.top, 50)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: p.port) { try? await Task.sleep(for: .seconds(8)); if ports.announced == p { ports.announced = nil } }
            }
        }
        .animation(.spring(duration: 0.3), value: ports.announced)
        .overlay(alignment: .top) { DownloadNote().padding(.top, 50) }
        .modifier(WindowNote(top: 50))
        .task {                                                    // the App Store rating prompt, rarely (ReviewAsk)
            guard ReviewAsk.due() else { return }
            try? await Task.sleep(for: .seconds(20))
            if ReviewAsk.due() { ReviewAsk.asked(); requestReview() }
        }
        .sheet(isPresented: $showSettings, onDismiss: {
            NotificationCenter.default.post(name: .lxKeyBarLayoutChanged, object: nil)
        }) { SettingsView().environmentObject(store) }
        .sheet(isPresented: $showDistros) {
            NavigationStack {
                DistrosView().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showDistros = false } } }
            }
            .environmentObject(store)
        }
        .sheet(isPresented: $showPrograms) {
            NavigationStack {
                ProgramsView().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showPrograms = false } } }
            }
        }
        .sheet(isPresented: $showSearch) { if let s = store.current { SearchView(session: s) } }
        .sheet(isPresented: $showSnippets) { SnippetsView().environmentObject(store).presentationDetents([.medium, .large]) }
        .sheet(isPresented: $showPorts) {
            PortsView { u in DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { browser = BrowserPage(url: u) } }
                .presentationDetents([.medium, .large])
        }
        .fullScreenCover(item: $browser) { BrowserView(url: $0.url) }
        .onReceive(NotificationCenter.default.publisher(for: .lxOpenBrowser)) { n in
            if let u = n.object as? URL { browser = BrowserPage(url: BrowserView.local(u) ?? u) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .init("looksettings"))) { _ in showSettings = true }
        .onReceive(NotificationCenter.default.publisher(for: .lxCloseSheets)) { _ in showPrograms = false; showSettings = false }
        .onReceive(NotificationCenter.default.publisher(for: .lxTour)) { n in    // (screenshots: Tour.swift)
            switch n.object as? String {
            case "distros": showDistros = true
            case "ports": showPorts = true
            case "snippets": showSnippets = true
            case "programs": showPrograms = true
            default: showDistros = false; showPorts = false; showSnippets = false; showSettings = false; showPrograms = false; browser = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .lxCannotStart)) { n in
            if let id = n.object as? String, !DistroManager.shared.repairing.contains(id) { cannotStart = Distro.named(id) }
        }
        .alert(Text("\(cannotStart?.name ?? "") could not start"), isPresented: Binding(get: { cannotStart != nil }, set: { if !$0 { cannotStart = nil } })) {
            Button("Repair") { if let d = cannotStart { store.repair(d) } }
            Button("Not Now", role: .cancel) {}
        } message: { Text(Distro.repairExplanation) }
        .onReceive(NotificationCenter.default.publisher(for: .lxFontChanged)) { _ in
            for s in store.sessions { s.applySettings() }
            themeTick += 1
        }
        .id(themeTick)
    }

    @ViewBuilder private func terminal(_ s: Session?) -> some View {
        if let s { TerminalHost(session: s).id(s.id) } else { Color.clear }
    }

    @ViewBuilder private var secondHalf: some View {
        let n = store.sessions.count
        let others = (1..<max(n, 1)).map { (store.selected + $0) % n }.filter { $0 != store.selected }   // the next tab first
        if let i = others.first {
            terminal(store.sessions[i])
        } else {
            Button { store.newSession(); store.select(0) } label: {
                Label("Second Tab", systemImage: "plus.rectangle.on.rectangle")
            }
            .buttonStyle(.bordered)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// A hardware keyboard's shortcuts (iPad, or a keyboard on the iPhone): hold ⌘ to see them.
struct KeyCommands: View {
    @EnvironmentObject var store: Store
    @Binding var showSettings: Bool
    @Binding var showPorts: Bool
    @Binding var split: Bool
    @Binding var showSearch: Bool
    @Binding var showSnippets: Bool

    var body: some View {
        ZStack {
            Button("Search the Output") { showSearch = true }.keyboardShortcut("f", modifiers: .command)
            Button("Saved Commands") { showSnippets = true }.keyboardShortcut("k", modifiers: .command)
            Button("New Tab") { store.newSession() }.keyboardShortcut("t", modifiers: .command)
            Button("Close Tab") { if let s = store.current { store.close(s) } }.keyboardShortcut("w", modifiers: .command)
            Button("Next Tab") { store.selectNext(1) }.keyboardShortcut("]", modifiers: [.command, .shift])
            Button("Previous Tab") { store.selectNext(-1) }.keyboardShortcut("[", modifiers: [.command, .shift])
            ForEach(1..<10) { i in
                Button("Tab \(i)") { if store.sessions.count >= i { store.select(i - 1) } }
                    .keyboardShortcut(KeyEquivalent(Character(String(i))), modifiers: .command)
            }
            Button("Bigger Text") { KeyCommands.font(+1) }.keyboardShortcut("+", modifiers: .command)
            Button("Bigger Text") { KeyCommands.font(+1) }.keyboardShortcut("=", modifiers: .command)
            Button("Smaller Text") { KeyCommands.font(-1) }.keyboardShortcut("-", modifiers: .command)
            Button("Servers") { showPorts = true }.keyboardShortcut("p", modifiers: [.command, .shift])
            Button("Settings") { showSettings = true }.keyboardShortcut(",", modifiers: .command)
            Button("Split View") { split.toggle() }.keyboardShortcut("d", modifiers: .command)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    static func font(_ d: Double) {
        Settings.fontSize += d
    }
}

struct TabStrip: View {
    @EnvironmentObject var store: Store
    @Binding var showSettings: Bool
    @Binding var showPorts: Bool
    @Binding var showSearch: Bool
    @Binding var showSnippets: Bool
    @Binding var showPrograms: Bool
    @ObservedObject private var ports = Ports.shared
    @ObservedObject private var pro = Pro.shared
    @Environment(\.horizontalSizeClass) private var hsize
    @Environment(\.verticalSizeClass) private var vsize
    @AppStorage("split") private var split = false
    @AppStorage("desktop") private var desktopOn = false
    @State private var showPro = false

    var body: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(store.sessions.enumerated()), id: \.element.id) { i, s in
                        TabChip(session: s, selected: i == store.selected,
                                select: { store.select(i) }, close: { store.close(s) })
                    }
                }
                .padding(.horizontal, 10)
            }
            HStack(spacing: 0) {
                Button { showPrograms = true } label: { Image(systemName: "shippingbox").finger() }
                    .accessibilityLabel(Text("Programs"))
                NewTabButton()
                Menu {
                    Button { if pro.unlocked { desktopOn = true } else { showPro = true } } label: {
                        Label("Pocket Distro Desktop", systemImage: "macwindow.on.rectangle")
                    }
                    if hsize == .regular || vsize == .compact {
                        Button { split.toggle() } label: { Label("Split View", systemImage: split ? "rectangle" : "rectangle.split.2x1") }
                    }
                    Divider()
                    Button { showPorts = true } label: {
                        Label(ports.shown.isEmpty ? String(localized: "Servers") : String(localized: "Servers (\(ports.shown.count))"), systemImage: "dot.radiowaves.left.and.right")
                    }
                    Button("Saved Commands", systemImage: "text.badge.star") { showSnippets = true }
                    Button("Search the Output", systemImage: "magnifyingglass") { showSearch = true }
                    Divider()
                    Button("Settings", systemImage: "gearshape") { showSettings = true }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .overlay(alignment: .topTrailing) {
                            if !ports.shown.isEmpty { Circle().fill(.green).frame(width: 8, height: 8).offset(x: 3, y: -2) }
                        }
                        .finger()
                }
                .accessibilityLabel(Text("More"))
            }
            .padding(.horizontal, 4).frame(height: 36)
            .modifier(GlassCapsule())
            .padding(.trailing, 8)
        }
        .font(.system(size: 17, weight: .medium))
        .frame(height: 48)
        .background(.bar)
        .sheet(isPresented: $showPro) { ProView { desktopOn = true }.font(nil) }
        .onReceive(NotificationCenter.default.publisher(for: .lxShowPro)) { _ in showPro = true }
        .onAppear { Pause.after(2) { if pro.tellTrialEnded() { showPro = true } } }
        .onAppear { if ProcessInfo.processInfo.arguments.contains("-pro") { showPro = true } }   // (CI's screenshot)
        .onAppear {                                                // (CI's screenshots: -show pro, programs, settings, folders)
            switch UserDefaults.standard.string(forKey: "show") { case "pro": showPro = true; case "programs": showPrograms = true; case "settings", "folders": showSettings = true; default: break }
        }
    }
}

/// iOS 26's Liquid Glass behind a group of buttons; a material before it.
struct GlassCapsule: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: .capsule)
        } else {
            content.background(.thinMaterial, in: Capsule())
        }
    }
}

/// iOS 26's Liquid Glass in a shape, lightly tinted; before iOS 26 the given fill.
struct PocketGlass<S: Shape>: ViewModifier {
    var shape: S
    var tint: SwiftUI.Color? = nil
    var interactive = false
    var fallback: AnyShapeStyle = AnyShapeStyle(.thinMaterial)

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(interactive ? .regular.tint(tint).interactive() : .regular.tint(tint), in: shape)
        } else {
            content.background(fallback, in: shape)
        }
    }
}

/// "+": a new Debian shell; with other distributions downloaded, a menu of them.
struct NewTabButton: View {
    @EnvironmentObject var store: Store
    @State private var showDistros = false
    @ObservedObject private var distros = DistroManager.shared

    var body: some View {
        Group {
            if distros.installed.count <= 1 {
                Button { if distros.installed.isEmpty { showDistros = true } else { store.newSession() } } label: { Image(systemName: "plus").finger() }
            } else {
                Menu {
                    ForEach(distros.installed) { d in
                        Button { store.newSession(d) } label: {
                            if d.id == store.defaultDistro { Label(d.name, systemImage: "star.fill") } else { Text(d.name) }
                        }
                    }
                    Divider()
                    Button("Download a Distribution…") { showDistros = true }
                } label: { Image(systemName: "plus").finger() }
            }
        }
        .accessibilityLabel(Text("New Tab"))
        .sheet(isPresented: $showDistros) {
            NavigationStack {
                DistrosView().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showDistros = false } } }
            }
            .environmentObject(store)
            .font(nil)                                             // (not the tab bar's 17 pt medium)
        }
    }
}

struct TabChip: View {
    @ObservedObject var session: Session
    let selected: Bool
    let select: () -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: session.exited ? "stop.circle" : session.accelerated ? "bolt.fill" : session.distro.builtIn ? "terminal" : "shippingbox").font(.caption)
                .foregroundStyle(Theme.distroColours && !session.distro.builtIn ? Color(Theme.of(session.distro).cursor) : Color.primary)
            Text(session.title).font(.subheadline.weight(selected ? .semibold : .regular)).lineLimit(1)
            if selected {
                Button(action: close) { Image(systemName: "xmark").font(.caption2.bold()).finger().padding(.vertical, -14).padding(.horizontal, -12) }   // (a finger's room; the tab stays as small)
                    .accessibilityLabel(Text("Close Tab"))
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(Capsule().fill(selected ? Color.accentColor.opacity(0.25) : Color.secondary.opacity(0.12)))
        .onTapGesture(perform: select)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, select)
    }
}

extension View {
    /// A symbol's button with room for a finger.
    func finger() -> some View { frame(width: 42, height: 44).contentShape(Rectangle()) }
}

/// The terminal view of a session (SwiftTerm), started the first time it is shown.
struct TerminalHost: UIViewRepresentable {
    let session: Session
    var focus = true                                               // (the desktop: only the window tapped)

    func makeUIView(context: Context) -> TerminalView {
        let v = session.view
        session.refreshKeyBar()
        DispatchQueue.main.async {
            session.start()
            if focus, v.window?.rootViewController?.presentedViewController == nil { _ = v.becomeFirstResponder() }   // (not over a sheet)
        }
        return v
    }

    func updateUIView(_ v: TerminalView, context: Context) {}
}

/// The division (fold) of an iPhone Duo in this geometry's coordinates, if any; from the
/// system, never assumed to be the middle.
func foldFrame(_ proxy: GeometryProxy) -> CGRect? {
    #if compiler(>=6.4)   // Xcode 26 SDKs have no reservedRegions
    if #available(iOS 27.1, *) {
        if let d = proxy.reservedRegions(kind: .division, options: [.includeInactive]).first {
            return d.frame
        }
    }
    #endif
    return nil
}

/// The App Store's rating prompt: only for someone who came back to the app on three
/// different days, once per version and at most every four months (iOS limits it further).
enum ReviewAsk {
    private static let d = UserDefaults.standard
    static func due() -> Bool {
        let today = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        var days = d.array(forKey: "reviewDays") as? [Double] ?? []
        if !days.contains(today) { days = Array((days + [today]).suffix(10)); d.set(days, forKey: "reviewDays") }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let last = d.double(forKey: "reviewAskedAt")
        return days.count >= 3 && d.string(forKey: "reviewAskedVersion") != version && Date().timeIntervalSince1970 - last > 120 * 86400
    }
    static func asked() {
        d.set(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "", forKey: "reviewAskedVersion")
        d.set(Date().timeIntervalSince1970, forKey: "reviewAskedAt")
    }
}

@MainActor enum LookTest {
    static func run() async {
        let a = ProcessInfo.processInfo.arguments
        func log(_ s: String) {
            let u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("dl.txt")
            let t = ((try? String(contentsOf: u, encoding: .utf8)) ?? "") + s + "\n"; try? t.write(to: u, atomically: true, encoding: .utf8)
        }
        if a.contains("-reporttest") { try? await Task.sleep(for: .seconds(4)); Report.open(error: "Could not unpack the download: usr/lib/x: cannot write archive entry (Input/output error)") }
        if a.contains("-settingstest") { try? await Task.sleep(for: .seconds(4)); NotificationCenter.default.post(name: .init("looksettings"), object: nil) }
        guard a.contains("-dlkill") || a.contains("-dltest") else { return }
        while !Distro.debian.installed { try? await Task.sleep(for: .seconds(1)) }
        try? await Task.sleep(for: .seconds(4))
        if a.contains("-dlkill") {
            Task { while true { if let f = LinuxAppStore.shared.progress["x-base"], f > 0.01 { log("killed at \(f)"); kill(getpid(), SIGKILL) }; try? await Task.sleep(for: .milliseconds(5)) } }
        }
        let t = Date(); let ok = await LinuxAppStore.shared.installBase()
        log("installed \(ok) after \(Date().timeIntervalSince(t)) s, \(LinuxAppStore.shared.failure ?? "-")")
    }
}
