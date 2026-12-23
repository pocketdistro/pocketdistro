import SwiftUI
import UniformTypeIdentifiers

/// Folders outside the app (iCloud Drive, Obsidian's, another app's in Files) that Linux sees as
/// /mnt/NAME, in every distribution: chosen once in the system's folder picker, remembered with the
/// permission iOS gives for it, linked again at each start. They are the real folders, not copies.
final class LinkedFolders: ObservableObject {
    static let shared = LinkedFolders()

    struct Folder: Codable, Identifiable, Equatable {
        var name: String
        var bookmark: Data
        var readOnly = false
        var id: String { name }
        var path: String { "/mnt/" + name }
    }

    @Published private(set) var folders: [Folder] = []
    @Published private(set) var missing: Set<String> = []          // (moved away, deleted, or its app is gone)
    private let lock = NSLock()
    private var open: [String: (url: URL, readOnly: Bool)] = [:]   // the ones linked now (any thread, under the lock)
    private let work = DispatchQueue(label: "linked-folders", qos: .userInitiated)
    private static let key = "linkedFolders"

    private init() {
        folders = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Folder].self, from: $0) } ?? []
        names = Set(folders.map(\.name))
    }

    private var names = Set<String>()                              // every linked one, there or not (under the lock)
    private func folders(have n: String) -> Bool { lock.lock(); defer { lock.unlock() }; return names.contains(n) }

    private func store() { UserDefaults.standard.set(try? JSONEncoder().encode(folders), forKey: Self.key) }

    /// At the start, before the first shell. A folder that takes long to find (a server's, a
    /// slow provider's) does not hold the app up: it is linked when it is there.
    func mountAll() {
        let list = folders
        guard !list.isEmpty else { return }
        for f in list { away(f.name) }                             // (until it is there: never an ordinary folder in the distribution)
        let done = DispatchSemaphore(value: 0)
        work.async {
            for f in list { self.mount(f) }
            done.signal()
        }
        _ = done.wait(timeout: .now() + 1.5)
    }

    /// Back in the app: a folder moved or deleted meanwhile, or one that is there again.
    func lookAgain() {
        let list = folders
        guard !list.isEmpty else { return }
        work.async { for f in list { self.mount(f) } }
    }

    /// What /mnt/NAME is while its folder cannot be reached: nothing. (Without this, what a program
    /// wrote there went into the distribution, out of sight once the folder was linked again.)
    private static func nowhere(_ name: String) -> URL { Store.support.appendingPathComponent("not-linked/" + name) }
    private func away(_ name: String) {
        _ = lx_engine_link("/mnt/" + name, Self.nowhere(name).path, 1)
        lock.lock(); open[name] = nil; lock.unlock()
    }

    private static func reachable(_ u: URL) -> Bool {              // (a bookmark follows a deleted folder into Recently Deleted)
        !u.path.contains("/.Trash") && (try? FileManager.default.contentsOfDirectory(atPath: u.path)) != nil
    }

    private func mount(_ f: Folder) {
        guard folders(have: f.name) else { return }
        lock.lock(); var known = open[f.name]?.url; lock.unlock()
        if let u = known, !Self.reachable(u) { away(f.name); u.stopAccessingSecurityScopedResource(); known = nil }
        var url = known, fresh: Data?
        if url == nil {
            var stale = false
            if let u = try? URL(resolvingBookmarkData: f.bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) {
                _ = u.startAccessingSecurityScopedResource()       // (kept for as long as it is linked)
                url = u
                if stale { fresh = try? u.bookmarkData() }
            }
        }
        let there = url.map(Self.reachable) ?? false
        if let url, there, lx_engine_link(f.path, url.path, f.readOnly ? 1 : 0) == 0 {
            lock.lock(); open[f.name] = (url, f.readOnly); lock.unlock()
        } else if known == nil { url?.stopAccessingSecurityScopedResource(); away(f.name) }
        DispatchQueue.main.async {
            if there { self.missing.remove(f.name) } else { self.missing.insert(f.name) }
            if let fresh, let i = self.folders.firstIndex(where: { $0.name == f.name }) { self.folders[i].bookmark = fresh; self.store() }
        }
    }

    /// Links what the folder picker returned. nil, or what went wrong.
    @MainActor @discardableResult func add(_ url: URL, readOnly: Bool = false) async -> String? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        // (an app's folder in iCloud Drive is called "Documents"; Files shows the app's name)
        let shown = (try? url.resourceValues(forKeys: [.localizedNameKey]))?.localizedName ?? url.lastPathComponent
        var base = shown.components(separatedBy: CharacterSet(charactersIn: "/\0").union(.newlines)).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        if base.isEmpty || base == "." || base == ".." { base = "Folder" }
        base = base.precomposedStringWithCanonicalMapping          // (as a keyboard types it: Linux compares bytes)
        var name = base, n = 2
        func used(_ name: String) -> Bool {                        // (files of the person's own in a distribution's /mnt: not hidden)
            folders.contains { $0.name == name } || Distro.installed.contains { !((try? FileManager.default.contentsOfDirectory(atPath: $0.root.path + "/mnt/" + name)) ?? []).isEmpty }
        }
        while used(name) { name = "\(base) \(n)"; n += 1 }
        do {
            let f = Folder(name: name, bookmark: try url.bookmarkData(), readOnly: readOnly)
            lock.lock(); names.insert(name); lock.unlock()
            await withCheckedContinuation { c in work.async { self.mount(f); c.resume() } }   // (a slow server's folder does not hold the app up)
            guard Self.url(name) != nil else {
                lock.lock(); names.remove(name); lock.unlock()
                _ = lx_engine_link(f.path, nil, 0)
                return String(localized: "This folder could not be linked. Choose it again, or another folder.")
            }
            folders.append(f)
            store()
            for d in Distro.installed { lx_engine_prepare_root(d.root.path) }   // (its place in /mnt)
            return nil
        } catch { return error.localizedDescription }
    }

    func setReadOnly(_ f: Folder, _ on: Bool) {
        guard let i = folders.firstIndex(where: { $0.name == f.name }) else { return }
        folders[i].readOnly = on
        store()
        let g = folders[i]
        work.async { self.mount(g) }
    }

    /// Linux no longer sees it. The folder and what is in it stay as they are.
    func remove(_ f: Folder) {
        folders.removeAll { $0.name == f.name }
        missing.remove(f.name)
        store()
        lock.lock(); names.remove(f.name); lock.unlock()
        work.async { [self] in
            _ = lx_engine_link(f.path, nil, 0)
            lock.lock(); let was = open.removeValue(forKey: f.name); lock.unlock()
            was?.url.stopAccessingSecurityScopedResource()
            for d in Distro.installed { rmdir(d.root.path + f.path) }   // (its empty place in /mnt; never what is in a folder)
        }
    }

    /// Where the linked folder of this name is; nil when it is not linked now.
    static func url(_ name: String) -> URL? { shared.lock.lock(); defer { shared.lock.unlock() }; return shared.open[name]?.url }

    /// The same for the Desktop's own windows: one that cannot be reached leads nowhere, as in Linux.
    static func place(_ name: String) -> URL? { url(name) ?? (shared.folders(have: name) ? nowhere(name) : nil) }

    /// The linked folder itself, or the one shared with the Files app: not to be renamed or deleted
    /// from a window (that would be the real one, with everything in it).
    static func isTop(_ host: URL) -> Bool {
        let p = host.path
        if p == SharedFiles.shared.root.path { return true }
        shared.lock.lock(); defer { shared.lock.unlock() }
        return shared.open.values.contains { $0.url.path == p } || shared.names.contains { nowhere($0).path == p }
    }

    /// Whether a place (LinuxPath.host: symbolic links followed) is in a folder linked read only.
    static func isReadOnly(_ host: URL) -> Bool {
        let p = host.path
        shared.lock.lock(); defer { shared.lock.unlock() }
        return shared.open.values.contains { $0.readOnly && (p == $0.url.path || p.hasPrefix($0.url.path + "/")) }
    }
}

/// Settings › Linked Folders.
struct LinkedFoldersView: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var links = LinkedFolders.shared
    @AppStorage("linkWarned") private var warned = false
    @AppStorage("desktop") private var desktopOn = false
    @State private var asking = false
    @State private var picking = false
    @State private var problem: String?

    var body: some View {
        Form {
            ForEach(links.folders) { f in
                Section {
                    VStack(alignment: .leading, spacing: 2) {
                        Label { Text(verbatim: f.name) } icon: { Image(systemName: "folder.fill").foregroundStyle(.blue) }
                        Text(verbatim: f.path).font(.footnote.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    if links.missing.contains(f.name) {
                        Label("This folder cannot be found now. Unlink it and link it again if it was moved.", systemImage: "exclamationmark.triangle")
                            .font(.footnote).foregroundStyle(.orange)
                    } else {
                        Button { openShell(f) } label: { Label("Open in the Terminal", systemImage: "terminal") }
                    }
                    Toggle("Read only", isOn: Binding(get: { f.readOnly }, set: { links.setReadOnly(f, $0) }))
                    Button(role: .destructive) { links.remove(f) } label: { Label("Unlink", systemImage: "minus.circle") }
                }
            }
            Section {
                Button { if warned { picking = true } else { asking = true } } label: { Label("Link a Folder…", systemImage: "folder.badge.plus") }
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Choose a folder from the Files app, such as your notes in iCloud Drive. Linux sees it in /mnt, in every distribution, and it stays linked. These are the real files: what you change or delete there changes in the folder itself.")
                    Text("For a folder in iCloud Drive, touch and hold it in the Files app and choose Keep Downloaded.")
                    if WebEngine.offered { Text("Linked folders are not in the accelerated engine's tabs (⚡).") }
                }
            }
        }
        .navigationTitle("Linked Folders")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { r in
            switch r {
            case .success(let u): Task { problem = await links.add(u) }
            case .failure(let e): problem = e.localizedDescription
            }
        }
        .alert("These are your real files", isPresented: $asking) {
            Button("Choose a Folder") { warned = true; picking = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("What a command or program changes or deletes in a linked folder is changed or deleted in the folder itself, and on your other devices if it syncs. You can make a linked folder read only.")
        }
        .alert(Text(verbatim: problem ?? ""), isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button("OK", role: .cancel) {} }
    }

    private func openShell(_ f: LinkedFolders.Folder) {
        if desktopOn { Desktop.shared.newShell(store) } else { store.newSession() }
        store.current?.typeWhenStarted("cd \(LinuxPath.quoted(f.path))\r")
        NotificationCenter.default.post(name: .lxCloseSheets, object: nil)
    }
}
