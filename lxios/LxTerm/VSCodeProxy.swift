import Foundation
import Network

/// VS Code's page goes through this small server in the app (localhost:8081): the files that
/// never change for a version of VS Code (its JavaScript, styles, icons, fonts: thousands of
/// requests on the first open) come straight from disk, read by the app; everything else
/// (the page, its live connection, files of the project) goes on to code-server (8080),
/// running in Debian on the interpreter. code-server alone sends them through Node, which
/// the interpreter makes slow.
final class VSCodeProxy: @unchecked Sendable {
    static let shared = VSCodeProxy()
    static let port: UInt16 = 8081
    static let upstream: UInt16 = 8080

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "pocketdistro.vscode-proxy", qos: .userInitiated, attributes: .concurrent)
    private let lock = NSLock()
    private(set) var ready = false
    private static let trace = ProcessInfo.processInfo.environment["VSCODE_PROXY_LOG"] != nil   // (tests/proxy)
    private static func log(_ s: @autoclosure () -> String) { if trace { print("proxy:", s()); fflush(stdout) } }

    /// code-server's folder inside Debian (Programs: /opt/pocketdistro/code-server).
    private var root: URL { Distro.debian.root.appendingPathComponent("opt/pocketdistro/code-server", isDirectory: true).resolvingSymlinksInPath() }

    func start() {
        lock.lock(); defer { lock.unlock() }
        guard listener == nil else { return }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: VSCodeProxy.port)!)
        params.allowLocalEndpointReuse = true
        guard let l = try? NWListener(using: params) else { return }
        l.newConnectionHandler = { [weak self] c in self?.serve(c) }
        l.stateUpdateHandler = { [weak self] s in
            if case .ready = s { self?.ready = true }
            if case .failed = s {                                  // (iOS took it while the app was away: again, in a moment)
                guard let self else { return }
                self.ready = false; self.lock.lock(); self.listener?.cancel(); self.listener = nil; self.lock.unlock()
                self.queue.asyncAfter(deadline: .now() + 1) { self.start() }
            }
        }
        l.start(queue: queue)
        listener = l
    }

    // MARK: requests

    private func serve(_ c: NWConnection) {
        c.start(queue: queue)
        readHead(c, Data())
    }

    private static let end = Data("\r\n\r\n".utf8)

    /// An Upgrade header (a WebSocket). On bytes: in a Swift String "\r\n" is one character,
    /// so looking for "\nupgrade:" there never matched, and VS Code's live connection was
    /// closed like a plain request (the 1006 errors of build 113).
    static func isUpgrade(_ head: Data) -> Bool {
        let t = Array(String(decoding: head, as: UTF8.self).lowercased().utf8), k = Array("\nupgrade:".utf8)
        guard t.count >= k.count else { return false }
        for i in 0...(t.count - k.count) where t[i] == 0x0a && Array(t[i..<(i + k.count)]) == k { return true }
        return false
    }

    private func readHead(_ c: NWConnection, _ buffer: Data) {
        if let r = buffer.range(of: VSCodeProxy.end) {
            handle(c, head: buffer[..<r.upperBound], rest: buffer[r.upperBound...])
            return
        }
        if buffer.count > 64 * 1024 { c.cancel(); return }
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] d, _, done, err in
            guard let self else { return }
            var b = buffer
            if let d { b.append(d) }
            if b.range(of: VSCodeProxy.end) != nil { self.readHead(c, b); return }
            if done || err != nil { c.cancel(); return }
            self.readHead(c, b)
        }
    }

    private func handle(_ c: NWConnection, head: Data, rest: Data) {
        let text = String(decoding: head, as: UTF8.self)
        let first = text.prefix { $0 != "\r" }.split(separator: " ")
        let method = first.first.map(String.init) ?? ""
        let path = first.count > 1 ? String(first[1]) : "/"
        if method == "GET", let f = staticFile(path), let body = try? Data(contentsOf: f, options: .mappedIfSafe) {
            var h = "HTTP/1.1 200 OK\r\nContent-Type: \(VSCodeProxy.type(f.pathExtension))\r\nContent-Length: \(body.count)\r\n"
            h += "Cache-Control: public, max-age=31536000, immutable\r\n\r\n"
            var out = Data(h.utf8); out.append(body)
            c.send(content: out, completion: .contentProcessed { [weak self] e in
                if e == nil { self?.readHead(c, Data(rest)) } else { c.cancel() }
            })
            return
        }
        VSCodeProxy.log("\(method) \(path.prefix(120)) upgrade=\(VSCodeProxy.isUpgrade(head)) rest=\(rest.count)")
        forward(c, head: head, rest: rest, upgrade: VSCodeProxy.isUpgrade(head))
    }

    /// The request to code-server as it came (one request per connection, so the browser's
    /// next request on a new connection may again be a file from disk); a WebSocket stays open.
    private func forward(_ c: NWConnection, head: Data, rest: Data, upgrade: Bool) {
        var h = String(decoding: head, as: UTF8.self)
        if !upgrade {
            h = h.split(separator: "\r\n", omittingEmptySubsequences: false)
                .filter { !$0.lowercased().hasPrefix("connection:") && !$0.lowercased().hasPrefix("keep-alive:") }
                .joined(separator: "\r\n")
            if let r = h.range(of: "\r\n\r\n") { h.replaceSubrange(r, with: "\r\nConnection: close\r\n\r\n") }
        }
        var first = Data(h.utf8); first.append(rest)
        let up = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: VSCodeProxy.upstream)!, using: .tcp)
        up.stateUpdateHandler = { [unowned up] s in
            if upgrade { VSCodeProxy.log("upstream ws state \(s)") }
            switch s {
            case .waiting: up.cancel(); c.cancel()                 // (nobody listens: said at once, not waited for)
            case .failed, .cancelled: c.cancel()
            default: break
            }
        }
        up.start(queue: queue)
        up.send(content: first, completion: .contentProcessed { [weak self] e in
            guard let self, e == nil else { c.cancel(); up.cancel(); return }
            self.pipe(c, up, upgrade ? "ws>" : nil)
            self.pipe(up, c, upgrade ? "ws<" : nil)
        })
    }

    private func pipe(_ from: NWConnection, _ to: NWConnection, _ tag: String? = nil) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] d, _, done, err in
            if let tag { VSCodeProxy.log("\(tag) \(d?.count ?? 0) bytes done=\(done) err=\(String(describing: err))\(tag == "ws<" && (d?.first == 0x48) ? " " + String(decoding: d!.prefix(80), as: UTF8.self).replacingOccurrences(of: "\r\n", with: " | ") : "")") }
            if let d, !d.isEmpty {
                to.send(content: d, completion: .contentProcessed { e in
                    if e != nil { from.cancel(); to.cancel(); return }
                    if done { to.send(content: nil, isComplete: true, completion: .contentProcessed { _ in to.cancel() }); from.cancel(); return }
                    self?.pipe(from, to, tag)
                })
                return
            }
            if done || err != nil {
                to.send(content: nil, isComplete: true, completion: .contentProcessed { _ in to.cancel() })
                from.cancel()
                return
            }
            self?.pipe(from, to, tag)
        }
    }

    // MARK: files

    /// /stable-COMMIT/static/X → lib/vscode/X; /_static/X → X; only existing files inside
    /// code-server's folder, else nil (code-server answers).
    private func staticFile(_ raw: String) -> URL? {
        let path = String(raw.prefix { $0 != "?" && $0 != "#" })
        var rel: String?
        let parts = path.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: true)
        if parts.count == 3, parts[1] == "static", parts[0].hasPrefix("stable-") || parts[0].hasPrefix("insider-") {
            rel = "lib/vscode/" + parts[2]
        } else if path.hasPrefix("/_static/") {
            rel = String(path.dropFirst("/_static/".count))
        }
        guard let r = rel?.removingPercentEncoding, !r.contains("..") else { return nil }
        let base = root
        let f = base.appendingPathComponent(r).standardizedFileURL
        var dir: ObjCBool = false
        guard f.path.hasPrefix(base.path + "/"), FileManager.default.fileExists(atPath: f.path, isDirectory: &dir), !dir.boolValue else { return nil }
        return f
    }

    private static func type(_ ext: String) -> String {
        switch ext.lowercased() {
        case "js", "mjs": return "application/javascript"
        case "css": return "text/css"
        case "json", "map": return "application/json"
        case "html", "htm": return "text/html; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "ico": return "image/x-icon"
        case "woff2": return "font/woff2"
        case "woff": return "font/woff"
        case "ttf": return "font/ttf"
        case "wasm": return "application/wasm"
        case "txt", "md": return "text/plain; charset=utf-8"
        default: return "application/octet-stream"
        }
    }
}
