import Foundation
import SwiftUI
import UIKit

/// The app's state: is Debian unpacked, the open sessions (tabs), which one is shown.
@MainActor
final class Store: ObservableObject {
    enum Phase: Equatable { case unpacking(Double), moving, ready, failed(String) }

    @Published var phase: Phase = .unpacking(0)
    @Published var sessions: [Session] = []
    @Published var selected = 0
    /// Settings › Default distribution (a new tab, and the tab opened when the last one closes).
    @Published var defaultDistro: String = UserDefaults.standard.string(forKey: "defaultDistro") ?? "debian" {
        didSet { UserDefaults.standard.set(defaultDistro, forKey: "defaultDistro") }
    }

    nonisolated static let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    nonisolated static let rootDir = support.appendingPathComponent("debian", isDirectory: true)
    nonisolated static let sessionsDir = support.appendingPathComponent("sessions", isDirectory: true)
    nonisolated static let okFile = rootDir.appendingPathComponent(".lxterm-ok")
    private static let idsKey = "sessionIDs"
    private static let fastKey = "acceleratedIDs"
    private static let distroKey = "sessionDistros"

    var current: Session? { sessions.indices.contains(selected) ? sessions[selected] : nil }

    /// What only serves a window of the desktop (a Linux app's display, VS Code's or Jupyter's
    /// server): on a terminal of its own that is not a tab. It ends with the app; what it
    /// prints can be shown (Desktop: Show the Terminal).
    @Published private(set) var services: [Session] = []

    func service(_ key: String) -> Session? { services.first { $0.service == key } }
    func serving(_ key: String) -> Bool { service(key).map { !$0.exited } ?? false }

    func startService(_ key: String, _ command: String, in d: Distro) {
        endService(key)
        let s = Session(accelerated: false, distro: d)             // (the interpreter: Ports sees its servers)
        s.service = key
        services.append(s)
        s.typeWhenStarted(command + "; exit\r")
        s.start()
    }

    func endService(_ key: String) {
        for s in services where s.service == key { s.close() }
        services.removeAll { $0.service == key }
    }

    /// A tab or a service, by its id (the desktop's terminal windows).
    func session(_ id: String) -> Session? { sessions.first { $0.id == id } ?? services.first { $0.id == id } }

    private func endServices(where gone: (Session) -> Bool) {
        for k in services.filter(gone).compactMap(\.service) { endService(k) }
    }

    /// Shortcuts' Run Command in LxTerm: a new tab in `d` with the command typed into it.
    func run(_ command: String, in d: Distro) {
        newSession(d)
        current?.typeWhenStarted(command + "\r")
    }

    func boot() {
        Store.shared = self
        Appearance.migrate()
        try? FileManager.default.createDirectory(at: Store.sessionsDir, withIntermediateDirectories: true)
        Distro.finishRepairs()
        if FileManager.default.fileExists(atPath: Store.okFile.path) || Distro.debianRemoved { settle(); return }
        unpack()
    }

    /// Distributions that came from another iPhone or a backup without their files' execute bits (modes.h).
    nonisolated private static var movedRoots: [URL] { Distro.installed.map(\.root).filter { aoi_modes_lost($0.path) != 0 } }

    /// Those get them back before the first shell; everybody else starts at once.
    private func settle() {
        let roots = Store.movedRoots
        guard !roots.isEmpty else { ready(); return }
        phase = .moving
        let files = SharedFiles.shared.root, time = BackgroundTime("Prepare files")
        DispatchQueue.global(qos: .userInitiated).async {
            let began = Date()
            let changed = (roots + [files]).reduce(UInt(0)) { $0 + aoi_modes_restore($1.path) }
            Diagnostics.note("moved here: \(roots.count) distributions, \(changed) file modes given back in \(Int(Date().timeIntervalSince(began))) s")
            DispatchQueue.main.async { time.end(); self.ready() }
        }
    }

    private func unpack() {
        phase = .unpacking(0)
        let root = Store.rootDir
        DispatchQueue.global(qos: .userInitiated).async {
            if (try? ProgramInstaller.needSpace(700_000_000)) == nil { Distro.binEmptied() }   // (Reset on a full device: the old one goes first)
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            guard let tarball = Bundle.main.path(forResource: "rootfs-debian", ofType: "tar.gz") else {
                DispatchQueue.main.async { self.phase = .failed(String(localized: "A part of the app is missing. Update or install Pocket Distro again from the App Store.")) }
                return
            }
            let box = Unmanaged.passRetained(ProgressBox { f in
                DispatchQueue.main.async { if case .unpacking = self.phase { self.phase = .unpacking(f) } }
            })
            var files: UInt = 0
            let err = lx_unpack(tarball, root.path, &files, { ctx, f in
                guard let ctx else { return }
                Unmanaged<ProgressBox>.fromOpaque(ctx).takeUnretainedValue().report(f)
            }, box.toOpaque())
            box.release()
            do {
                if let err { throw Distro.Failure.unpack(String(cString: err)) }
                try Data().write(to: Store.okFile, options: .atomic)
                DispatchQueue.main.async { self.ready() }
            } catch {
                DispatchQueue.main.async { self.phase = .failed(error.localizedDescription) }
            }
        }
    }

    /// The engine set up once per launch (also when Shortcuts start LxTerm without a window).
    nonisolated(unsafe) private static var engineReady = false
    static func prepareEngine(again: Bool = false) -> Bool {
        if !engineReady { Distro.finishRepairs() }
        guard FileManager.default.fileExists(atPath: okFile.path) || Distro.debianRemoved else { return false }
        if !engineReady, !again, !movedRoots.isEmpty { return false }   // (a shortcut before the app put them in order)
        if !engineReady || again {                                 // (again: a fresh root after Reset)
            engineReady = true
            let fast = UserDefaults.standard.object(forKey: "acceleration") as? Bool ?? true   // Settings › Speed-ups
            setenv("AOI_AOT", fast ? "1" : "0", 1)                 // (translated libraries, core/aot.c)
            setenv("AOI_ZYGOTE", fast ? "1" : "0", 1)              // (dnf's fast start, engine.c)
            lx_engine_init(rootDir.path)
            lx_engine_bind_files(SharedFiles.shared.root.path)
            for d in Distro.installed {
                Distro.installServiceTools(d.root)                 // (new in this version of LxTerm, or changed)
                Distro.forgetServices(d.root)
                lx_engine_prepare_root(d.root.path)                // (resolv.conf: this network's DNS servers)
            }
            LinkedFolders.shared.mountAll()                        // (before the shells: one may be in such a folder)
        }
        return true
    }

    /// The app's one store, for Shortcuts.
    static weak var shared: Store?

    private func ready() {
        if ProcessInfo.processInfo.arguments.contains("-trace") {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            lx_engine_trace(docs.appendingPathComponent("lxterm.trace").path)
        }
        _ = Store.prepareEngine(again: true)
        DistroManager.shared.refresh()                             // (Debian unpacked again: Programs, "+")
        Pause.after(15) { LinuxAppStore.shared.checkOnce() }
        fixDefault()
        FilesDomain.register()
        Examples.install(in: SharedFiles.shared.root)
        Ports.shared.start()
        Awake.shared.start(self)
        Pro.shared.start()
        LinuxPrograms.shared.start()
        Appearance.tellLinux(true)
        phase = .ready
        let ids = UserDefaults.standard.stringArray(forKey: Store.idsKey) ?? []
        let fast = Set(UserDefaults.standard.stringArray(forKey: Store.fastKey) ?? [])
        let distros = UserDefaults.standard.dictionary(forKey: Store.distroKey) as? [String: String] ?? [:]
        sessions = ids.compactMap { id in
            let d = Distro.named(distros[id])
            return d.installed ? Session(id: id, accelerated: fast.contains(id), distro: d) : nil   // (its distribution was removed)
        }
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-accel") || args.contains("-accel2") {     // CI: the accelerated engine
            UserDefaults.standard.set(true, forKey: "webEngine")
            sessions = [Session(accelerated: true)]
        } else if args.contains("-demo") || args.contains("-distros") {
            UserDefaults.standard.set(false, forKey: "webEngine")
            sessions = [Session()]
        }
        let onDesktop = UserDefaults.standard.bool(forKey: "desktop") && Pro.shared.unlocked   // (the desktop may start with no shell)
        if sessions.isEmpty, !onDesktop, let d = Distro.preferred { sessions = [makeSession(d)] }
        selected = max(0, min(UserDefaults.standard.integer(forKey: "selected"), sessions.count - 1))
        persist()
        if ProcessInfo.processInfo.arguments.contains("-shots") { Tour.run(self) }
        if let mode = args.first(where: { ["-demo", "-distros", "-accel", "-accel2"].contains($0) }) {
            DistroTest.run(self, mode: mode)
        }
        #if DEBUG
        if args.contains("-closetest") { CloseTest.run(.debian) }
        if args.contains("-keytest") { KeyTest.run(self) }
        if args.contains("-showcase") { Showcase.run(self) }
        #endif
    }

    /// A new tab runs in the accelerated engine when Settings › Accelerated engine is on.
    private func makeSession(_ d: Distro) -> Session {
        Session(accelerated: UserDefaults.standard.bool(forKey: "webEngine") && Distro.debian.installed, distro: d)
    }

    /// A new tab: in `d`, or the default distribution.
    func newSession(_ d: Distro? = nil) {
        guard let d = d ?? Distro.preferred else { return }
        sessions.append(makeSession(d))
        selected = sessions.count - 1
        persist()
    }

    /// Closes a tab. The usual view always keeps one (the default distribution's); the desktop
    /// may have none (keepOne false).
    func close(_ s: Session, keepOne: Bool = true) {
        guard let i = sessions.firstIndex(where: { $0 === s }) else { return }
        s.close()
        sessions.remove(at: i)
        if keepOne, sessions.isEmpty, let d = Distro.preferred { sessions = [makeSession(d)] }   // (the default distribution's)
        selected = max(0, min(selected, sessions.count - 1))
        persist()
    }

    /// The tab `d` places to the right (or left), wrapping around.
    func selectNext(_ d: Int) {
        guard !sessions.isEmpty else { return }
        select(((selected + d) % sessions.count + sessions.count) % sessions.count)
    }

    func select(_ i: Int) {
        selected = i
        UserDefaults.standard.set(i, forKey: "selected")
    }

    private func persist() {
        UserDefaults.standard.set(sessions.map(\.id), forKey: Store.idsKey)
        UserDefaults.standard.set(sessions.filter(\.accelerated).map(\.id), forKey: Store.fastKey)
        UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: sessions.filter { !$0.distro.builtIn }.map { ($0.id, $0.distro.id) }), forKey: Store.distroKey)
        UserDefaults.standard.set(selected, forKey: "selected")
    }

    /// The app goes to the background: every idle shell is saved, so it comes back even if
    /// iOS ends the app.
    func saveAll() {
        let task = BackgroundTime("Save terminals")
        let list = sessions, all = DispatchGroup()
        all.enter()
        WebEngine.shared.save { all.leave() }                      // (the ⚡ tabs share one engine)
        DispatchQueue.global(qos: .userInitiated).async(group: all) { for s in list where !s.accelerated { s.save() } }
        all.notify(queue: .main) { task.end() }
    }

    /// A file shared with LxTerm (share sheet, Files' "Open in"): copied into the shared
    /// folder, /root/Files in every shell; the shown terminal says where it is.
    func receive(_ url: URL) {
        guard url.isFileURL else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        let dir = SharedFiles.shared.root
        var dest = dir.appendingPathComponent(url.lastPathComponent)
        if url.standardizedFileURL.path.hasPrefix(dir.standardizedFileURL.path) { dest = url }   // already there
        else {
            var n = 2
            let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
            while fm.fileExists(atPath: dest.path) {
                dest = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
                n += 1
            }
            do { try fm.copyItem(at: url, to: dest) } catch {
                current?.notice(String(localized: "Could not copy the file: \(error.localizedDescription)"))
                return
            }
        }
        current?.notice(String(localized: "File received: /root/Files/\(dest.lastPathComponent)"))
    }

    /// Erases Debian and unpacks it again (Settings › Reset).
    func reset() {
        for s in sessions { s.close() }
        endServices { $0.distro.builtIn }
        sessions = []
        Distro.discard(Store.rootDir)
        try? FileManager.default.removeItem(at: Store.sessionsDir)
        try? FileManager.default.createDirectory(at: Store.sessionsDir, withIntermediateDirectories: true)
        UserDefaults.standard.removeObject(forKey: Store.idsKey)
        UserDefaults.standard.removeObject(forKey: Store.fastKey)
        WebEngine.resetRoot()
        Distro.debianRemoved = false
        unpack()
    }

    /// Repair: its tabs close (without a new one in it meanwhile) and a fresh copy is
    /// installed that keeps /root and /home; with no tab left, one opens when it is done.
    func repair(_ d: Distro) {
        for s in sessions where s.distro == d { s.close() }
        endServices { $0.distro == d }
        sessions.removeAll { $0.distro == d }
        selected = max(0, min(selected, sessions.count - 1))
        persist()
        DistroManager.shared.download(d, keepUserFiles: true)
    }

    /// The default distribution is always an installed one while any is: the first installed
    /// when the chosen one was removed (or none was chosen).
    func fixDefault() {
        if !Distro.named(defaultDistro).installed, let first = Distro.installed.first { defaultDistro = first.id }
    }

    /// After a distribution was removed: its tabs go; with none left, one in the default.
    func distributionsChanged() {
        fixDefault()
        endServices { !$0.distro.installed }
        for s in sessions where !s.distro.installed { s.close() }
        sessions.removeAll { !$0.distro.installed }
        if sessions.isEmpty, let d = Distro.preferred { sessions = [makeSession(d)] }
        selected = max(0, min(selected, sessions.count - 1))
        persist()
    }
}

final class ProgressBox {
    let report: (Double) -> Void
    let want: ((String) -> Bool)?
    init(want: ((String) -> Bool)? = nil, _ r: @escaping (Double) -> Void) { report = r; self.want = want }
}

/// Archives unpacked with their progress (0...1, one report for each percent): nil, or what went wrong.
enum Archives {
    static func untar(_ file: String, _ dir: String, _ progress: @escaping (Double) -> Void) -> String? { run(progress) { lx_unpack(file, dir, $0, $1, $2) } }
    /// Only the entries `want` says yes to (names relative to the folder: "usr/bin/x").
    static func untar(_ file: String, _ dir: String, want: @escaping (String) -> Bool, _ progress: @escaping (Double) -> Void) -> String? {
        run(progress, want) { aoi_untar_gz_some(file, dir, $0, $1, { ctx, name in
            guard let ctx, let name else { return 1 }
            return Unmanaged<ProgressBox>.fromOpaque(ctx).takeUnretainedValue().want?(String(cString: name)) == false ? 0 : 1
        }, $2) }
    }
    static func layer(_ file: String, _ dir: String, hasLower: Bool, _ progress: @escaping (Double) -> Void) -> String? {
        run(progress) { aoi_untar_layer(file, dir, hasLower ? 1 : 0, $0, $1, $2) }
    }
    static func unzip(_ file: String, _ dir: String, _ progress: @escaping (Double) -> Void) -> String? { run(progress) { lx_unzip(file, dir, $0, $1, $2) } }

    private typealias Report = @convention(c) (UnsafeMutableRawPointer?, Double) -> Void
    private static func run(_ progress: @escaping (Double) -> Void, _ want: ((String) -> Bool)? = nil, _ go: (UnsafeMutablePointer<UInt>, Report, UnsafeMutableRawPointer) -> UnsafePointer<CChar>?) -> String? {
        var last = -1
        let box = Unmanaged.passRetained(ProgressBox(want: want) { f in
            let n = Int(f * 100)
            if n > last { last = n; progress(min(1, f)) }
        })
        defer { box.release() }
        var files: UInt = 0
        return go(&files, { ctx, f in
            if let ctx { Unmanaged<ProgressBox>.fromOpaque(ctx).takeUnretainedValue().report(f) }
        }, box.toOpaque()).map { String(cString: $0) }
    }
}

/// While a command runs in a tab (its foreground program is not the shell), the screen does
/// not lock by itself: iOS pauses an app it does not show, so a dnf install or a build would
/// stop halfway. At the prompt the usual auto-lock is back. Settings › Keep screen on.
@MainActor
final class Awake {
    static let shared = Awake()
    private var timer: Timer?
    private weak var store: Store?

    func start(_ s: Store) {
        store = s
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            Task { @MainActor in Awake.shared.check() }
        }
    }

    private func check() {
        let on = UserDefaults.standard.object(forKey: "keepAwake") as? Bool ?? true
        let busy = on && ((store?.sessions.contains { $0.runningProgram } ?? false) || VSCode.shared.starting || CodexAgent.shared.working
                          || Desktop.shared.isOpening || !ProgramManager.shared.downloading.isEmpty || !LinuxAppStore.shared.progress.isEmpty)
        if UIApplication.shared.isIdleTimerDisabled != busy { UIApplication.shared.isIdleTimerDisabled = busy }
    }
}
