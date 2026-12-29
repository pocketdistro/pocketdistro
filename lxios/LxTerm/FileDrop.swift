import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Files dragged in from other apps (Files, Photos, a chat): copied into a folder in Linux. Text
/// and links have no file: they are given back, to be typed.
enum FileDrop {
    struct Result { var files: [URL] = []; var text: [String] = []; var problem: String? }

    /// The representation to take: the first one that is a file, as its app prefers it.
    static func fileType(_ p: NSItemProvider) -> String? {
        let types = p.registeredTypeIdentifiers.filter { id in
            guard let t = UTType(id) else { return false }
            return (t.conforms(to: .data) || t.conforms(to: .directory)) && !t.conforms(to: .url)
        }
        // (text selected in an app has no name; a text file has one, or says where it is)
        if p.suggestedName == nil, !p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier), let f = types.first, let t = UTType(f), t.conforms(to: .text), p.canLoadObject(ofClass: NSString.self) { return nil }
        return types.first
    }

    /// `dir`/`name`, or "name 2.txt" when that is taken: nothing is replaced.
    static func free(_ name: String, in dir: URL) -> URL {
        let fm = FileManager.default
        let n = name.isEmpty || name == "." || name == ".." ? "file" : name.replacingOccurrences(of: "/", with: "-")
        let base = (n as NSString).deletingPathExtension, ext = (n as NSString).pathExtension
        var to = dir.appendingPathComponent(n), i = 2
        while (try? fm.attributesOfItem(atPath: to.path)) != nil {
            to = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(i)" : "\(base) \(i).\(ext)")
            i += 1
        }
        return to
    }

    private static let one = NSLock()                              // (two pictures of one name, at once)

    private static func copy(_ u: URL, named name: String, into dir: URL) throws -> URL {
        // under a name of its own first: a half-copied file is never seen under the real one
        let fm = FileManager.default
        let part = dir.appendingPathComponent(".drop-" + UUID().uuidString)
        do {
            try fm.copyItem(at: u, to: part)
            one.lock(); defer { one.unlock() }
            let to = free(name, in: dir)
            try fm.moveItem(at: part, to: to)
            return to
        } catch { try? fm.removeItem(at: part); throw error }
    }

    /// The file's own name where only its address tells it: iOS 26 calls such a copy "Markdown content.md".
    private static func named(_ p: NSItemProvider, then: @escaping (String?) -> Void) {
        guard p.suggestedName == nil, p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
              p.canLoadObject(ofClass: NSURL.self) else { return then(nil) }
        p.loadObject(ofClass: NSURL.self) { o, _ in
            let u = o as? URL
            then(u?.isFileURL == true && u?.lastPathComponent.isEmpty == false ? u?.lastPathComponent : nil)
        }
    }

    static func take(_ providers: [NSItemProvider], into dir: URL, done: @escaping (Result) -> Void) {
        let group = DispatchGroup(), lock = NSLock()
        var files = [URL?](repeating: nil, count: providers.count), text = [String?](repeating: nil, count: providers.count)
        var problem: String?
        func put(_ f: () -> Void) { lock.lock(); f(); lock.unlock() }
        for (i, p) in providers.enumerated() {
            group.enter()
            if let type = fileType(p) {
                named(p) { own in
                    p.loadFileRepresentation(forTypeIdentifier: type) { u, e in   // (u is gone after this block)
                        do {
                            guard let u else { throw e ?? (CocoaError(.fileReadUnknown) as Error) }
                            let to = try copy(u, named: own ?? u.lastPathComponent, into: dir)
                            put { files[i] = to }
                        } catch { put { problem = error.localizedDescription } }
                        group.leave()
                    }
                }
            } else if p.canLoadObject(ofClass: NSURL.self) {
                p.loadObject(ofClass: NSURL.self) { o, _ in put { text[i] = (o as? URL)?.absoluteString }; group.leave() }
            } else if p.canLoadObject(ofClass: NSString.self) {
                p.loadObject(ofClass: NSString.self) { o, _ in put { text[i] = o as? String }; group.leave() }
            } else { group.leave() }
        }
        group.notify(queue: .main) {
            if !files.compactMap({ $0 }).isEmpty { SharedFiles.changed() }
            done(Result(files: files.compactMap { $0 }, text: text.compactMap { $0 }, problem: problem))
        }
    }

    /// As a terminal on a Mac types a dropped file: spaces and the like with a backslash.
    static func escaped(_ s: String) -> String {
        var o = ""
        for c in s.unicodeScalars {
            if c.isASCII, !CharacterSet.alphanumerics.contains(c), !"/._-+,:@%=".unicodeScalars.contains(c) { o += "\\" }
            o.unicodeScalars.append(c)
        }
        return o
    }

    static let types: [UTType] = [.item, .url, .text]
}

/// Takes drops for a terminal's view.
final class TerminalDrop: NSObject, UIDropInteractionDelegate {
    private weak var session: Session?
    init(_ s: Session) { session = s }

    private func mark(_ v: UIView?, _ on: Bool) {
        v?.layer.borderColor = UIColor.tintColor.cgColor
        v?.layer.borderWidth = on ? 2 : 0
    }

    func dropInteraction(_ i: UIDropInteraction, canHandle s: UIDropSession) -> Bool { s.hasItemsConforming(toTypeIdentifiers: FileDrop.types.map(\.identifier)) }
    func dropInteraction(_ i: UIDropInteraction, sessionDidEnter s: UIDropSession) { mark(i.view, true) }
    func dropInteraction(_ i: UIDropInteraction, sessionDidUpdate s: UIDropSession) -> UIDropProposal { UIDropProposal(operation: .copy) }
    func dropInteraction(_ i: UIDropInteraction, sessionDidExit s: UIDropSession) { mark(i.view, false) }
    func dropInteraction(_ i: UIDropInteraction, sessionDidEnd s: UIDropSession) { mark(i.view, false) }
    func dropInteraction(_ i: UIDropInteraction, performDrop s: UIDropSession) {
        mark(i.view, false)
        session?.dropped(s.items.map(\.itemProvider))
    }
}

extension Session {
    /// The folder a dropped file goes to: the one its shell, or the program in it, is in.
    func dropFolder() -> (path: String, host: URL) {
        let shared = ("/root/Files", SharedFiles.shared.root)
        guard !accelerated, let handle else { return shared }      // (⚡: its own system; /root/Files is what it shares)
        var b = [CChar](repeating: 0, count: 1024)
        guard handle.use({ lx_session_cwd($0, &b, b.count) }) == 0 else { return shared }
        var path = String(cString: b)
        if ["/proc", "/dev", "/sys"].contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { path = "/root" }
        let host = LinuxPath.host(distro, path)
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: host.path, isDirectory: &dir), dir.boolValue else { return shared }
        return (path, host)
    }

    /// Files dropped on the terminal are copied into the folder it is in. A program that takes
    /// pastes (Claude Code, an editor) gets their paths typed, as on a Mac; at the prompt a line says
    /// where they are. Text and links are typed.
    func dropped(_ providers: [NSItemProvider], done: (() -> Void)? = nil) {
        guard !exited else { done?(); return }
        let (path, host) = dropFolder()
        if LinkedFolders.isReadOnly(host), providers.contains(where: { FileDrop.fileType($0) != nil }) {
            notice(String(localized: "\(path) is linked read only. Change it in Settings › Linked Folders.")); done?(); return
        }
        FileDrop.take(providers, into: host) { [weak self] r in
            defer { done?() }
            guard let self else { return }
            let at = path == "/" ? "/" : path + "/"
            var name = [CChar](repeating: 0, count: 64)
            if let h = self.handle { h.use { lx_session_title($0, &name, name.count) } }
            let program = String(cString: name), t = self.view.getTerminal()
            let types = t.bracketedPasteMode && !self.atPrompt(program) && !["ssh", "mosh-client", "tmux"].contains(program)
            if !r.files.isEmpty {
                if types { self.pasteText(r.files.map { FileDrop.escaped(at + $0.lastPathComponent) }.joined(separator: " ") + " ") }
                else if !t.isCurrentBufferAlternate { self.notice(String(localized: "Added: \(r.files.map { at + $0.lastPathComponent }.joined(separator: ", "))")) }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
            if !r.text.isEmpty { self.pasteText(r.text.joined(separator: "\n")) }
            if let p = r.problem { self.notice(String(localized: "Could not copy the file: \(p)")) }
        }
    }

    /// Text given to the program as a paste, so that its line breaks do not run it.
    private func pasteText(_ s: String) {
        let clean = s.replacingOccurrences(of: "\u{1b}", with: "").replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
        if view.getTerminal().bracketedPasteMode { sendKeys(Array("\u{1b}[200~\(clean)\u{1b}[201~".utf8)) }
        else { sendKeys(Array(clean.utf8)) }
    }
}

extension Desktop {
    /// Dropped on the desktop itself: into the home folder, shown in its window.
    func dropped(_ providers: [NSItemProvider]) {
        let home = LinuxPath.home
        FileDrop.take(providers, into: LinuxPath.host(home)) { r in
            if let p = r.problem { self.dropProblem = p }
            guard !r.files.isEmpty else { return }
            if let i = self.windows.firstIndex(where: { $0.kind == .files(home) }) {
                self.windows[i].minimized = false
                self.focus(self.windows[i].id, keyboard: false)
            } else { self.open(.files(home)) }
        }
    }
}
