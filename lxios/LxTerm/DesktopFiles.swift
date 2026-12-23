import CryptoKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// A place in Linux as a window keeps it: "/root" is Debian's, "fedora:/root" another
/// distribution's.
enum LinuxPath {
    static func split(_ s: String) -> (distro: Distro, path: String) {
        guard !s.hasPrefix("/"), let c = s.firstIndex(of: ":"), let d = Distro.all.first(where: { $0.id == s[..<c] }) else { return (.debian, s) }
        return (d, String(s[s.index(after: c)...]))
    }

    static func join(_ d: Distro, _ path: String) -> String { d.builtIn ? path : d.id + ":" + path }

    /// The home folder of the distribution new shells run.
    static var home: String { join(Distro.preferred ?? .debian, "/root") }

    /// Where iOS has it: links followed as Linux would (an absolute one starts at the
    /// distribution's root), /root/Files is the folder shared with the Files app.
    static func host(_ s: String, followLast: Bool = true) -> URL { let (d, p) = split(s); return host(d, p, followLast: followLast) }

    static func host(_ d: Distro, _ path: String, followLast: Bool = true) -> URL {
        var done: [String] = [], todo = Array(path.split(separator: "/").map(String.init).reversed()), hops = 0
        let root = d.root
        while let c = todo.popLast() {
            if c == "." { continue }
            if c == ".." { _ = done.popLast(); continue }
            done.append(c)
            if done == ["root", "Files"] {
                return todo.reversed().reduce(SharedFiles.shared.root) { $0.appendingPathComponent($1) }
            }
            if done.count == 2, done[0] == "mnt", let u = LinkedFolders.place(c) {   // (a folder linked from outside)
                return todo.reversed().reduce(u) { $0.appendingPathComponent($1) }
            }
            guard followLast || !todo.isEmpty, hops < 40 else { continue }
            let here = done.reduce(root) { $0.appendingPathComponent($1) }
            if let to = try? FileManager.default.destinationOfSymbolicLink(atPath: here.path) {
                hops += 1
                done.removeLast()
                if to.hasPrefix("/") { done = [] }
                todo += to.split(separator: "/").map(String.init).reversed()
            }
        }
        return done.reduce(root) { $0.appendingPathComponent($1) }
    }

    /// For a shell: the name between quotes, whatever is in it.
    static func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}

/// A folder in Linux.
struct FilesWindow: View {
    @ObservedObject private var desk = Desktop.shared
    @ObservedObject private var distros = DistroManager.shared
    @EnvironmentObject var store: Store
    let place: String
    let go: (String) -> Void

    struct Item: Identifiable, Equatable { let name: String; let dir: Bool; let size: Int; var id: String { name } }
    private enum Naming { case folder, file, rename(Item) }
    @State private var items: [Item] = []
    @State private var listed = ""                                // the folder they are in
    @State private var asked = 0                                   // (only the last look at the folder counts)
    @AppStorage("filesHidden") private var hidden = false
    @State private var naming: Naming?
    @State private var name = ""
    @State private var deleting: Item?
    @State private var problem: String?
    @State private var preview: URL?
    @State private var importing = false
    @State private var dropping = false

    private var distro: Distro { LinuxPath.split(place).distro }
    private var path: String { LinuxPath.split(place).path }
    private func full(_ n: String) -> String { LinuxPath.join(distro, (path == "/" ? "" : path) + "/" + n) }

    var body: some View {
        VStack(spacing: 0) {
            bar
            List(items) { it in
                Button { open(it) } label: {
                    HStack {
                        Image(systemName: it.dir ? "folder.fill" : symbol(it.name)).foregroundStyle(it.dir ? .blue : .secondary).frame(width: 24)
                        Text(verbatim: it.name).lineLimit(1)
                        Spacer()
                        if !it.dir { Text(ByteCountFormatter.string(fromByteCount: Int64(it.size), countStyle: .file)).font(.caption).foregroundStyle(.secondary) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu { actions(it) }
                .swipeActions { if !top(it) { Button("Delete", role: .destructive) { deleting = it } } }
            }
            .listStyle(.plain)
            .overlay { if items.isEmpty { Text("Nothing here").font(.footnote).foregroundStyle(.secondary) } }
        }
        .task(id: place + "\(hidden)") {                           // (looked at again: programs in Linux change it)
            while !Task.isCancelled { load(); await Pause.main(3) }
        }
        .onDrop(of: [.item], isTargeted: $dropping) { list in      // (files from other apps)
            guard writable() else { return false }
            FileDrop.take(list, into: LinuxPath.host(place)) { r in problem = r.problem; load() }
            return true
        }
        .overlay { if dropping { Rectangle().strokeBorder(.tint, lineWidth: 2).allowsHitTesting(false) } }
        .quickLookPreview($preview)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { take($0) }
        .alert(namingTitle, isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Save") { named() }
            Button("Cancel", role: .cancel) {}
        }
        .alert(Text("Delete \(deleting?.name ?? "")?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) { if let it = deleting, !top(it) { let u = LinuxPath.host(full(it.name), followLast: false); attemptAway { try FileManager.default.removeItem(at: u) } } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("It is deleted for good.") }
        .alert(Text(verbatim: problem ?? ""), isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button("OK", role: .cancel) {} }
    }

    private var bar: some View {
        HStack(spacing: 4) {
            Button { let up = (path as NSString).deletingLastPathComponent; go(LinuxPath.join(distro, up.isEmpty ? "/" : up)) } label: { key("chevron.up") }
                .disabled(path == "/").accessibilityLabel(Text("Up"))
            if distros.installed.count > 1 {
                Menu {
                    ForEach(distros.installed) { d in Button { go(LinuxPath.join(d, "/root")) } label: { Text(verbatim: d.name) } }
                } label: { Text(verbatim: distro.name.components(separatedBy: " ").first ?? distro.name).font(.caption.weight(.semibold)).frame(minHeight: 36) }
            }
            Text(verbatim: path).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            Spacer(minLength: 0)
            Menu {
                Button { name = ""; naming = .file } label: { Label("New File", systemImage: "doc.badge.plus") }
                Button { name = ""; naming = .folder } label: { Label("New Folder", systemImage: "folder.badge.plus") }
                Button { importing = true } label: { Label("Copy from the Files App…", systemImage: "square.and.arrow.down") }
                Divider()
                Toggle("Show Hidden Files", isOn: $hidden)
            } label: { key("plus") }
            .accessibilityLabel(Text("New"))
            Button { desk.newShell(store, distro); store.current?.typeWhenStarted("cd \(LinuxPath.quoted(path))\r") } label: { key("terminal") }
                .accessibilityLabel(Text("Open a shell here"))
        }
        .buttonStyle(.plain).font(.footnote)
        .padding(.horizontal, 6).frame(height: 36)
        .background(Color(white: 0.11))
    }

    private func key(_ s: String) -> some View { Image(systemName: s).frame(width: 36, height: 36).contentShape(Rectangle()) }

    private var namingTitle: Text {
        switch naming {
        case .folder: return Text("New Folder")
        case .rename: return Text("Rename")
        default: return Text("New File")
        }
    }

    @ViewBuilder private func actions(_ it: Item) -> some View {
        if !it.dir { Button { desk.open(.editor(full(it.name))) } label: { Label("Open as Text", systemImage: "doc.text") } }
        if !top(it) { Button { name = it.name; naming = .rename(it) } label: { Label("Rename", systemImage: "pencil") } }
        if !it.dir { ShareLink(item: LinuxPath.host(full(it.name))) { Label("Share", systemImage: "square.and.arrow.up") } }
        Button { UIPasteboard.general.string = (path == "/" ? "" : path) + "/" + it.name } label: { Label("Copy the Path", systemImage: "doc.on.doc") }
        if !top(it) { Button(role: .destructive) { deleting = it } label: { Label("Delete", systemImage: "trash") } }
    }

    /// A linked folder, or the one shared with the Files app: these stay (Settings › Linked Folders unlinks).
    private func top(_ it: Item) -> Bool { LinkedFolders.isTop(LinuxPath.host(full(it.name), followLast: false)) }

    private func type(_ n: String) -> UTType? { UTType(filenameExtension: (n as NSString).pathExtension) }

    private func symbol(_ n: String) -> String {
        guard let t = type(n) else { return "doc.text" }
        if t.conforms(to: .image) { return "photo" }
        if t.conforms(to: .audiovisualContent) { return "play.rectangle" }
        if t.conforms(to: .archive) { return "doc.zipper" }
        if t.conforms(to: .pdf) { return "doc.richtext" }
        return "doc.text"
    }

    /// Text in the editor; anything else as iOS shows it (pictures, PDF, sound, Office files).
    private func open(_ it: Item) {
        if it.dir { go(full(it.name)); return }
        let u = LinuxPath.host(full(it.name))
        if TextFile.isText(u) { desk.open(.editor(full(it.name))) } else { preview = u }
    }

    private func load() {
        asked += 1
        let n = asked, d = distro, p = path, all = hidden
        // (never another folder's list under this one's name: Delete there would hit a file of the same name here)
        if listed != place { items = []; listed = place }
        Task { @MainActor in
            let list = (try? await Pause.look { FilesWindow.list(d, p, all) }) ?? []
            if n == asked, list != items { items = list }
        }
    }

    /// Away from the main thread: a folder can hold thousands of files, or be on a server.
    nonisolated private static func list(_ d: Distro, _ path: String, _ hidden: Bool) -> [Item] {
        let fm = FileManager.default
        let here = LinuxPath.host(d, path)
        let shown = path == "/root" ? [".bashrc", ".profile"] : []
        return ((try? fm.contentsOfDirectory(atPath: here.path)) ?? []).filter { hidden || !$0.hasPrefix(".") || shown.contains($0) }.map { n in
            var a = try? fm.attributesOfItem(atPath: here.appendingPathComponent(n).path)
            if path == "/root" || path == "/mnt" || a?[.type] as? FileAttributeType == .typeSymbolicLink {   // (what it leads to)
                a = try? fm.attributesOfItem(atPath: LinuxPath.host(d, (path == "/" ? "" : path) + "/" + n).path)
            }
            return Item(name: n, dir: a?[.type] as? FileAttributeType == .typeDirectory, size: a?[.size] as? Int ?? 0)
        }
        .sorted { $0.dir != $1.dir ? $0.dir : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func writable() -> Bool {
        guard LinkedFolders.isReadOnly(LinuxPath.host(place)) else { return true }
        problem = String(localized: "\(path) is linked read only. Change it in Settings › Linked Folders.")
        return false
    }

    private func attempt(_ f: () throws -> Void) {
        guard writable() else { return }
        do { try f() } catch { problem = error.localizedDescription }
        load()
    }

    /// What can take long (a large folder deleted, files copied in): the window goes on meanwhile.
    private func attemptAway(_ f: @escaping @Sendable () throws -> Void) {
        guard writable() else { return }
        Task { @MainActor in
            do { try await Pause.work(f) } catch { problem = error.localizedDescription }
            load()
        }
    }

    private func named() {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if n.contains("/") { problem = String(localized: "A name cannot contain “/”."); return }
        guard let what = naming, !n.isEmpty, n != ".", n != ".." else { return }
        let fm = FileManager.default
        let to = LinuxPath.host(full(n), followLast: false)
        if (try? fm.attributesOfItem(atPath: to.path)) != nil { problem = String(localized: "There is already something with this name."); return }
        attempt {
            switch what {
            case .folder: try fm.createDirectory(at: to, withIntermediateDirectories: false)
            case .file: try Data().write(to: to); desk.open(.editor(full(n)))
            case .rename(let it):
                guard !top(it) else { return }
                try fm.moveItem(at: LinuxPath.host(full(it.name), followLast: false), to: to)
                desk.renamed(full(it.name), to: full(n))
            }
        }
    }

    private func take(_ r: Result<[URL], Error>) {
        guard case .success(let list) = r else { return }
        let dir = LinuxPath.host(place)
        attemptAway {                                              // (each one, whatever happens to another; no name is taken twice)
            var failed: Error?
            for u in list {
                let ok = u.startAccessingSecurityScopedResource(); defer { if ok { u.stopAccessingSecurityScopedResource() } }
                do { try FileManager.default.copyItem(at: u, to: FileDrop.free(u.lastPathComponent, in: dir)) } catch { failed = error }
            }
            if let failed { throw failed }
        }
    }
}

/// A text file open in an editor window. The Desktop keeps it, not the window's view: that goes
/// away when the window is put aside, and what was typed went with it.
@MainActor final class TextFile: ObservableObject {
    @Published private(set) var place: String
    @Published var text = ""
    @Published private(set) var saved = ""
    @Published private(set) var problem: String?
    @Published private(set) var readable = false
    @Published var changedOutside = false                          // (by a program in Linux, while this has changes of its own)
    private var stamp: Date?

    init(_ place: String) { self.place = place; load(); takeDraft() }

    var unsaved: Bool { readable && text != saved }
    private var url: URL { LinuxPath.host(place) }
    private var modified: Date? { (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date }

    nonisolated static func isText(_ u: URL) -> Bool {
        guard kind(u) == .typeRegular, let h = try? FileHandle(forReadingFrom: u) else { return true }   // (the editor says why it cannot; a pipe would wait for ever)
        defer { try? h.close() }
        let d = (try? h.read(upToCount: 4096)) ?? Data()
        if d.contains(0) { return false }
        return (0...3).contains { String(data: d.dropLast(min($0, d.count)), encoding: .utf8) != nil }   // (a letter cut in the middle)
    }

    nonisolated private static func kind(_ u: URL) -> FileAttributeType? { (try? FileManager.default.attributesOfItem(atPath: u.path))?[.type] as? FileAttributeType }

    func load() {
        let tooLarge = String(localized: "This file is too large to edit here (over 2 MB). Open it in a shell, for example with less or nano.")
        stamp = modified
        readable = false
        if let k = Self.kind(url), k != .typeRegular { problem = String(localized: "Not a text file."); return }
        if let n = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, n > 2_000_000 { problem = tooLarge; return }   // (before it is read: gigabytes would end the app)
        guard let d = try? Data(contentsOf: url) else { problem = String(localized: "Cannot open this file."); return }
        guard d.count <= 2_000_000 else { problem = tooLarge; return }
        guard !d.contains(0), let t = String(data: d, encoding: .utf8) else { problem = String(localized: "Not a text file."); return }
        text = t; saved = t; problem = nil; readable = true
    }

    /// A program changed the file: shown at once, or said, if there are changes here too.
    func look() {
        guard let m = modified, m != stamp else { return }
        guard readable else { load(); return }                     // (it was caught half written, or was gone for a moment)
        if unsaved { stamp = m; changedOutside = true } else { load() }
    }

    /// Into the file as it is (its permissions stay: a script stays one that runs).
    @discardableResult func save() -> Bool {
        guard readable else { return false }
        let path = LinuxPath.split(place).path
        if LinkedFolders.isReadOnly(url) { problem = String(localized: "\(path) is linked read only. Change it in Settings › Linked Folders."); return false }
        if let m = modified, m != stamp { stamp = m; changedOutside = true; return false }   // (a program wrote it since: said first)
        do { try Data(text.utf8).write(to: url); dropDraft(); saved = text; stamp = modified; problem = nil; changedOutside = false; return true }
        catch { problem = error.localizedDescription; return false }
    }

    /// The file has another name now (renamed in a Files window): what is typed goes there.
    func moved(to p: String) { dropDraft(); place = p }

    // MARK: what was typed and not saved, kept while the app is away: iOS may end it there

    private struct Draft: Codable { var place: String; var text: String; var stamp: Date? }
    private static let drafts = Store.support.appendingPathComponent("drafts", isDirectory: true)
    private var draft: URL { Self.drafts.appendingPathComponent(SHA256.hash(data: Data(place.utf8)).map { String(format: "%02x", $0) }.joined()) }

    func keepDraft() {
        guard unsaved else { dropDraft(); return }
        try? FileManager.default.createDirectory(at: Self.drafts, withIntermediateDirectories: true)
        try? JSONEncoder().encode(Draft(place: place, text: text, stamp: stamp)).write(to: draft, options: .atomic)
    }

    func dropDraft() { try? FileManager.default.removeItem(at: draft) }

    private func takeDraft() {
        guard let d = try? Data(contentsOf: draft), let v = try? JSONDecoder().decode(Draft.self, from: d), v.place == place else { return }
        if !readable {
            guard modified == nil else { return }                  // (deleted meanwhile: what was typed is still here)
            saved = ""; problem = nil; readable = true
        }
        text = v.text
        if let s = v.stamp, let m = modified, abs(m.timeIntervalSince(s)) > 0.001, unsaved { changedOutside = true }
    }
}

/// A text file in an editor window: edit and save (⌘S).
struct EditorWindow: View {
    @ObservedObject var file: TextFile

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(verbatim: LinuxPath.split(file.place).path).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                Spacer()
                if let p = file.problem { Text(verbatim: p).font(.caption).foregroundStyle(.red).lineLimit(1) }
                if file.readable {
                    Button { file.save() } label: { Text(file.unsaved ? "Save" : "Saved").frame(minWidth: 44, minHeight: 36).contentShape(Rectangle()) }
                        .disabled(!file.unsaved).keyboardShortcut("s", modifiers: .command)
                }
            }
            .font(.footnote).padding(.horizontal, 10).frame(height: 36).background(Color(white: 0.11))
            if file.changedOutside {
                HStack {
                    Text("A program changed this file.").font(.caption)
                    Spacer()
                    Button("Load It Again") { file.changedOutside = false; file.load() }.font(.caption.weight(.semibold))
                    Button("Keep Mine") { file.changedOutside = false }.font(.caption)
                }
                .padding(.horizontal, 10).frame(height: 32).background(Color.orange.opacity(0.25))
            }
            if file.readable {
                TextEditor(text: $file.text)
                    .font(.system(size: 14, design: .monospaced))
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .scrollContentBackground(.hidden).background(Color(white: 0.06))
            } else {
                Color(white: 0.06)
            }
        }
        .task { while !Task.isCancelled { file.look(); await Pause.main(2) } }
    }
}
