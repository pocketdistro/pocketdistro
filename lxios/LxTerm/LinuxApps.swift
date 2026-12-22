import Foundation
import SwiftUI

/// Linux apps with windows, ready-made (tools/linux-apps.py, CI): their Debian packages
/// installed in CI and packed, one archive per app plus x-base (the X server, window manager
/// and noVNC every app needs), published on a GitHub release and pinned here by SHA-256
/// (linuxapps.json). apt in the interpreter took hours on a phone; iOS downloads these and
/// they are unpacked natively, as Programs are, in a minute or two. The packages' dpkg
/// records come inside (var/lib/pocketdistro/dpkg/ID.status) and are merged into
/// /var/lib/dpkg/status, so apt knows them (updates, removal) and pocket-x installs nothing.
@MainActor final class LinuxAppStore: ObservableObject {
    static let shared = LinuxAppStore()

    struct Archive: Decodable, Sendable { let sha256: String; let size: Int64; let packages: [String] }
    struct Manifest: Decodable { let tag: String?; let base: Archive; let apps: [String: Archive] }

    let manifest: Manifest? = {
        guard let u = Bundle.main.url(forResource: "linuxapps", withExtension: "json"), let d = try? Data(contentsOf: u) else { return nil }
        return try? JSONDecoder().decode(Manifest.self, from: d)
    }()

    @Published private(set) var progress: [String: Double] = [:]  // app id (thonny) -> 0..1
    @Published var failure: String?

    private func url(_ id: String) -> URL? {
        URL(string: "https://github.com/pocketdistro/pocketdistro/releases/download/\(manifest?.tag ?? "linux-apps-1")/\(id).tar.gz")
    }

    /// There is a ready-made archive for it (else pocket-x installs it with apt).
    func ready(_ id: String) -> Bool { manifest?.apps[id] != nil }

    private func has(_ root: URL, _ id: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent("var/lib/pocketdistro/dpkg/\(id).status").path)
    }

    /// Megabytes to download for it (x-base too the first time).
    func megabytes(_ id: String, _ d: Distro) -> Int {
        guard let m = manifest, let a = m.apps[id] else { return 0 }
        let b = has(d.root, "x-base") ? 0 : m.base.size
        return Int((a.size + b + 999_999) / 1_000_000)
    }

    /// Downloads and unpacks it (and x-base): true when it is installed.
    func install(_ id: String, into d: Distro) async -> Bool {
        guard let m = manifest, let app = m.apps[id], progress[id] == nil else { return false }
        var parts: [(String, Archive)] = []
        if !has(d.root, "x-base") { parts.append(("x-base", m.base)) }
        parts.append((id, app))
        let total = Double(parts.reduce(Int64(0)) { $0 + $1.1.size })
        var before = 0.0
        progress[id] = 0
        defer { progress[id] = nil }
        do {
            for (pid, a) in parts {
                guard let u = url(pid) else { throw ProgramInstaller.Failure.http(0) }
                let start = before
                let file = try await ProgramInstaller.Downloader.shared.get(u, size: a.size) { f in
                    Task { @MainActor in
                        if LinuxAppStore.shared.progress[id] != nil { LinuxAppStore.shared.progress[id] = 0.92 * (start + f * Double(a.size)) / total }
                    }
                }
                let root = d.root
                try await Task.detached(priority: .userInitiated) { try LinuxAppStore.unpack(file, a, pid, into: root) }.value
                before += Double(a.size)
                progress[id] = 0.92 * before / total
            }
            return true
        } catch {
            failure = error.localizedDescription
            return false
        }
    }

    /// One archive at a time: two apps got at once wrote over each other's dpkg records, and
    /// pocket-x then installed the one that had lost its records again, with apt.
    nonisolated private static let turn = NSLock()

    /// The records of installed ready-made apps that dpkg does not have (lost as above, or apt
    /// was cut off in the middle) are put back. Before each start; nothing to do almost always.
    nonisolated static func repair(_ id: String, _ root: URL) {
        turn.lock(); defer { turn.unlock() }
        for part in ["x-base", id] { try? mergeStatus(root, part, missingOnly: true) }
    }

    nonisolated private static func unpack(_ file: URL, _ a: Archive, _ id: String, into root: URL) throws {
        defer { try? FileManager.default.removeItem(at: file) }
        turn.lock(); defer { turn.unlock() }
        if id == "x-base", FileManager.default.fileExists(atPath: root.appendingPathComponent("var/lib/pocketdistro/dpkg/x-base.status").path) { return }   // (another app brought it meanwhile)
        guard try Distro.sha256(file) == "sha256:" + a.sha256 else { throw ProgramInstaller.Failure.checksum }
        var n: UInt = 0
        if let e = lx_unpack(file.path, root.path, &n, nil, nil) { throw ProgramInstaller.Failure.unpack(String(cString: e)) }
        try mergeStatus(root, id)
        // (pocket-x refreshes the caches a set of archives shares: ld.so, GLib schemas, icons)
        FileManager.default.createFile(atPath: root.appendingPathComponent("var/lib/pocketdistro/post-needed").path, contents: Data())
    }

    /// The archive's dpkg records into /var/lib/dpkg/status: each package's replaces the one
    /// there (same name and architecture), the others are added.
    nonisolated private static func mergeStatus(_ root: URL, _ id: String, missingOnly: Bool = false) throws {
        let frag = root.appendingPathComponent("var/lib/pocketdistro/dpkg/\(id).status")
        let status = root.appendingPathComponent("var/lib/dpkg/status")
        guard let add = try? String(contentsOf: frag, encoding: .utf8) else { return }
        let old = (try? String(contentsOf: status, encoding: .utf8)) ?? ""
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
            if missingOnly, let i = index[key(s)], list[i].contains("\nStatus: install ok installed") || list[i].contains("\nStatus: hold ok installed") { continue }
            changed = true
            if let i = index[key(s)] { list[i] = s } else { index[key(s)] = list.count; list.append(s) }
        }
        guard changed else { return }
        let text = list.joined(separator: "\n\n") + "\n"
        let tmp = status.deletingLastPathComponent().appendingPathComponent("status.pocketdistro-new")
        try Data(text.utf8).write(to: tmp)
        if FileManager.default.fileExists(atPath: status.path) {
            try? FileManager.default.removeItem(at: status.deletingLastPathComponent().appendingPathComponent("status-old"))
            try? FileManager.default.copyItem(at: status, to: status.deletingLastPathComponent().appendingPathComponent("status-old"))
            _ = try FileManager.default.replaceItemAt(status, withItemAt: tmp)
        } else {
            try FileManager.default.moveItem(at: tmp, to: status)
        }
    }
}

/// A Linux app being downloaded: its name and how far, over the Desktop.
struct LinuxAppProgress: View {
    @ObservedObject private var store = LinuxAppStore.shared

    var body: some View {
        if let p = store.progress.first, let l = Launcher.linuxApps.first(where: { $0.id == "x-" + p.key }) {
            let f = p.value
            HStack(spacing: 10) {
                Image(systemName: l.symbol)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Getting \(l.name)…").font(.footnote.weight(.semibold))
                    ProgressView(value: f).frame(width: 180)
                }
                Text(verbatim: "\(Int(f * 100))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .modifier(PocketGlass(shape: Capsule(), fallback: AnyShapeStyle(.regularMaterial)))
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}
