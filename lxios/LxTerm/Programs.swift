import CryptoKit
import Network
import SwiftUI

/// Programs: official Linux arm64 builds of popular programs (programs.json, made and checked
/// by tools/catalog.py), downloaded by iOS itself instead of a package manager running in the
/// interpreter (npm took over an hour for Claude Code on a phone), checked against the SHA-256
/// pinned in the catalog and put unchanged into a distribution: single programs into
/// /usr/local/bin, programs that come as a folder (Node.js, Go) into /opt/pocketdistro/ID with
/// their commands linked into /usr/local/bin. What was put where is recorded in
/// /opt/pocketdistro/installed/ID.json, so Remove takes exactly that away.
struct Program: Decodable, Identifiable {
    struct Variant: Decodable {
        let version: String
        let url: String
        let sha256: String
        let size: Int64
        let format: String                                         // tar.gz, zip, bin
        let upstreamChecksum: Bool
        let bins: [String: String]                                 // command -> path in the archive
        let treeTop: String
        let deps: Deps?
    }
    /// Libraries the program needs from the distribution (Node.js: libatomic), with each package
    /// manager's package for them; installed in a tab of their own when missing.
    struct Deps: Decodable {
        let libs: [String]
        let apt: String?, dnf: String?, zypper: String?, pacman: String?, apk: String?

        func missing(in d: Distro) -> Bool {
            let dirs = ["usr/lib", "usr/lib64", "lib", "lib64", "usr/lib/aarch64-linux-gnu", "lib/aarch64-linux-gnu"]
            return libs.contains { l in !dirs.contains { FileManager.default.fileExists(atPath: d.root.appendingPathComponent("\($0)/\(l)").path) } }
        }

        /// Its package manager's package names for them, or nil.
        func packages(for d: Distro) -> String? {
            switch d.id {
            case "debian", "ubuntu": return apt
            case "fedora", "almalinux", "rocky": return dnf
            case "opensuse": return zypper
            case "arch": return pacman
            case "alpine": return apk
            default: return nil
            }
        }

        /// The command that installs them in d, or nil when its package manager has none.
        func command(for d: Distro) -> String? {
            switch d.id {
            case "debian", "ubuntu": return apt.map { "{ ls /var/lib/apt/lists/*_Packages >/dev/null 2>&1 || apt-get update; } && apt-get install -y \($0)" }
            case "fedora", "almalinux", "rocky": return dnf.map { "dnf install -y \($0)" }
            case "opensuse": return zypper.map { "zypper -n install \($0)" }
            case "arch": return pacman.map { "pacman -S --noconfirm --needed \($0)" }
            case "alpine": return apk.map { "apk add \($0)" }
            default: return nil
            }
        }
    }
    let id: String
    let name: String
    let category: String
    let description: String
    /// In the person's language.
    var about: String { String(localized: String.LocalizationValue(description)) }
    let homepage: String
    let tree: Bool
    /// Set for it by a wrapper in /usr/local/bin (the program itself stays unchanged in
    /// /opt/pocketdistro/ID): Claude Code's DISABLE_AUTOUPDATER, so the build stays the one
    /// whose AOT table the app carries; its updates come with Pocket Distro's.
    let env: [String: String]?
    /// A step the program needs after it is put in place, run once in a tab of its own:
    /// rustup's installer, which then downloads Rust itself (cargo, rustc).
    struct Setup: Decodable {
        let command: String
        let creates: String                                        // guest path; there = done
    }
    let setup: Setup?
    /// Raised when the same version is installed differently (Node.js: npm from bin/; Codex:
    /// its full package): installs from before show Update.
    let rev: Int?
    /// It runs but not well enough yet in the interpreter (the programs test): shown as such.
    let experimental: Bool?
    let variants: [String: Variant]

    /// Alpine is built on musl; the others on glibc. Static builds ("any") run on both.
    func variant(for d: Distro) -> Variant? {
        d.id == "alpine" ? (variants["musl"] ?? variants["any"]) : (variants["glibc"] ?? variants["any"])
    }

    var host: String {
        guard let v = variants.values.first, let h = URL(string: v.url)?.host else { return "" }
        return h.replacingOccurrences(of: "www.", with: "")
    }

    static let all: [Program] = {
        struct Catalog: Decodable { let programs: [Program] }
        guard let u = Bundle.main.url(forResource: "programs", withExtension: "json"),
              let d = try? Data(contentsOf: u), let c = try? JSONDecoder().decode(Catalog.self, from: d) else { return [] }
        return c.programs
    }()

    static let categories: [(String, LocalizedStringKey)] = [
        ("ai", "AI coding"), ("lang", "Languages and runtimes"), ("dev", "Developer tools"),
        ("cli", "Terminal tools"), ("edit", "Editors and terminal"),
    ]

    /// The distribution it goes into: VS Code's window looks for it in Debian.
    func place(_ d: Distro) -> Distro { id == "code-server" ? .debian : d }
}

/// What Programs put into a distribution (ROOT/opt/pocketdistro/installed/ID.json).
struct InstalledProgram: Codable {
    let version: String
    let files: [String]                                            // guest paths, removed by Remove
    var wrapped: Bool? = nil                                       // installed with its env wrapper
    var rev: Int? = nil                                            // Program.rev it was installed with

    /// The same build, installed the way the catalog asks now (an install from before the
    /// wrapper shows Update, so Claude Code stops updating itself away from its table).
    func current(_ p: Program, _ v: Program.Variant) -> Bool {
        version == v.version && (p.env == nil || wrapped == true) && (rev ?? 0) == (p.rev ?? 0)
    }
}

enum ProgramInstaller {
    enum Failure: LocalizedError {
        case http(Int), checksum, unpack(String), missing(String), space(Int64), offline
        var errorDescription: String? {
            switch self {
            case .http(let c): return String(localized: "The download failed (HTTP \(c)).")
            case .offline: return String(localized: "There is no internet connection. Connect and try again.")
            case .checksum: return String(localized: "The checksum of the download does not match: it was not used. Try again.")
            case .unpack(let e): return String(localized: "Could not unpack the download: \(e)")
            case .space(let n): return String(localized: "There is not enough free space on this device: \(ByteCountFormatter.string(fromByteCount: n, countStyle: .file)) is needed.")
            case .missing(let b): return String(localized: "\(b) is not in the download.")
            }
        }
    }

    /// Before a download: room for it and for what comes out of it (cut off in the middle, files are left broken).
    static func needSpace(_ n: Int64) throws {
        let need = n + 300_000_000                                 // (iOS and Linux need some to work with)
        func short() -> Bool {
            var u = Store.rootDir.deletingLastPathComponent()
            u.removeAllCachedResourceValues()
            let free = try? u.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
            return free.map { $0 > 0 && $0 < need } ?? false
        }
        guard short() else { return }
        if !Thread.isMainThread { Distro.binEmptied() }            // (what was just deleted gives its room back first)
        if short() { throw Failure.space(need) }
    }

    static func recordURL(_ root: URL, _ id: String) -> URL {
        root.appendingPathComponent("opt/pocketdistro/installed/\(id).json")
    }

    static func installed(_ p: Program, in d: Distro) -> InstalledProgram? {
        guard let data = try? Data(contentsOf: recordURL(d.root, p.id)) else { return nil }
        return try? JSONDecoder().decode(InstalledProgram.self, from: data)
    }

    /// Downloads in iOS's background session: they go on while the app is in the background
    /// (the files are big: Claude Code is ~70 MB) and report their progress (the async
    /// URLSession API reports none).
    final class Downloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        static let shared = Downloader()
        private struct Job { let done: CheckedContinuation<URL, Error>; let progress: @Sendable (Double) -> Void; let size: Int64 }
        private struct Key: Hashable { let session: ObjectIdentifier; let task: Int }
        private var jobs: [Key: Job] = [:]
        private let lock = NSLock()
        // (both made at once, by the one static let: a lazy one could be made twice by two installs)
        private var session: URLSession!
        private var direct: URLSession!
        // A background download goes on when iOS has ended the app, and its file comes at the next
        // start, when nobody waits for it any more. Those are kept here until they are asked for
        // again; so is one that was being unpacked when the app was ended.
        private let kept = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("downloads", isDirectory: true)
        private var ended = Set<Int>()                             // (tasks of an earlier run that failed)
        override private init() {
            super.init()
            let fm = FileManager.default, tmp = fm.temporaryDirectory
            for n in (try? fm.contentsOfDirectory(atPath: tmp.path)) ?? [] where n.hasPrefix("program-dl-") { try? fm.removeItem(at: tmp.appendingPathComponent(n)) }
            try? fm.createDirectory(at: kept, withIntermediateDirectories: true)
            for n in (try? fm.contentsOfDirectory(atPath: kept.path)) ?? [] {
                let u = kept.appendingPathComponent(n)             // (its age is that of its name's last change: when it was kept)
                if let t = try? u.resourceValues(forKeys: [.attributeModificationDateKey]).attributeModificationDate, t.timeIntervalSinceNow < -3 * 86400 { try? fm.removeItem(at: u) }
            }
            let c = URLSessionConfiguration.background(withIdentifier: "com.heyobi.lxterm.programs")
            c.isDiscretionary = false
            c.sessionSendsLaunchEvents = false
            session = URLSession(configuration: c, delegate: self, delegateQueue: nil)
            direct = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        }

        func keptFile(_ url: URL) -> URL {
            kept.appendingPathComponent(SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined())
        }

        /// It is unpacked, or of no use: not kept any longer.
        func forget(_ url: URL) { try? FileManager.default.removeItem(at: keptFile(url)) }

        /// Another name for the same file (no copy, no room).
        private func link(_ from: URL, _ to: URL) throws {
            do { try FileManager.default.linkItem(at: from, to: to) } catch { try FileManager.default.copyItem(at: from, to: to) }
        }
        private func fresh() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("program-dl-" + UUID().uuidString) }

        /// The file, if an earlier run of the app got it. (With the lock held.)
        private func claim(_ url: URL, _ size: Int64) -> URL? {
            let k = keptFile(url)
            guard let n = (try? FileManager.default.attributesOfItem(atPath: k.path))?[.size] as? Int64 else { return nil }
            let u = fresh()
            guard n > 0, size == 0 || n == size, (try? link(k, u)) != nil else { try? FileManager.default.removeItem(at: k); return nil }
            return u
        }
        private func claimed(_ url: URL, _ size: Int64) -> URL? { lock.lock(); defer { lock.unlock() }; return claim(url, size) }

        func get(_ url: URL, size: Int64, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
            if let f = claimed(url, size) { progress(1); return f }
            guard await Online.reachable() else { throw Failure.offline }   // (iOS's download service would wait for it without a word)
            do { return try await get(url, by: session, size, progress) } catch {
                // iOS's download service itself can fail ("unknown error", seen in CI): the app gets the file then.
                if Task.isCancelled || error is Failure || [.cancelled, .notConnectedToInternet, .dataNotAllowed].contains((error as? URLError)?.code) { throw error }
                Diagnostics.note("download: \((error as NSError).domain) \((error as NSError).code), tried again directly")
                return try await get(url, by: direct, size, progress)
            }
        }

        private func get(_ url: URL, by session: URLSession, _ size: Int64, _ progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
            // (one that an earlier run of the app began goes on, instead of a second one)
            let begun = await session.allTasks.compactMap { $0 as? URLSessionDownloadTask }.filter { $0.originalRequest?.url == url && $0.state == .running }
            let task = adopted(begun, session) ?? session.downloadTask(with: url)
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { c in
                    let key = Key(session: ObjectIdentifier(session), task: task.taskIdentifier)
                    lock.lock()
                    if let f = claim(url, size) {                  // (it arrived just now)
                        lock.unlock(); task.cancel(); progress(1); c.resume(returning: f); return
                    }
                    if ended.contains(task.taskIdentifier), begun.contains(task) { lock.unlock(); c.resume(throwing: URLError(.networkConnectionLost)); return }
                    jobs[key] = Job(done: c, progress: progress, size: size)
                    lock.unlock()
                    task.resume()
                }
            } onCancel: { task.cancel() }
        }

        /// One of them that nobody waits for.
        private func adopted(_ begun: [URLSessionDownloadTask], _ s: URLSession) -> URLSessionDownloadTask? {
            lock.lock(); defer { lock.unlock() }
            return begun.first { jobs[Key(session: ObjectIdentifier(s), task: $0.taskIdentifier)] == nil && !ended.contains($0.taskIdentifier) }
        }


        func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten w: Int64, totalBytesExpectedToWrite e: Int64) {
            lock.lock(); let j = jobs[Key(session: ObjectIdentifier(s), task: t.taskIdentifier)]; lock.unlock()
            guard let j else { return }
            let total = e > 0 ? e : j.size
            if total > 0 { j.progress(min(1, Double(w) / Double(total))) }
        }

        func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            let code = (t.response as? HTTPURLResponse)?.statusCode ?? 0, file = fresh()
            lock.lock()
            let j = jobs.removeValue(forKey: Key(session: ObjectIdentifier(s), task: t.taskIdentifier))
            let r: Result<URL, Error> = Result {
                guard code == 200 else { throw Failure.http(code) }
                guard let url = t.originalRequest?.url else { throw Failure.http(0) }
                let k = keptFile(url)
                try? FileManager.default.removeItem(at: k)
                try FileManager.default.moveItem(at: location, to: k)
                if j != nil { try link(k, file) } else { Diagnostics.note("download: one that ended without the app is kept") }
                return file
            }
            lock.unlock()
            j?.done.resume(with: r)
        }

        func urlSession(_ s: URLSession, task t: URLSessionTask, didCompleteWithError error: Error?) {
            guard let error else { return }
            lock.lock()
            let j = jobs.removeValue(forKey: Key(session: ObjectIdentifier(s), task: t.taskIdentifier))
            if j == nil, s === session { ended.insert(t.taskIdentifier) }
            lock.unlock()
            j?.done.resume(throwing: error)
        }
    }

    static func install(_ p: Program, _ v: Program.Variant, into d: Distro, progress: @escaping @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("program-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        guard let url = URL(string: v.url) else { throw Failure.http(0) }
        try needSpace(v.format == "tar.gz" || v.format == "zip" ? v.size * 5 : v.size)
        let tmp = try await Downloader.shared.get(url, size: v.size) { progress(0.75 * $0) }
        defer { Downloader.shared.forget(url) }                    // (kept only if the app is ended before it is unpacked)
        let bg = await BackgroundTime("program")                    // (unpacking: a little time in the background)
        defer { Task { @MainActor in bg.end() } }
        let file = work.appendingPathComponent("download")
        try fm.moveItem(at: tmp, to: file)
        guard try Distro.sha256(file) == "sha256:" + v.sha256 else { throw Failure.checksum }

        let x = work.appendingPathComponent("x", isDirectory: true)
        try fm.createDirectory(at: x, withIntermediateDirectories: true)
        progress(0.77)
        switch v.format {
        case "tar.gz": if let e = Archives.untar(file.path, x.path, { progress(0.77 + 0.2 * $0) }) { throw Failure.unpack(e) }
        case "zip": if let e = Archives.unzip(file.path, x.path, { progress(0.77 + 0.2 * $0) }) { throw Failure.unpack(e) }
        default: try fm.moveItem(at: file, to: x.appendingPathComponent(v.bins.values.first ?? p.id))
        }
        progress(0.98)
        try Task.checkCancellation()                               // (from here on it is not stopped)

        let root = d.root
        let kept = p.id == "node" ? npmPackages(root, work) : nil
        try? remove(p, from: d)                                    // (an update replaces the old files)
        let bin = root.appendingPathComponent("usr/local/bin", isDirectory: true)
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        var files: [String] = []
        if p.tree {
            let opt = root.appendingPathComponent("opt/pocketdistro", isDirectory: true)
            try fm.createDirectory(at: opt, withIntermediateDirectories: true)
            let dest = opt.appendingPathComponent(p.id, isDirectory: true)
            try? fm.removeItem(at: dest)
            try fm.moveItem(at: v.treeTop.isEmpty ? x : x.appendingPathComponent(v.treeTop), to: dest)
            files.append("/opt/pocketdistro/\(p.id)")
            if let kept { putBack(kept, dest) }
            for (cmd, rel) in v.bins.sorted(by: { $0.key < $1.key }) {
                let inside = v.treeTop.isEmpty ? rel : String(rel.dropFirst(v.treeTop.count + 1))
                guard fm.fileExists(atPath: dest.appendingPathComponent(inside).path) else { continue }
                let link = bin.appendingPathComponent(cmd)
                try? fm.removeItem(at: link)
                try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "/opt/pocketdistro/\(p.id)/\(inside)")
                files.append("/usr/local/bin/\(cmd)")
            }
        } else if let env = p.env, !env.isEmpty {
            let dir = root.appendingPathComponent("opt/pocketdistro/\(p.id)", isDirectory: true)
            try? fm.removeItem(at: dir)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            files.append("/opt/pocketdistro/\(p.id)")
            for (cmd, rel) in v.bins.sorted(by: { $0.key < $1.key }) {
                let src = x.appendingPathComponent(rel)
                guard fm.fileExists(atPath: src.path) else { throw Failure.missing(cmd) }
                let real = dir.appendingPathComponent(cmd)
                try fm.moveItem(at: src, to: real)
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: real.path)
                let exports = env.sorted { $0.key < $1.key }.map { "export \($0.key)=\($0.value)" }.joined(separator: "\n")
                let script = "#!/bin/sh\n# Pocket Distro, Programs: \(p.name) as its project ships it, in /opt/pocketdistro/\(p.id).\n"
                    + "# This only sets what follows (updates come with Pocket Distro, which keeps its speed-up matching).\n"
                    + exports + "\nexec /opt/pocketdistro/\(p.id)/\(cmd) \"$@\"\n"
                let dst = bin.appendingPathComponent(cmd)
                try? fm.removeItem(at: dst)
                try Data(script.utf8).write(to: dst)
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dst.path)
                files.append("/usr/local/bin/\(cmd)")
            }
        } else {
            for (cmd, rel) in v.bins.sorted(by: { $0.key < $1.key }) {
                let src = x.appendingPathComponent(rel)
                guard fm.fileExists(atPath: src.path) else { throw Failure.missing(cmd) }
                let dst = bin.appendingPathComponent(cmd)
                try? fm.removeItem(at: dst)
                try fm.moveItem(at: src, to: dst)
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dst.path)
                files.append("/usr/local/bin/\(cmd)")
            }
        }
        let rec = recordURL(root, p.id)
        try fm.createDirectory(at: rec.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(InstalledProgram(version: v.version, files: files, wrapped: p.env?.isEmpty == false ? true : nil, rev: p.rev)).write(to: rec)
        progress(1)
    }

    /// What the person installed with `npm install -g` is inside Node.js's own folder: out of it
    /// before an update, and into the new one (npm and corepack come with Node.js).
    private static func npmPackages(_ root: URL, _ work: URL) -> URL? {
        let fm = FileManager.default, old = root.appendingPathComponent("opt/pocketdistro/node"), keep = work.appendingPathComponent("npm-kept")
        let mods = old.appendingPathComponent("lib/node_modules"), bin = old.appendingPathComponent("bin")
        let own = ownPackages(root)
        guard !own.isEmpty else { return nil }
        for d in ["lib", "bin"] { try? fm.createDirectory(at: keep.appendingPathComponent(d), withIntermediateDirectories: true) }
        for n in own { try? fm.moveItem(at: mods.appendingPathComponent(n), to: keep.appendingPathComponent("lib/" + n)) }
        for n in (try? fm.contentsOfDirectory(atPath: bin.path)) ?? [] {
            guard let to = try? fm.destinationOfSymbolicLink(atPath: bin.path + "/" + n), own.contains(where: { to.hasPrefix("../lib/node_modules/\($0)/") }) else { continue }
            try? fm.moveItem(at: bin.appendingPathComponent(n), to: keep.appendingPathComponent("bin/" + n))
        }
        return keep
    }

    /// The packages the person installed with `npm install -g`.
    static func ownPackages(_ root: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.path + "/opt/pocketdistro/node/lib/node_modules")) ?? []).filter { !["npm", "corepack"].contains($0) && !$0.hasPrefix(".") }
    }

    private static func putBack(_ kept: URL, _ node: URL) {
        let fm = FileManager.default
        for (from, to) in [("lib", "lib/node_modules"), ("bin", "bin")] {
            for n in (try? fm.contentsOfDirectory(atPath: kept.appendingPathComponent(from).path)) ?? [] {
                try? fm.moveItem(at: kept.appendingPathComponent(from + "/" + n), to: node.appendingPathComponent(to + "/" + n))
            }
        }
    }

    /// Takes away what install put there (only under /usr/local/bin and /opt/pocketdistro).
    static func remove(_ p: Program, from d: Distro) throws {
        guard let rec = installed(p, in: d) else { return }
        let fm = FileManager.default
        for f in rec.files where (f.hasPrefix("/usr/local/bin/") || f.hasPrefix("/opt/pocketdistro/")) && !f.contains("..") {
            if f.hasPrefix("/opt/") { Distro.discard(URL(fileURLWithPath: d.root.path + f)) } else { try? fm.removeItem(atPath: d.root.path + f) }
        }
        try fm.removeItem(at: recordURL(d.root, p.id))
    }
}

/// A VS Code extension from Open VSX, unpacked by the app itself and registered in
/// code-server's extensions.json. (code-server's own installer, a JavaScript unzip under the
/// interpreter, took over ten minutes for Codex's 440 MB, 18,000 files; this takes seconds
/// once it is downloaded.)
enum VSCodeExtensions {
    private struct Meta: Decodable { let version: String; let targetPlatform: String?; let files: [String: String] }

    static let guestDir = "/root/.local/share/code-server/extensions"

    static func install(_ ext: String, into d: Distro, progress: @escaping @Sendable (Double) -> Void) async throws {
        let parts = ext.split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { throw ProgramInstaller.Failure.missing(ext) }
        var meta: Meta?
        for path in ["\(parts[0])/\(parts[1])/linux-arm64/latest", "\(parts[0])/\(parts[1])/latest"] {   // (its build for this machine, else the one for all)
            guard let u = URL(string: "https://open-vsx.org/api/" + path) else { continue }
            let (data, r) = try await URLSession.shared.data(from: u)
            if (r as? HTTPURLResponse)?.statusCode == 200, let m = try? JSONDecoder().decode(Meta.self, from: data), m.files["download"] != nil { meta = m; break }
        }
        guard let meta, let dl = meta.files["download"].flatMap({ URL(string: $0) }) else { throw ProgramInstaller.Failure.http(404) }
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("ext-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let tmp = try await ProgramInstaller.Downloader.shared.get(dl, size: 0) { progress(0.7 * $0) }
        defer { ProgramInstaller.Downloader.shared.forget(dl) }
        let bg = await BackgroundTime("extension")                  // (unpacking: a little time in the background)
        defer { Task { @MainActor in bg.end() } }
        do {
            if let u = meta.files["sha256"].flatMap({ URL(string: $0) }) {
                let sum = String(decoding: try await URLSession.shared.data(from: u).0.prefix(64), as: UTF8.self).lowercased()
                if sum.count == 64, sum.allSatisfy(\.isHexDigit), try Distro.sha256(tmp) != "sha256:" + sum { throw ProgramInstaller.Failure.checksum }
            }
            try ProgramInstaller.needSpace(4 * Int64((try? tmp.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0))
        } catch { try? fm.removeItem(at: tmp); throw error }
        let x = work.appendingPathComponent("x", isDirectory: true)
        try fm.createDirectory(at: x, withIntermediateDirectories: true)
        let failed = Archives.unzip(tmp.path, x.path) { progress(0.7 + 0.27 * $0) }
        try? fm.removeItem(at: tmp)
        if let failed { throw ProgramInstaller.Failure.unpack(failed) }
        progress(0.98)
        let src = x.appendingPathComponent("extension", isDirectory: true)
        guard fm.fileExists(atPath: src.appendingPathComponent("package.json").path) else { throw ProgramInstaller.Failure.missing("package.json") }

        let id = ext.lowercased()
        let platform = meta.targetPlatform.flatMap { $0 == "universal" || $0.isEmpty ? nil : $0 }
        let folder = "\(id)-\(meta.version)" + (platform.map { "-" + $0 } ?? "")
        let dir = d.root.appendingPathComponent(String(guestDir.dropFirst()), isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let json = dir.appendingPathComponent("extensions.json")
        var list = ((try? Data(contentsOf: json)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [[String: Any]]) ?? []
        func same(_ e: [String: Any]) -> Bool { ((e["identifier"] as? [String: Any])?["id"] as? String)?.lowercased() == id }
        for old in list where same(old) {                          // an older version: its folder goes too
            if let rel = old["relativeLocation"] as? String, rel != folder, !rel.isEmpty, !rel.contains("/"), !rel.contains("..") {
                try? fm.removeItem(at: dir.appendingPathComponent(rel))
            }
        }
        list.removeAll(where: same)
        let dest = dir.appendingPathComponent(folder, isDirectory: true)
        try? fm.removeItem(at: dest)
        try fm.moveItem(at: src, to: dest)
        if let e = fm.enumerator(at: dest.appendingPathComponent("bin"), includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let u as URL in e where (try? u.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path)   // (its programs run, whatever the zip kept)
            }
        }
        list.append([
            "identifier": ["id": id],
            "version": meta.version,
            "location": ["$mid": 1, "path": guestDir + "/" + folder, "scheme": "file"],
            "relativeLocation": folder,
            "metadata": ["installedTimestamp": Int(Date().timeIntervalSince1970 * 1000), "source": "gallery",
                         "targetPlatform": platform ?? "undefined", "pinned": false, "isApplicationScoped": false,
                         "isMachineScoped": false, "isBuiltin": false, "preRelease": false, "updated": false, "private": false] as [String: Any],
        ])
        try JSONSerialization.data(withJSONObject: list).write(to: json, options: .atomic)
        progress(1)
    }
}

/// Downloads in progress, for the Programs screen.
@MainActor
final class ProgramManager: ObservableObject {
    static let shared = ProgramManager()
    @Published private(set) var progress: [String: Double] = [:]  // "distro/program"
    @Published var failure: String?
    @Published var notice: String?                                 // (libraries installed in a tab)
    @Published private(set) var revision = 0                       // (installed records changed)
    private var tasks: [String: Task<Void, Never>] = [:]           // (also a stopped one, until the next waited for it)
    private var runs: [String: UUID] = [:]                         // the one that counts

    func key(_ p: Program, _ d: Distro) -> String { d.id + "/" + p.id }

    /// Something was installed or taken away: the lists and the desktop's icons look again.
    func changed() { revision += 1 }

    /// Every download with its progress, the programs with windows (LinuxAppStore) and distributions too.
    var downloading: [String: Double] {
        let apps = LinuxAppStore.shared.progress.reduce(into: progress) { $0["debian/x-" + $1.key] = $1.value }
        return DistroManager.shared.progress.reduce(into: apps) { $0["distro/" + $1.key] = $1.value }
    }
    func extKey(_ ext: String) -> String { "debian/ext:" + ext }

    /// A VS Code extension (VSCodeExtensions), its progress on the program's row.
    func installExtension(_ ext: String) {
        let key = extKey(ext)
        guard tasks[key] == nil else { return }
        progress[key] = 0
        tasks[key] = Task {
            do {
                try await VSCodeExtensions.install(ext, into: .debian) { v in Task { @MainActor in if self.progress[key] != nil { self.progress[key] = v } } }
                notice = String(localized: "The VS Code extension is ready. If VS Code is open, reload its page.")
            } catch is CancellationError {
            } catch { failure = error.localizedDescription }
            progress[key] = nil
            tasks[key] = nil
        }
    }

    /// "Claude Code" for "debian/claude" (KeepRunning's Live Activity).
    nonisolated static func name(_ key: String) -> String {
        let id = key.split(separator: "/").last.map(String.init) ?? key
        if key.hasPrefix("distro/") { return Distro.named(id).name }
        if id == "x-x-base" { return String(localized: "the parts for windows") }
        return Program.all.first { $0.id == id }?.name ?? Launcher.any(id)?.name ?? (id.hasPrefix("ext:") ? "VS Code" : id)
    }

    func install(_ p: Program, into d: Distro) {
        guard let v = p.variant(for: d), progress[key(p, d)] == nil else { return }
        guard d.installed else { failure = String(localized: "Download a distribution first: Settings › Distributions.") + " (\(d.name))"; return }   // (VS Code goes into Debian)
        let k = key(p, d), run = UUID(), before = tasks[k]
        progress[k] = 0
        runs[k] = run
        tasks[k] = Task.detached(priority: .userInitiated) {
            await before?.value                                    // (one that was stopped: until it noticed)
            do {
                try Task.checkCancellation()
                try await ProgramInstaller.install(p, v, into: d) { f in
                    Task { @MainActor in if ProgramManager.shared.runs[k] == run { ProgramManager.shared.progress[k] = f } }
                }
                await MainActor.run { guard ProgramManager.shared.done(k, nil, p, run) else { return }; ProgramManager.shared.deps(p, v, d); ProgramManager.shared.setup(p, d) }
            } catch {
                await MainActor.run { _ = ProgramManager.shared.done(k, error, p, run) }
            }
        }
    }

    func cancel(_ p: Program, _ d: Distro) {
        let k = key(p, d)
        tasks[k]?.cancel(); runs[k] = nil; progress[k] = nil
    }

    func remove(_ p: Program, from d: Distro) {
        do { try ProgramInstaller.remove(p, from: d) } catch { failure = "\(p.name): \(error.localizedDescription)" }
        revision += 1
    }

    /// Libraries the program needs that the distribution lacks: installed in a new tab.
    private func deps(_ p: Program, _ v: Program.Variant, _ d: Distro) {
        guard let deps = v.deps, deps.missing(in: d), let cmd = deps.command(for: d) else { return }
        let pkgs = deps.packages(for: d) ?? deps.libs.joined(separator: " ")
        let intro = "echo '== Pocket Distro: \(p.name) needs \(pkgs) from \(d.name), installing it now. The last step can be quiet for a few minutes.'"
        let outro = "echo '== \(p.name) is ready.'"
        Store.shared?.run("\(intro); \(cmd) && \(outro)", in: d)
        notice = String(localized: "\(p.name) needs libraries from \(d.name): they are being installed in a new tab.")
    }

    /// Its setup step (Program.Setup), in a new tab, unless it was done before.
    private struct WeakTab { weak var tab: Session? }
    private var setups: [String: (WeakTab, Date)] = [:]
    func needsSetup(_ p: Program, _ d: Distro) -> Bool { p.setup.map { !FileManager.default.fileExists(atPath: d.root.path + $0.creates) } ?? false }
    func setup(_ p: Program, _ d: Distro) {
        guard let s = p.setup, needsSetup(p, d) else { return }
        // (asked again while it runs: not a second one beside it)
        if let (w, at) = setups[key(p, d)], let tab = w.tab, Store.shared?.sessions.contains(where: { $0 === tab }) == true, tab.runningProgram || Date().timeIntervalSince(at) < 20 {
            notice = String(localized: "\(p.name) is being set up in a new tab.")
            return
        }
        let intro = "echo '== Pocket Distro: setting up \(p.name). This downloads it and can take a few minutes.'"
        let outro = "echo '== \(p.name) is ready. New tabs have it on their PATH.'"
        Store.shared?.run("\(intro); \(s.command) && \(outro)", in: d)
        setups[key(p, d)] = (WeakTab(tab: Store.shared?.current), Date())
        notice = String(localized: "\(p.name) is being set up in a new tab.")
    }

    /// Whether it still counted (not stopped meanwhile).
    private func done(_ k: String, _ e: Error?, _ p: Program, _ run: UUID) -> Bool {
        revision += 1
        guard runs[k] == run else { return false }
        runs[k] = nil
        let cancelled = e is CancellationError || (e as? URLError)?.code == .cancelled
        tasks[k] = nil
        progress[k] = nil
        if let e, !cancelled { failure = "\(p.name): \(e.localizedDescription)" }
        if e == nil, p.id == "code-server", let store = Store.shared { VSCode.shared.installedNow(store) }
        return true
    }
}

/// Opens a program from the Programs screen: in the usual view a terminal one in a new tab;
/// one with a window on the Desktop, which comes up for it.
@MainActor func openProgram(_ l: Launcher) {
    guard let store = Store.shared else { return }
    NotificationCenter.default.post(name: .lxCloseSheets, object: nil)
    let desktop = UserDefaults.standard.bool(forKey: "desktop") || ProcessInfo.processInfo.arguments.contains("-desktop")
    if desktop && Pro.shared.unlocked { Desktop.shared.launch(l, store); return }
    if l.windowed {
        guard Pro.shared.unlocked else {                           // (installed in the trial, say)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { NotificationCenter.default.post(name: .lxShowPro, object: nil) }   // (once the sheets are gone)
            return
        }
        UserDefaults.standard.set(true, forKey: "desktop")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { Desktop.shared.launch(l, store) }   // (once it knows its size)
    } else if let d = l.home { store.run(l.command, in: d) }
}

extension Notification.Name {
    /// The sheets over the main views go away: something opened behind them.
    static let lxCloseSheets = Notification.Name("lxCloseSheets")
    static let lxShowPro = Notification.Name("lxShowPro")
}

/// Every program there is to get, in one list: the ones with windows (for the Desktop) and the
/// ones for the terminal. The same row and the same buttons for all: Install, Open, Update; Remove
/// under a swipe or a long press.
struct ProgramsView: View {
    @ObservedObject private var m = ProgramManager.shared
    @ObservedObject private var apps = LinuxAppStore.shared
    @ObservedObject private var distros = DistroManager.shared
    @ObservedObject private var pro = Pro.shared
    @State private var distroID = UserDefaults.standard.string(forKey: "programsDistro") ?? ""
    /// The Pro screen, and the program that led there: it is installed once Pro is on.
    private struct Ask: Identifiable { let id = UUID(); var linux: Launcher?; var program: Program?; var name: String? { linux?.name ?? program?.name } }
    @State private var ask: Ask?
    private struct Removing { let program: Program; let distro: Distro }
    @State private var removing: Removing?
    @State private var query = ""
    @Environment(\.openURL) private var openURL

    /// The one chosen here, else the default distribution.
    private var distro: Distro? {
        let list = distros.installed
        return list.first { $0.id == distroID } ?? Distro.preferred ?? list.first
    }

    private func matches(_ name: String, _ about: String) -> Bool {
        query.isEmpty || name.localizedCaseInsensitiveContains(query) || about.localizedCaseInsensitiveContains(query)
    }

    private func shown(_ cat: String) -> [Program] {
        Program.all.filter { $0.category == cat && matches($0.name, $0.about) }
    }

    var body: some View {
        List {
            if let d = distro {
                if pro.unlocked { windowed(d) }
                if query.isEmpty {
                    Section {
                        Picker("Install into", selection: Binding(get: { d.id }, set: { distroID = $0; UserDefaults.standard.set($0, forKey: "programsDistro") })) {
                            ForEach(distros.installed) { Text($0.name).tag($0.id) }
                        }
                    } header: { Text("Programs for the terminal") } footer: {
                        Text("Each program comes unchanged from its project's own site or GitHub release, is checked against its SHA-256, and goes into /usr/local/bin of the distribution you pick. You can still install them yourself with npm, pip or apt.")
                    }
                }
                ForEach(Program.categories, id: \.0) { cat, title in
                    let list = shown(cat)
                    if !list.isEmpty {
                        Section(title) { ForEach(list) { row($0, d) } }
                    }
                }
                if !pro.unlocked { locked(d) }
            } else {
                Text("Download a distribution first: Settings › Distributions.").foregroundStyle(.secondary)
            }
        }
        .searchable(text: $query, prompt: Text("Search programs"))
        .onAppear { distros.refresh() }                            // (Debian may have been reset or unpacked since)
        .navigationTitle("Programs")
        .sheet(item: $ask) { a in
            ProView(program: a.name) {
                if let l = a.linux { if l.linuxAppInstalled { openProgram(l) } else if apps.ready(l.short) { Task { _ = await apps.install(l.short) } } }
                else if let p = a.program, let d = distro, ProgramInstaller.installed(p, in: p.place(d)) == nil { m.install(p, into: p.place(d)) }
                else { NotificationCenter.default.post(name: .lxCloseSheets, object: nil); UserDefaults.standard.set(true, forKey: "desktop") }
            }
        }
        .alert("Could not install", isPresented: Binding(get: { m.failure != nil }, set: { if !$0 { m.failure = nil } })) {
            ReportButton(error: m.failure)
            Button("OK", role: .cancel) {}
        } message: { Text(m.failure ?? "") }
        .confirmationDialog(Text("Remove \(removing?.program.name ?? "")?"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("Remove", role: .destructive) { if let r = removing { m.remove(r.program, from: r.distro) } }
        } message: { Text("What you installed with npm install -g goes with it: \(removing.map { ProgramInstaller.ownPackages($0.distro.root).joined(separator: ", ") } ?? "")") }
        .background {                                              // (a second alert on the same view would hide the first)
            Color.clear.alert("Could not install", isPresented: Binding(get: { apps.failure != nil }, set: { if !$0 { apps.failure = nil } })) {
                ReportButton(error: apps.failure)
                Button("OK", role: .cancel) {}
            } message: { Text(verbatim: apps.failure ?? "") }
        }
        .alert(m.notice ?? "", isPresented: Binding(get: { m.notice != nil }, set: { if !$0 { m.notice = nil } })) {
            Button("OK", role: .cancel) {}
        }
    }

    // MARK: programs with windows

    @ViewBuilder private func windowed(_ d: Distro) -> some View {
        let web = shown("desktop"), linux = Launcher.linuxApps.filter { matches($0.name, $0.aboutText) }
        if !web.isEmpty || !linux.isEmpty {
            Section {
                ForEach(web) { row($0, $0.place(d)) }
                ForEach(linux) { row($0) }
            } header: { Text("Programs with windows") } footer: {
                Text("Each opens in a window of its own on Pocket Distro Desktop. They run in Debian.")
            }
        }
    }

    /// Without Pro: one card for the Desktop, not a list of locked programs (it made everything here
    /// look paid). What opens there is under it; a search finds each, marked Pro.
    @ViewBuilder private func locked(_ d: Distro) -> some View {
        let web = shown("desktop"), linux = Launcher.linuxApps.filter { matches($0.name, $0.aboutText) }
        if query.isEmpty {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    DesktopPictures().frame(height: 150).clipShape(RoundedRectangle(cornerRadius: 12)).allowsHitTesting(false).accessibilityHidden(true)
                    HStack { Text("Pocket Distro Desktop").font(.headline); ProTag() }
                    Text("Linux programs in windows, a taskbar, an external monitor.").font(.subheadline).foregroundStyle(.secondary)
                    Button("See the Desktop") { ask = Ask() }.buttonStyle(.bordered)
                }
                .padding(.vertical, 6)
                DisclosureGroup("What opens on it") {
                    ForEach(web) { lockedRow($0, $0.place(d)) }
                    ForEach(linux) { lockedRow($0) }
                }
            } footer: {
                Text("These programs are free software from their own projects. Pro pays for the Desktop they open on.")
            }
        } else if !web.isEmpty || !linux.isEmpty {
            Section {
                ForEach(web) { lockedRow($0, $0.place(d)) }
                ForEach(linux) { lockedRow($0) }
            } header: { Text("On Pocket Distro Desktop") } footer: {
                Text("These programs are free software from their own projects. Pro pays for the Desktop they open on.")
            }
        }
    }

    /// Where it opens, not "Pro": the program itself is free software.
    private var onDesktop: some View {
        Text("On the Desktop").font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
            .frame(minHeight: 40).contentShape(Rectangle())
    }

    private func lockedRow(_ l: Launcher) -> some View {
        ProgramRow(id: l.id, name: l.name, busy: nil) {
            Text(l.about).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
        } button: {
            Button { ask = Ask(linux: l) } label: { onDesktop }.buttonStyle(.borderless)
        }
        .contextMenu { if l.linuxAppInstalled { Button("Remove", systemImage: "trash", role: .destructive) { remove(l) } } }
        .swipeActions { if l.linuxAppInstalled { Button("Remove", role: .destructive) { remove(l) } } }
    }

    private func lockedRow(_ p: Program, _ d: Distro) -> some View {
        let have = ProgramInstaller.installed(p, in: d) != nil
        return ProgramRow(id: p.id, name: p.name, busy: nil) {
            Text(verbatim: p.about).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
        } button: {
            Button { ask = Ask(program: p) } label: { onDesktop }.buttonStyle(.borderless)
        }
        .swipeActions { if have { Button("Remove", role: .destructive) { m.remove(p, from: d) } } }
    }

    private func row(_ l: Launcher) -> some View {
        let _ = m.revision
        let have = l.linuxAppInstalled, busy = apps.progress[l.short]
        return ProgramRow(id: l.id, name: l.name, busy: busy) {
            Text(l.about).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            if busy == nil, !have, apps.ready(l.short) {
                Text(verbatim: "Debian · \(ByteCountFormatter.string(fromByteCount: Int64(apps.megabytes(l.short, .debian)) * 1_000_000, countStyle: .file))")
                    .font(.caption).foregroundStyle(.tertiary)
            }
        } button: {
            if busy != nil { stop(busy) { apps.cancel(l.short) } }
            else if apps.removing.contains(l.short) { ProgressView() }
            else if have { small("Open") { openProgram(l) } }
            else { small("Install") { if apps.ready(l.short) { Task { _ = await apps.install(l.short) } } else { openProgram(l) } } }
        }
        .contextMenu { if have { Button("Remove", systemImage: "trash", role: .destructive) { remove(l) } } }
        .swipeActions { if have { Button("Remove", role: .destructive) { remove(l) } } }
    }

    private func remove(_ p: Program, _ d: Distro) {
        if p.id == "node", !ProgramInstaller.ownPackages(d.root).isEmpty { removing = Removing(program: p, distro: d) } else { m.remove(p, from: d) }
    }

    private func remove(_ l: Launcher) { if let s = Store.shared { l.remove(s) } }

    // MARK: the catalog's programs

    private func small(_ title: LocalizedStringKey, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.bordered).controlSize(.small)
    }

    private func stop(_ f: Double?, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(verbatim: "\(Int((f ?? 0) * 100))%").font(.caption.monospacedDigit())
                Image(systemName: "xmark.circle.fill")
            }
            .foregroundStyle(.secondary).frame(minHeight: 40).contentShape(Rectangle())
        }
        .buttonStyle(.borderless).accessibilityLabel(Text("Stop"))
    }

    private func row(_ p: Program, _ d: Distro) -> some View {
        let _ = m.revision
        let v = p.variant(for: d)
        let have = ProgramInstaller.installed(p, in: d)
        let busy = m.progress[m.key(p, d)]
        return ProgramRow(id: p.id, name: p.name, busy: busy, experimental: p.experimental == true) {
            Text(verbatim: p.about).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            if pro.unlocked, let ext = VSCode.extensions[p.id], d.id == Distro.debian.id {
                Button {
                    if let store = Store.shared { VSCode.shared.addExtension(ext, store) }
                } label: {
                    Label("Also as a VS Code extension", systemImage: "chevron.left.forwardslash.chevron.right")
                        .font(.caption)
                }
                .buttonStyle(.borderless).padding(.top, 2)
                .disabled(m.progress[m.extKey(ext)] != nil)
                if let x = m.progress[m.extKey(ext)] { ProgressView(value: x).padding(.top, 4) }
            }
            if busy == nil, let v {
                Text(verbatim: "\(v.version) · \(ByteCountFormatter.string(fromByteCount: v.size, countStyle: .file)) · \(p.host)")
                    .font(.caption).foregroundStyle(.tertiary).lineLimit(1)
            }
        } button: {
            if busy != nil { stop(busy) { m.cancel(p, d) } }
            else if v == nil { Text("Not for \(d.name)").font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing) }
            else if let have, let v, !have.current(p, v) { small("Update") { m.install(p, into: d) } }
            else if have != nil, m.needsSetup(p, d) { small("Install") { m.setup(p, d) } }   // (its second step failed or was closed)
            else if have != nil {
                if let l = Launcher.any(p.id) { small("Open") { openProgram(l) } }
                else { Label("Installed", systemImage: "checkmark").labelStyle(.iconOnly).foregroundStyle(.green) }   // (a command, for the terminal)
            } else { small("Install") { m.install(p, into: d) } }
        }
        .contextMenu {
            if let u = URL(string: p.homepage) { Button("Website", systemImage: "safari") { openURL(u) } }
            if let v, let u = URL(string: v.url) { Button("Download source", systemImage: "link") { openURL(u.deletingLastPathComponent()) } }
            if have != nil { Button("Remove", systemImage: "trash", role: .destructive) { remove(p, d) } }
        }
        .swipeActions {
            if have != nil { Button("Remove", role: .destructive) { remove(p, d) } }
        }
    }
}

/// One program in the list, whatever it is.
private struct ProgramRow<Detail: View, Action: View>: View {
    let id: String
    let name: String
    let busy: Double?
    var experimental = false
    @ViewBuilder let detail: () -> Detail
    @ViewBuilder let button: () -> Action

    var body: some View {
        HStack(spacing: 12) {
            ProgramTile(id: id, name: name)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: name).font(.body.weight(.medium))
                    if experimental {
                        Text("Experimental").font(.caption2.weight(.semibold)).foregroundStyle(.orange)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(.orange.opacity(0.15), in: Capsule())
                    }
                }
                detail()
                if let busy { ProgressView(value: busy).padding(.top, 4) }
            }
            Spacer(minLength: 8)
            button()
        }
    }
}

/// A program's icon in the list: the one it has on the Desktop, or two letters, on a colour of its
/// own; never a project's logo (their trademarks).
struct ProgramTile: View {
    let id: String
    let name: String
    var body: some View {
        let symbol = Launcher.any(id)?.symbol
        Group {
            if let symbol { Image(systemName: symbol).font(.system(size: 17, weight: .medium)) }
            else { Text(String(name.prefix(2)).trimmingCharacters(in: .whitespaces)).font(.system(size: 15, weight: .semibold, design: .rounded)) }
        }
        .foregroundStyle(.white)
        .frame(width: 38, height: 38)
        .background(AppColor.of(symbol ?? id).gradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// Whether there is a network at all.
@MainActor final class Online: ObservableObject {
    static let shared = Online()
    @Published private(set) var now = true
    private let monitor = NWPathMonitor()
    private init() {
        monitor.pathUpdateHandler = { p in
            let on = p.status != .unsatisfied
            Task { @MainActor in if Online.shared.now != on { Online.shared.now = on } }
        }
        monitor.start(queue: DispatchQueue(label: "network"))
    }

    /// Asked now. (A VPN that connects when it is needed counts as one.)
    nonisolated static func reachable() async -> Bool {
        let m = NWPathMonitor(), once = NSLock()
        nonisolated(unsafe) var answered = false
        return await withCheckedContinuation { c in
            m.pathUpdateHandler = { p in
                once.lock(); defer { once.unlock() }
                if answered { return }
                answered = true
                m.cancel()
                c.resume(returning: p.status != .unsatisfied)
            }
            m.start(queue: DispatchQueue(label: "network-once"))
        }
    }
}
