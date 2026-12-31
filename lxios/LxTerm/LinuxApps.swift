import CryptoKit
import Foundation
import SwiftUI
import UIKit

/// Linux apps with windows, ready-made (tools/linux-apps.py, CI): their Debian packages
/// installed in CI and packed, one archive per app plus x-base (the X server, window manager
/// and noVNC every app needs), published on a GitHub release and pinned here by SHA-256
/// (linuxapps.json). apt in the interpreter took hours on a phone; iOS downloads these and
/// they are unpacked natively, as Programs are, in a minute or two. The packages' dpkg
/// records come inside (var/lib/pocketdistro/dpkg/ID.status) and are merged into
/// /var/lib/dpkg/status, so apt knows them (updates, removal) and pocket-x installs nothing.
@MainActor final class LinuxAppStore: ObservableObject {
    static let shared = LinuxAppStore()

    struct Archive: Decodable, Sendable { let sha256: String; let size: Int64; let unpacked: Int64?; let packages: [String] }
    struct Manifest: Decodable { let tag: String?; let base: Archive; let apps: [String: Archive] }

    let manifest: Manifest? = {
        guard let u = Bundle.main.url(forResource: "linuxapps", withExtension: "json"), let d = try? Data(contentsOf: u) else { return nil }
        return try? JSONDecoder().decode(Manifest.self, from: d)
    }()

    @Published private(set) var progress: [String: Double] = [:]  // app id (thonny) -> 0..1
    @Published var failure: String?
    private var tasks: [String: Task<Bool, Never>] = [:]

    private func url(_ id: String) -> URL? {
        URL(string: "https://github.com/pocketdistro/pocketdistro/releases/download/\(manifest?.tag ?? "linux-apps-1")/\(id).tar.gz")
    }

    /// There is a ready-made archive for it (else pocket-x installs it with apt).
    func ready(_ id: String) -> Bool { manifest?.apps[id] != nil }

    /// The X server, window manager and noVNC every window needs.
    var hasBase: Bool { has(Distro.debian.root, "x-base") }
    var baseMegabytes: Int { Int(((manifest?.base.size ?? 0) + 999_999) / 1_000_000) }
    func installBase() async -> Bool { hasBase ? true : await install("x-base") && hasBase }

    private func has(_ root: URL, _ id: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent("var/lib/pocketdistro/dpkg/\(id).status").path)
            && !FileManager.default.fileExists(atPath: LinuxAppStore.partialFile(root, id).path)
    }

    /// Megabytes to download for it (x-base too the first time).
    func megabytes(_ id: String, _ d: Distro) -> Int {
        guard let m = manifest, let a = m.apps[id] else { return 0 }
        let b = has(d.root, "x-base") ? 0 : m.base.size
        return Int((a.size + b + 999_999) / 1_000_000)
    }

    /// Downloads and unpacks it (and x-base) into Debian, whose packages they are: true when it is installed.
    func install(_ id: String) async -> Bool {
        guard Distro.debian.installed else { failure = String(localized: "Programs with windows run in Debian. Add it in Settings › Distributions."); return false }
        guard tasks[id] == nil else { return false }
        let t = Task { await get(id, into: .debian) }
        tasks[id] = t
        let ok = await t.value
        tasks[id] = nil
        ProgramManager.shared.changed()
        return ok
    }

    func cancel(_ id: String) { tasks[id]?.cancel() }

    private func get(_ id: String, into d: Distro, again: Bool = false) async -> Bool {
        guard let m = manifest, let app = id == "x-base" ? m.base : m.apps[id], progress[id] == nil else { return false }
        var parts: [(String, Archive)] = []
        if again { parts.append(("x-base", m.base)) } else if !has(d.root, "x-base") { parts.append(("x-base", m.base)) }
        if id != "x-base" { parts.append((id, app)) }
        let total = Double(parts.reduce(Int64(0)) { $0 + $1.1.size })
        var before = 0.0
        progress[id] = 0
        defer { progress[id] = nil }
        do {
            try ProgramInstaller.needSpace(parts.reduce(Int64(0)) { $0 + $1.1.size + ($1.1.unpacked ?? 4 * $1.1.size) })
            for (pid, a) in parts {
                guard let u = url(pid) else { throw ProgramInstaller.Failure.http(0) }
                let start = before
                // (each archive's share of the bar: 7 parts of 10 its download, 3 its unpacking)
                let report: @Sendable (Double) -> Void = { f in
                    let now = (start + f * Double(a.size)) / total
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { if let was = LinuxAppStore.shared.progress[id], now > was { LinuxAppStore.shared.progress[id] = now } }
                    }
                }
                let file = try await ProgramInstaller.Downloader.shared.get(u, size: a.size) { report(0.7 * $0) }
                defer { ProgramInstaller.Downloader.shared.forget(u) }   // (kept only if the app is ended before it is unpacked)
                if Task.isCancelled { try? FileManager.default.removeItem(at: file); throw CancellationError() }
                let root = d.root
                let bg = BackgroundTime("linux-app"); defer { bg.end() }   // (for the unpacking only: the download goes on without the app)
                try await Pause.work { try LinuxAppStore.unpack(file, a, pid, into: root, again: again) { report(0.7 + 0.3 * $0) } }
                before += Double(a.size)
                progress[id] = before / total
            }
            return true
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
            return false
        }
    }

    /// One archive at a time: two apps got at once wrote over each other's dpkg records, and
    /// pocket-x then installed the one that had lost its records again, with apt.
    nonisolated private static let turn = NSLock()

    /// The records of installed ready-made apps that dpkg does not have (lost as above, or apt
    /// was cut off in the middle) are put back. Before each start; nothing to do almost always.
    nonisolated static func repair(_ id: String, _ root: URL) {
        guard turn.try() else { return }                           // (one is being unpacked: this is called where a wait would freeze the app)
        defer { turn.unlock() }
        for part in ["x-base", id] { try? mergeStatus(root, part, missingOnly: true) }
    }

    /// GIMP asks its 150 plug-ins one by one what they do when it starts for the first time: minutes
    /// here. Their answers come with the app (tools/gimp-pluginrc.sh; GIMP itself asks again
    /// those whose file is another one), and its welcome, wider than a phone, stays away.
    static func prepareGimp(_ root: URL) {
        let fm = FileManager.default, dir = root.appendingPathComponent("root/.config/GIMP/3.0", isDirectory: true)
        let list = dir.appendingPathComponent("pluginrc"), rc = dir.appendingPathComponent("gimprc")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: list.path), let ours = Bundle.main.url(forResource: "gimp-pluginrc", withExtension: "txt") { try? fm.copyItem(at: ours, to: list) }
        if !fm.fileExists(atPath: rc.path) { try? Data("(prev-language \"C.UTF-8\")\n(config-version \"3.0.4\")\n(show-welcome-dialog no)\n".utf8).write(to: rc) }   // (without the language it was last asked in, GIMP asks them all again)
    }

    // MARK: damaged ones

    /// Up to build 135 two archives unpacked at the same time (a program and a Linux app, say) could
    /// write into each other's files; one damaged package list and apt refuses everything. Looked
    /// for once: files that are not what their package says are got again.
    func checkOnce() {
        let key = "linuxAppsChecked", d = Distro.debian
        guard !UserDefaults.standard.bool(forKey: key), d.installed, let m = manifest else { return }
        let here = m.apps.filter { has(d.root, $0.key) }
        guard !here.isEmpty else { UserDefaults.standard.set(true, forKey: key); return }
        let root = d.root, base = m.base.packages, ours = here.values.reduce(into: Set(base)) { $0.formUnion($1.packages) }
        Task {
            guard let bad = try? await Pause.work({ LinuxAppStore.damaged(root, ours) }) else { return }
            var all = true
            let baseBad = !bad.isDisjoint(with: base)
            for (id, a) in here where baseBad || !bad.isDisjoint(with: a.packages) {
                Diagnostics.note("linux app \(id): damaged files, got again")
                if !(await get(id, into: d, again: true)) { all = false }   // (no network: at the next start)
            }
            if all { UserDefaults.standard.set(true, forKey: key) }
            ProgramManager.shared.changed()
        }
    }

    /// Packages with a broken file list, or a file that differs from the package's own checksum.
    nonisolated static func damaged(_ root: URL, _ ours: Set<String>) -> Set<String> {
        let info = root.appendingPathComponent("var/lib/dpkg/info")
        var bad = Set<String>()
        for r in (try? FileManager.default.contentsOfDirectory(atPath: info.path)) ?? [] {
            let pkg = (r as NSString).deletingPathExtension.components(separatedBy: ":")[0]
            if bad.contains(pkg) || !ours.contains(pkg) { continue }
            autoreleasepool {
                guard r.hasSuffix(".list") || r.hasSuffix(".md5sums"), let raw = try? Data(contentsOf: info.appendingPathComponent(r)), !raw.isEmpty else { return }
                guard raw.last == 10, let t = String(data: raw, encoding: .utf8) else { bad.insert(pkg); return }
                for l in t.split(separator: "\n", omittingEmptySubsequences: false).dropLast() {
                    if r.hasSuffix(".list") {
                        if !l.hasPrefix("/") { bad.insert(pkg); return }
                        continue
                    }
                    let sum = l.prefix(32), path = l.dropFirst(34)
                    guard sum.count == 32, !path.isEmpty, sum.allSatisfy(\.isHexDigit) else { bad.insert(pkg); return }
                    autoreleasepool {
                        // (left out of the archives, or taken away by the person: not damaged)
                        guard let f = try? Data(contentsOf: LinuxPath.host(.debian, "/" + path), options: .mappedIfSafe) else { return }
                        if Insecure.MD5.hash(data: f).map({ String(format: "%02x", $0) }).joined() != sum { bad.insert(pkg) }
                    }
                    if bad.contains(pkg) { return }
                }
            }
        }
        return bad
    }

    // MARK: taking one away

    @Published private(set) var removing = Set<String>()

    /// Its packages go, except those another program uses; what the person made with it stays.
    func remove(_ l: Launcher, _ store: Store) {
        let id = l.short, d = Distro.debian
        OpeningTimes.forget(l.id)
        guard d.installed, !removing.contains(id) else { return }
        guard let m = manifest, let app = m.apps[id], has(d.root, id) else {   // (installed with apt: apt takes it away)
            if let p = l.packages { store.run("apt-get remove -y \(p)", in: d) }
            return
        }
        let others = m.apps.filter { $0.key != id && has(d.root, $0.key) }
        var gone = Set(app.packages), parts = [id]
        for o in others.values { gone.subtract(o.packages) }
        if others.isEmpty { gone.formUnion(m.base.packages); parts.append("x-base") }   // (the last one: the display goes too)
        removing.insert(id)
        let root = d.root, set = gone, list = parts
        Task {
            let e: String? = await { do { try await Pause.work { try LinuxAppStore.takeAway(set, list, root) }; return nil } catch { return error.localizedDescription } }()
            if let e { failure = e }
            removing.remove(id)
            ProgramManager.shared.changed()
        }
    }

    /// What dpkg would do, done by the app: the packages' files, their records, then folders
    /// left empty. A package that one which stays depends on stays as well.
    nonisolated static func takeAway(_ packages: Set<String>, _ parts: [String], _ root: URL) throws {
        turn.lock(); defer { turn.unlock() }
        let fm = FileManager.default
        let status = root.appendingPathComponent("var/lib/dpkg/status"), info = root.appendingPathComponent("var/lib/dpkg/info")
        struct Pkg { let name: String; let text: String; let needs: Set<String>; let gives: Set<String> }
        func names(_ s: String) -> Set<String> {                   // "a (>= 1) | b:any, c" -> a, b, c
            Set(s.split(whereSeparator: { ",|".contains($0) }).compactMap { $0.split(whereSeparator: { " (:\n".contains($0) }).first.map(String.init) })
        }
        let all: [Pkg] = try String(contentsOf: status, encoding: .isoLatin1).components(separatedBy: "\n\n").compactMap { raw in
            let s = raw.trimmingCharacters(in: .newlines)
            var f: [String: String] = [:]
            for l in s.split(separator: "\n") where !l.hasPrefix(" ") {
                if let c = l.firstIndex(of: ":") { f[String(l[..<c])] = String(l[l.index(after: c)...]).trimmingCharacters(in: .whitespaces) }
            }
            guard let n = f["Package"] else { return nil }
            return Pkg(name: n, text: s, needs: names((f["Depends"] ?? "") + "," + (f["Pre-Depends"] ?? "")), gives: names(f["Provides"] ?? "").union([n]))
        }
        // (what was there before the first ready-made app: installed with apt by the person)
        var gone = packages.subtracting(((try? String(contentsOf: hadFile(root), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init))
        while true {
            let needed = all.filter { !gone.contains($0.name) }.reduce(into: Set<String>()) { $0.formUnion($1.needs) }
            let keep = Set(all.filter { gone.contains($0.name) && !$0.gives.isDisjoint(with: needed) }.map(\.name))
            if keep.isEmpty { break }
            gone.subtract(keep)
        }
        // the records first: cut off in the middle, some files are left over, not a package without them
        let left = all.filter { !gone.contains($0.name) }.map(\.text).joined(separator: "\n\n") + "\n"
        let tmp = status.deletingLastPathComponent().appendingPathComponent("status.pocketdistro-new")
        try (left.data(using: .isoLatin1) ?? Data(left.utf8)).write(to: tmp)
        _ = try fm.replaceItemAt(status, withItemAt: tmp)
        for p in parts { try? fm.removeItem(at: root.appendingPathComponent("var/lib/pocketdistro/dpkg/\(p).status")) }

        let records = (try? fm.contentsOfDirectory(atPath: info.path)) ?? []
        var stay = Set<String>(), files = Set<String>(), mine: [String] = []
        for r in records {
            let pkg = (r as NSString).deletingPathExtension.components(separatedBy: ":")[0]
            if gone.contains(pkg) { mine.append(r) }
            guard r.hasSuffix(".list"), let t = try? String(contentsOf: info.appendingPathComponent(r), encoding: .utf8) else { continue }
            let paths = t.split(separator: "\n").map(String.init)
            if gone.contains(pkg) { files.formUnion(paths) } else { stay.formUnion(paths) }
        }
        if parts.contains("x-base") {                              // (these came as files only)
            for p in ["usr/share/novnc", "usr/bin/websockify", "usr/lib/python3/dist-packages/websockify"] { try? fm.removeItem(at: root.appendingPathComponent(p)) }
        }
        var folders: [String] = []
        for p in files.subtracting(stay) where p.count > 1 && p != "/." && !p.hasPrefix("/root/") && !p.hasPrefix("/home/") {
            let u = LinuxPath.host(.debian, p, followLast: false)
            guard let kind = (try? fm.attributesOfItem(atPath: u.path))?[.type] as? FileAttributeType else { continue }
            if kind == .typeDirectory { folders.append(u.path) } else { try? fm.removeItem(at: u) }
        }
        for f in folders.sorted(by: { $0.count > $1.count }) { rmdir(f) }   // (only when empty)
        for r in mine { try? fm.removeItem(at: info.appendingPathComponent(r)) }
        fm.createFile(atPath: root.appendingPathComponent("var/lib/pocketdistro/post-needed").path, contents: Data())
    }

    nonisolated private static func unpack(_ file: URL, _ a: Archive, _ id: String, into root: URL, again: Bool, _ progress: @escaping (Double) -> Void) throws {
        defer { try? FileManager.default.removeItem(at: file) }
        turn.lock(); defer { turn.unlock() }
        if !again, id == "x-base", FileManager.default.fileExists(atPath: root.appendingPathComponent("var/lib/pocketdistro/dpkg/x-base.status").path),
           !FileManager.default.fileExists(atPath: partialFile(root, id).path) { return }   // (another app brought it meanwhile)
        guard try Distro.sha256(file) == "sha256:" + a.sha256 else { throw ProgramInstaller.Failure.checksum }
        let before = again ? [] : installedPackages(root)
        // (cut off from here on, it is not installed: got again, not patched up with apt)
        let partial = partialFile(root, id)
        try? FileManager.default.createDirectory(at: partial.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: partial.path, contents: nil)
        let mine = again ? Newer() : try newer(file, a, id, root, before)
        if !mine.packages.isEmpty { Diagnostics.note("linux app \(id): \(mine.packages.count) newer packages stay") }
        try keepAccounts(root)
        let failed = mine.packages.isEmpty ? Archives.untar(file.path, root.path, progress)
            : Archives.untar(file.path, root.path, want: { !mine.paths.contains($0) }, progress)
        try accountsBack(root)
        if let e = failed { throw ProgramInstaller.Failure.unpack(e) }
        if !before.isEmpty { try keepHad(before, root, id) }
        try mergeStatus(root, id, except: mine.packages)
        try? FileManager.default.removeItem(at: partial)
        // (pocket-x refreshes the caches a set of archives shares: ld.so, GLib schemas, icons)
        FileManager.default.createFile(atPath: root.appendingPathComponent("var/lib/pocketdistro/post-needed").path, contents: Data())
    }

    // MARK: packages the person updated

    /// Packages of an archive that Debian has already in a newer version (`apt upgrade`), and their files in it.
    struct Newer { var packages = Set<String>(); var paths = Set<String>() }

    /// An archive is as old as the app: what `apt upgrade` brought since then stays, files and record.
    /// Except where the new program needs exactly the archive's version of it (parts of one source,
    /// which apt wants alike): then all of them come from the archive, and apt updates them together.
    nonisolated static func newer(_ file: URL, _ a: Archive, _ id: String, _ root: URL, _ before: Set<String>) throws -> Newer {
        guard !before.isDisjoint(with: a.packages) else { return Newer() }
        let fm = FileManager.default, tmp = fm.temporaryDirectory.appendingPathComponent("records-" + UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }
        let info = "var/lib/dpkg/info/", record = "var/lib/pocketdistro/dpkg/\(id).status"
        if let e = Archives.untar(file.path, tmp.path, want: { $0 == record || $0.hasPrefix(info) && $0.hasSuffix(".list") }, { _ in }) { throw ProgramInstaller.Failure.unpack(e) }
        let has = records(root.appendingPathComponent("var/lib/dpkg/status")), brings = records(tmp.appendingPathComponent(record))
        var stay = Set<String>()
        for (n, b) in brings { if let h = has[n], DebianVersion.compare(h.version, b.version) > 0 { stay.insert(n) } }
        while !stay.isEmpty {
            var drop = Set<String>()
            for (y, b) in brings where !stay.contains(y) {         // (one that comes along wants the archive's version of it, exactly)
                for (n, v) in b.exact where stay.contains(n) { if let h = has[n], DebianVersion.compare(v, h.version) != 0 { drop.insert(n) } }
            }
            for n in stay {                                        // (or it wants, exactly, a version of one that is replaced)
                for (y, v) in has[n]?.exact ?? [:] where !stay.contains(y) { if let b = brings[y], DebianVersion.compare(v, b.version) != 0 { drop.insert(n) } }
            }
            if drop.isEmpty { break }
            stay.subtract(drop)
        }
        guard !stay.isEmpty else { return Newer() }
        var paths = Set<String>(), others = Set<String>()
        for r in (try? fm.contentsOfDirectory(atPath: tmp.appendingPathComponent(info).path)) ?? [] {
            let pkg = (r as NSString).deletingPathExtension.components(separatedBy: ":")[0]
            guard let t = try? String(contentsOf: tmp.appendingPathComponent(info + r), encoding: .utf8) else { continue }
            let files = t.split(separator: "\n").map { p -> String in
                let p = String(p.drop { $0 == "/" })
                return ["bin/", "sbin/", "lib/"].contains { p.hasPrefix($0) } ? "usr/" + p : p
            }
            if stay.contains(pkg) { paths.formUnion(files) } else { others.formUnion(files) }
        }
        paths.subtract(others)                                     // (folders, mostly: they are there anyway)
        // (their scripts and lists: whatever of info/ begins with the package's name)
        let kinds = ["list", "md5sums", "preinst", "postinst", "prerm", "postrm", "triggers", "shlibs", "symbols", "conffiles", "config", "templates"]
        for n in stay { for k in kinds { paths.insert("\(info)\(n).\(k)"); paths.insert("\(info)\(n):arm64.\(k)") } }
        return Newer(packages: stay, paths: paths)
    }

    struct Record { let version: String; let exact: [String: String] }   // exact: package -> the one version it depends on

    /// The installed packages in dpkg records, by name.
    nonisolated private static func records(_ file: URL) -> [String: Record] {
        guard let t = try? String(contentsOf: file, encoding: .isoLatin1) else { return [:] }
        var out: [String: Record] = [:]
        for s in t.components(separatedBy: "\n\n") {
            var name = "", version = "", installed = false, exact: [String: String] = [:]
            for l in s.split(separator: "\n") {
                if l.hasPrefix("Package: ") { name = String(l.dropFirst(9)) }
                if l.hasPrefix("Version: ") { version = String(l.dropFirst(9)) }
                if l.hasPrefix("Status: ") { installed = l.hasSuffix(" ok installed") }
                if l.hasPrefix("Depends: ") || l.hasPrefix("Pre-Depends: ") {
                    for d in l.drop(while: { $0 != " " }).split(separator: ",") where !d.contains("|") {
                        let p = d.split(whereSeparator: { " ()".contains($0) }).map(String.init)   // "a:any (= 1)" -> a:any, =, 1
                        if p.count == 3, p[1] == "=" { exact[p[0].components(separatedBy: ":")[0]] = p[2] }
                    }
                }
            }
            if installed, !name.isEmpty { out[name] = Record(version: version, exact: exact) }
        }
        return out
    }

    /// The archives bring the accounts of the machine they were made on. Those of this system stay (users,
    /// passwords, groups the person made); only the ones a package needs and that are missing are added.
    nonisolated private static let accounts = ["passwd", "group", "shadow", "gshadow", "subuid", "subgid"]
    nonisolated private static let machineIDs = ["etc/machine-id", "var/lib/dbus/machine-id"]
    nonisolated private static func saved(_ root: URL) -> URL { root.appendingPathComponent("var/lib/pocketdistro/accounts", isDirectory: true) }

    nonisolated static func merged(_ first: String, _ more: String) -> String {
        var out = first.split(separator: "\n").map(String.init)
        var names = Set(out.compactMap { $0.split(separator: ":", omittingEmptySubsequences: false).first.map(String.init) })
        for l in more.split(separator: "\n") { if let n = l.split(separator: ":", omittingEmptySubsequences: false).first.map(String.init), names.insert(n).inserted { out.append(String(l)) } }
        return out.isEmpty ? "" : out.joined(separator: "\n") + "\n"
    }

    nonisolated static func keepAccounts(_ root: URL) throws {
        let fm = FileManager.default, dir = saved(root)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        func read(_ u: URL) -> String { (try? String(contentsOf: u, encoding: .isoLatin1)) ?? "" }
        for n in accounts {                                        // (one that was cut off left its copy: those count first)
            let t = merged(read(dir.appendingPathComponent(n)), read(root.appendingPathComponent("etc/" + n)))
            if !t.isEmpty { try t.write(to: dir.appendingPathComponent(n), atomically: true, encoding: .isoLatin1) }
        }
        let id = dir.appendingPathComponent("machine-id")
        if read(id).isEmpty {
            let now = read(root.appendingPathComponent(machineIDs[0])).trimmingCharacters(in: .whitespacesAndNewlines)
            let new = now.count == 32 ? now : UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            try (new + "\n").write(to: id, atomically: true, encoding: .isoLatin1)
        }
    }

    nonisolated static func accountsBack(_ root: URL) throws {
        let fm = FileManager.default, dir = saved(root)
        func text(_ u: URL) -> String? { try? String(contentsOf: u, encoding: .isoLatin1) }
        for n in accounts {
            guard let mine = text(dir.appendingPathComponent(n)) else { continue }
            let u = root.appendingPathComponent("etc/" + n), theirs = text(u) ?? ""
            let t = merged(mine, theirs)
            if t != theirs { try Data(t.data(using: .isoLatin1) ?? Data(t.utf8)).write(to: u) }   // (in place: its mode stays)
        }
        if let id = text(dir.appendingPathComponent("machine-id")) {
            for p in machineIDs {
                let u = root.appendingPathComponent(p)
                if (try? fm.attributesOfItem(atPath: u.path))?[.type] as? FileAttributeType == .typeRegular, text(u) != id { try Data(id.utf8).write(to: u) }
            }
        }
        try? fm.removeItem(at: dir)
    }

    nonisolated private static func hadFile(_ root: URL) -> URL { root.appendingPathComponent("var/lib/pocketdistro/had") }
    nonisolated static func partialFile(_ root: URL, _ id: String) -> URL { root.appendingPathComponent("var/lib/pocketdistro/\(id).partial") }

    /// Names of the installed packages in dpkg records.
    nonisolated private static func packages(in file: URL) -> Set<String> {
        guard let t = try? String(contentsOf: file, encoding: .isoLatin1) else { return [] }
        return Set(t.components(separatedBy: "\n\n").compactMap { s in
            let l = s.split(separator: "\n")
            guard l.contains(where: { $0.hasPrefix("Status: ") && $0.hasSuffix(" ok installed") }) else { return nil }
            return l.first { $0.hasPrefix("Package: ") }.map { String($0.dropFirst(9)) }
        })
    }
    nonisolated private static func installedPackages(_ root: URL) -> Set<String> { packages(in: root.appendingPathComponent("var/lib/dpkg/status")) }

    /// Remembers which of this archive's packages the person had already (not those another
    /// ready-made app brought): taking the app away leaves them.
    nonisolated private static func keepHad(_ before: Set<String>, _ root: URL, _ id: String) throws {
        let dir = root.appendingPathComponent("var/lib/pocketdistro/dpkg")
        var had = before.intersection(packages(in: dir.appendingPathComponent(id + ".status")))
        for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasSuffix(".status") && f != id + ".status" {
            had.subtract(packages(in: dir.appendingPathComponent(f)))
        }
        let known = Set(((try? String(contentsOf: hadFile(root), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init))
        if had.isSubset(of: known) { return }
        try Data((known.union(had).sorted().joined(separator: "\n") + "\n").utf8).write(to: hadFile(root))
    }

    /// The archive's dpkg records into /var/lib/dpkg/status: each package's replaces the one
    /// there (same name and architecture), the others are added.
    nonisolated private static func mergeStatus(_ root: URL, _ id: String, missingOnly: Bool = false, except: Set<String> = []) throws {
        let frag = root.appendingPathComponent("var/lib/pocketdistro/dpkg/\(id).status")
        let status = root.appendingPathComponent("var/lib/dpkg/status")
        // (Latin 1: every byte comes back as it was, whatever a package's text is written in)
        guard let add = try? String(contentsOf: frag, encoding: .isoLatin1) else { return }
        let old = FileManager.default.fileExists(atPath: status.path) ? try String(contentsOf: status, encoding: .isoLatin1) : ""
        func key(_ s: Substring) -> String {
            var p = "", a = ""
            for l in s.split(separator: "\n") {
                if l.hasPrefix("Package: ") { p = String(l.dropFirst(9)) }
                if l.hasPrefix("Architecture: ") { a = String(l.dropFirst(14)) }
            }
            return p + ":" + a
        }
        let stanzas = { (t: String) in t.components(separatedBy: "\n\n").map { Substring($0.trimmingCharacters(in: .newlines)) }.filter { !$0.isEmpty } }
        var list = stanzas(old)
        var index: [String: Int] = [:]
        for (i, s) in list.enumerated() { index[key(s)] = i }
        var changed = false
        for s in stanzas(add) {
            if !except.isEmpty, except.contains(String(key(s).split(separator: ":")[0])) { continue }
            if missingOnly, let i = index[key(s)], list[i].contains("\nStatus: install ok installed") || list[i].contains("\nStatus: hold ok installed") { continue }
            changed = true
            if let i = index[key(s)] { list[i] = s } else { index[key(s)] = list.count; list.append(s) }
        }
        guard changed else { return }
        let text = list.joined(separator: "\n\n") + "\n"
        let tmp = status.deletingLastPathComponent().appendingPathComponent("status.pocketdistro-new")
        try (text.data(using: .isoLatin1) ?? Data(text.utf8)).write(to: tmp)
        if FileManager.default.fileExists(atPath: status.path) {
            try? FileManager.default.removeItem(at: status.deletingLastPathComponent().appendingPathComponent("status-old"))
            try? FileManager.default.copyItem(at: status, to: status.deletingLastPathComponent().appendingPathComponent("status-old"))
            _ = try FileManager.default.replaceItemAt(status, withItemAt: tmp)
        } else {
            try FileManager.default.moveItem(at: tmp, to: status)
        }
    }
}

/// Debian's order of versions (deb-version(7)): [epoch:]upstream[-revision], "~" before everything, even the end.
enum DebianVersion {
    static func compare(_ a: String, _ b: String) -> Int {
        let x = parts(a), y = parts(b)
        if x.epoch != y.epoch { return x.epoch < y.epoch ? -1 : 1 }
        let u = compare(x.upstream, y.upstream)
        return u != 0 ? u : compare(x.revision, y.revision)
    }

    private static func parts(_ v: String) -> (epoch: Int, upstream: [UInt8], revision: [UInt8]) {
        var s = Substring(v.trimmingCharacters(in: .whitespaces)), epoch = 0
        if let c = s.firstIndex(of: ":") { epoch = Int(s[..<c]) ?? 0; s = s[s.index(after: c)...] }
        guard let d = s.lastIndex(of: "-") else { return (epoch, Array(s.utf8), []) }
        return (epoch, Array(s[..<d].utf8), Array(s[s.index(after: d)...].utf8))
    }

    private static func compare(_ a: [UInt8], _ b: [UInt8]) -> Int {
        func digit(_ s: [UInt8], _ i: Int) -> Bool { i < s.count && s[i] >= 48 && s[i] <= 57 }
        func order(_ s: [UInt8], _ i: Int) -> Int {
            guard i < s.count, !digit(s, i) else { return 0 }
            let c = Int(s[i])
            return c == 126 ? -1 : (c | 32) >= 97 && (c | 32) <= 122 ? c : c + 256
        }
        var i = 0, j = 0
        while i < a.count || j < b.count {
            while i < a.count && !digit(a, i) || j < b.count && !digit(b, j) {
                let d = order(a, i) - order(b, j)
                if d != 0 { return d < 0 ? -1 : 1 }
                i += 1; j += 1
            }
            while i < a.count, a[i] == 48 { i += 1 }
            while j < b.count, b[j] == 48 { j += 1 }
            var first = 0
            while digit(a, i), digit(b, j) {
                if first == 0 { first = Int(a[i]) - Int(b[j]) }
                i += 1; j += 1
            }
            if digit(a, i) { return 1 }
            if digit(b, j) { return -1 }
            if first != 0 { return first < 0 ? -1 : 1 }
        }
        return 0
    }
}

/// A little time from iOS to finish something when the person leaves the app; given back in time
/// (an app that keeps it is ended by iOS).
@MainActor final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid
    init(_ name: String) { id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in MainActor.assumeIsolated { self?.end() } } }
    func end() { if id != .invalid { UIApplication.shared.endBackgroundTask(id); id = .invalid } }
}

/// What is being downloaded (a program, a Linux app): its name and how far, over the Desktop.
struct DownloadNote: View {
    @ObservedObject private var programs = ProgramManager.shared
    @ObservedObject private var apps = LinuxAppStore.shared
    @ObservedObject private var distros = DistroManager.shared
    @ObservedObject private var network = Online.shared

    var body: some View {
        let all = programs.downloading
        ZStack {
            if let k = all.keys.sorted().first, let f = all[k] {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.circle")
                    VStack(alignment: .leading, spacing: 4) {
                        (network.now ? Text("Getting \(ProgramManager.name(k))…") : Text("Waiting for the internet…")).font(.footnote.weight(.semibold)).lineLimit(1).fixedSize()
                        ProgressView(value: f).frame(width: 180)
                    }
                    Text(verbatim: "\(Int(f * 100))%" + (all.count > 1 ? " +\(all.count - 1)" : "")).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .modifier(PocketGlass(shape: Capsule(), fallback: AnyShapeStyle(.regularMaterial)))
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.3), value: all.isEmpty)
    }
}
