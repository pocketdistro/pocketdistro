import SwiftUI
import UserNotifications

/// Codex behind the app's own chat window. The program is OpenAI's, unchanged, as Programs
/// installs it: `codex app-server`, the interface it has for editors (one JSON message per
/// line), on a terminal of its own in Linux. Its sign-in, settings and conversations are
/// the same ones the terminal's Codex uses (~/.codex); the app never sees a password.
@MainActor final class CodexAgent: ObservableObject {
    static let shared = CodexAgent()

    enum Phase: Equatable { case off, starting, signIn, ready, stopped(String) }

    struct Change: Equatable { var path: String; var kind: String; var diff: String }

    struct Item: Identifiable, Equatable {
        enum Kind { case user, answer, thinking, command, files, tool, note, error }
        let id: String
        var kind: Kind
        var text = ""
        var output = ""
        var changes: [Change] = []
        var running = false
        var failed = false
    }

    struct Approval: Identifiable, Equatable {
        let id: String                                             // (the request's id, as sent)
        let raw: AnyHashable
        let command: String?                                       // nil: a change to files
        let reason: String
        let itemID: String
        let session: Bool                                          // may be allowed for the whole chat
        var rule: [String] = []                                    // or for good: commands that begin so (Codex keeps it)
        let no: String
    }

    struct Question: Identifiable, Equatable {
        struct Part: Identifiable, Equatable { let id: String; let text: String; let options: [String]; let secret: Bool }
        let id: String
        let raw: AnyHashable
        let parts: [Part]
    }

    struct Chat: Identifiable, Equatable { let id: String; let title: String; let date: Date; let folder: String }
    struct Model: Identifiable, Equatable { let id: String; let name: String; let efforts: [String]; let effort: String }
    struct Step: Equatable { let text: String; let status: String }

    @Published private(set) var phase = Phase.off
    @Published private(set) var items: [Item] = []
    @Published private(set) var approvals: [Approval] = []
    @Published private(set) var question: Question?
    @Published private(set) var plan: [Step] = []
    @Published private(set) var chats: [Chat] = []
    @Published private(set) var models: [Model] = []
    @Published private(set) var account = ""
    @Published private(set) var busy = false
    @Published private(set) var opening = false                    // (an earlier chat is being read)
    @Published private(set) var code: (url: URL, code: String)?    // sign-in with a code
    @Published var problem: String?
    @Published var model = UserDefaults.standard.string(forKey: "codexModel") ?? "" { didSet { UserDefaults.standard.set(model, forKey: "codexModel") } }
    @Published var effort = UserDefaults.standard.string(forKey: "codexEffort") ?? "" { didSet { UserDefaults.standard.set(effort, forKey: "codexEffort") } }
    /// Asks before each command and change (the default), or works without asking.
    @Published var asks = UserDefaults.standard.object(forKey: "codexAsks") as? Bool ?? true { didSet { UserDefaults.standard.set(asks, forKey: "codexAsks") } }
    @Published private(set) var folder = UserDefaults.standard.string(forKey: "codexFolder") ?? "/root"
    @Published private(set) var threadID: String?

    private var turnID: String?
    private var pipe: AgentPipe?
    private var next = 0
    private var waiting: [Int: ([String: Any]?, String?) -> Void] = [:]
    private var signingIn = false

    /// Where Codex is installed (it stays there while it runs), else the default distribution.
    var distro: Distro? { running ?? Launcher.any("codex")?.home }
    private var running: Distro?
    @Published var pictures: [String] = []                         // (for the next message, paths inside Linux; kept likewise)
    @Published var draft = ""                                      // (kept while its window is put aside)
    private var held: [[String: Any]] = []                         // (sent before Codex said that it has begun)
    private var stopSoon = false
    /// Doing something (not waiting for an answer): kept running in the background.
    var working: Bool { busy && approvals.isEmpty && question == nil }

    // MARK: start and stop

    func start() {
        switch phase { case .off, .stopped: break; default: return }
        guard let d = distro else { return }
        phase = .starting
        running = d
        let p = AgentPipe()
        pipe = p
        // (its messages are longer than a terminal's line: raw, and nothing of them echoed)
        let command = "stty raw -echo; printf '\\n\(AgentPipe.ready)\\n'; cd /root; exec codex app-server 2>/tmp/pocket-codex.log"
        let ok = p.open(command, root: d.builtIn ? nil : d.root.path, ready: { [weak self, weak p] in
            guard let self, self.pipe === p else { return }
            self.hello()
        }, messages: { [weak self, weak p] list in
            guard let self, self.pipe === p else { return }
            for m in list { self.receive(m) }
        }, ended: { [weak self, weak p] in
            guard let self, self.pipe === p else { return }
            self.ended()
        })
        if !ok { pipe = nil; phase = .stopped("") }
    }

    func stop() {
        pipe?.close()
        pipe = nil
        reset()
        threadID = nil; items = []; plan = []
        phase = .off
    }

    private func reset() {
        let w = waiting
        waiting = [:]
        for (_, f) in w { f(nil, "") }
        running = nil; held = []; stopSoon = false
        busy = false; approvals = []; question = nil; turnID = nil; opening = false; signingIn = false; code = nil
    }

    private func ended() {
        pipe = nil
        let log = distro.flatMap { try? String(contentsOf: $0.root.appendingPathComponent("tmp/pocket-codex.log"), encoding: .utf8) } ?? ""
        let last = Headless.plain(log).split(separator: "\n").suffix(4).joined(separator: "\n")
        reset()
        lost = threadID != nil
        phase = .stopped(last)
    }

    private func hello() {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1"
        ask("initialize", ["clientInfo": ["name": "pocket_distro", "title": "Pocket Distro", "version": v]]) { [weak self] r, e in
            guard let self else { return }
            guard r != nil else { if let e, !e.isEmpty { self.phase = .stopped(e) }; return }
            self.pipe?.send(["method": "initialized"])
            self.readAccount()
        }
    }

    private func readAccount() {
        ask("account/read", ["refreshToken": false]) { [weak self] r, e in
            guard let self else { return }
            guard let r else { if let e, !e.isEmpty { self.problem = e; self.phase = .signIn }; return }
            let a = r["account"] as? [String: Any]
            self.account = a?["email"] as? String ?? ((a?["type"] as? String) == "apiKey" ? "API key" : "")
            if a == nil, r["requiresOpenaiAuth"] as? Bool ?? true { self.phase = .signIn; return }
            self.code = nil
            if self.lost, let id = self.threadID {                 // (a Codex started again does not know the open chat until it is told)
                self.lost = false
                self.ask("thread/resume", self.rules.merging(["threadId": id]) { $1 }) { [weak self] r, _ in
                    if let self, r == nil, self.threadID == id { self.threadID = nil }   // (then the next message begins a new one)
                }
            }
            self.phase = .ready
            self.readModels()
            self.readChats()
        }
    }

    private func readModels() {
        ask("model/list", [:]) { [weak self] r, _ in
            guard let self, let list = r?["data"] as? [[String: Any]] else { return }
            self.models = list.filter { !($0["hidden"] as? Bool ?? false) }.compactMap { m in
                guard let id = m["model"] as? String ?? m["id"] as? String else { return nil }
                let efforts = (m["supportedReasoningEfforts"] as? [[String: Any]] ?? []).compactMap { $0["reasoningEffort"] as? String }
                return Model(id: id, name: m["displayName"] as? String ?? id, efforts: efforts, effort: m["defaultReasoningEffort"] as? String ?? "")
            }
            if !self.model.isEmpty, !self.models.contains(where: { $0.id == self.model }) { self.model = ""; self.effort = "" }
        }
    }

    func readChats() {
        ask("thread/list", ["limit": 50, "sortKey": "updated_at"]) { [weak self] r, _ in
            guard let self, let list = r?["data"] as? [[String: Any]] else { return }
            self.chats = list.compactMap { t in
                guard let id = t["id"] as? String else { return nil }
                let title = (t["name"] as? String) ?? (t["preview"] as? String) ?? ""
                return Chat(id: id, title: title.isEmpty ? String(localized: "New chat") : title,
                            date: Date(timeIntervalSince1970: (t["updatedAt"] as? NSNumber)?.doubleValue ?? 0), folder: t["cwd"] as? String ?? "")
            }
        }
    }

    // MARK: signing in (Codex's own flow, in Safari)

    func signIn() {
        guard !signingIn else { return }
        signingIn = true
        ask("account/login/start", ["type": "chatgpt"]) { [weak self] r, e in
            guard let self else { return }
            guard let s = r?["authUrl"] as? String, let u = URL(string: s) else { self.signingIn = false; self.problem = e; return }
            Session.presentSafari(u)
            // (closed without signing in: the button works again; Codex drops the old attempt)
            Task { try? await Task.sleep(for: .seconds(5)); self.signingIn = false }
        }
    }

    func signInWithCode() {
        ask("account/login/start", ["type": "chatgptDeviceCode"]) { [weak self] r, e in
            guard let self else { return }
            guard let s = r?["verificationUrl"] as? String, let u = URL(string: s), let c = r?["userCode"] as? String else { self.problem = e; return }
            self.code = (u, c)
        }
    }

    func signIn(key: String) {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { return }
        ask("account/login/start", ["type": "apiKey", "apiKey": k]) { [weak self] r, e in
            if r == nil { self?.problem = e } else { self?.readAccount() }
        }
    }

    func signOut() {
        ask("account/logout", nil) { [weak self] _, e in
            if let e { self?.problem = e; return }
            self?.newChat(); self?.account = ""; self?.phase = .signIn
        }
    }

    // MARK: chats

    private var lost = false                                       // the open chat is one of a Codex that ended
    private var era = 0                                            // raised by newChat: what was asked for the chat before is late
    func newChat(in dir: String? = nil) {
        era += 1; lost = false
        if busy { interrupt() }
        if let old = threadID { ask("thread/unsubscribe", ["threadId": old]) { _, _ in } }
        held = []; stopSoon = false
        threadID = nil; turnID = nil; items = []; plan = []; approvals = []; question = nil; busy = false; opening = false
        if let dir { folder = dir; UserDefaults.standard.set(dir, forKey: "codexFolder") }
    }

    /// Commands run without Codex's own sandbox: it needs Linux kernel features that are not
    /// here, and the whole of Linux is inside the app's sandbox already. So "ask" must mean
    /// asking about everything that is not a plain look at files ("untrusted").
    private var rules: [String: Any] { ["approvalPolicy": asks ? "untrusted" : "never", "sandbox": "danger-full-access", "developerInstructions": about] }

    /// Where it is, told to it (it took "this computer" for a PC with Windows).
    private var about: String {
        "You run inside Pocket Distro, an app on the user's \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"). \"This device\" or \"this computer\" means the \(distro?.name ?? "Linux") system you run in, on it: arm64, no systemd, no Docker, no kernel modules, you are root. The user's screen is small: keep answers short. A web page you make can be shown by starting a local server; the app then offers to open it."
    }

    func open(_ c: Chat) {
        newChat(in: c.folder.isEmpty ? nil : c.folder)
        opening = true
        threadID = c.id
        ask("thread/resume", rules.merging(["threadId": c.id]) { $1 }) { [weak self] r, e in
            guard let self, self.threadID == c.id else { return }
            self.opening = false
            guard let t = r?["thread"] as? [String: Any] else { self.threadID = nil; self.problem = e; return }
            for turn in t["turns"] as? [[String: Any]] ?? [] {
                for i in turn["items"] as? [[String: Any]] ?? [] { self.put(i, running: false) }
            }
        }
    }

    func delete(_ c: Chat) {
        chats.removeAll { $0.id == c.id }
        ask("thread/archive", ["threadId": c.id]) { [weak self] _, e in if let e, !e.isEmpty { self?.problem = e; self?.readChats() } }
        if threadID == c.id { newChat() }
    }

    func send(_ text: String, images: [String] = []) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard phase == .ready, !t.isEmpty || !images.isEmpty else { return }
        var input: [[String: Any]] = images.map { ["type": "localImage", "path": $0] }
        if !t.isEmpty { input.append(["type": "text", "text": t, "text_elements": [Any]()]) }
        // shown at once; Codex's own copy of the message replaces it
        items.append(Item(id: "mine-\(UUID().uuidString)", kind: .user, text: t + (images.isEmpty ? "" : (t.isEmpty ? "" : "\n") + "🖼 \(images.count)")))
        if busy, let threadID, let turnID {                        // while it works: added to what it is doing
            ask("turn/steer", ["threadId": threadID, "expectedTurnId": turnID, "input": input]) { [weak self] _, e in if let e { self?.fail(e) } }
            return
        }
        if busy { held += input; return }
        busy = true
        plan = []
        if let threadID { turn(threadID, input); return }
        var p = rules
        p["cwd"] = folder
        if !model.isEmpty { p["model"] = model }
        let mine = era
        ask("thread/start", p) { [weak self] r, e in
            guard let self else { return }
            guard self.era == mine else {                          // (another chat was opened meanwhile: its message is not sent into that one)
                if let id = (r?["thread"] as? [String: Any])?["id"] as? String { self.ask("thread/unsubscribe", ["threadId": id]) { _, _ in } }
                return
            }
            guard let id = (r?["thread"] as? [String: Any])?["id"] as? String else { self.busy = false; self.fail(e ?? ""); return }
            self.threadID = id
            self.turn(id, input)
        }
    }

    private func turn(_ id: String, _ input: [[String: Any]]) {
        var p: [String: Any] = ["threadId": id, "input": input, "approvalPolicy": asks ? "untrusted" : "never", "sandboxPolicy": ["type": "dangerFullAccess"]]
        if !model.isEmpty { p["model"] = model }
        if !effort.isEmpty { p["effort"] = effort }
        ask("turn/start", p) { [weak self] r, e in
            guard let self, self.threadID == id else { return }
            if let t = (r?["turn"] as? [String: Any])?["id"] as? String { self.turnID = t } else { self.busy = false; self.fail(e ?? "") }
        }
    }

    func interrupt() {
        guard let threadID, let turnID else { if busy { stopSoon = true }; return }
        ask("turn/interrupt", ["threadId": threadID, "turnId": turnID]) { _, _ in }
    }

    // MARK: answers to what it asks

    func answer(_ a: Approval, _ decision: String) {
        approvals.removeAll { $0.id == a.id }
        pipe?.send(["id": a.raw, "result": ["decision": decision]])
    }

    func always(_ a: Approval) {
        if a.session { answer(a, "acceptForSession"); return }
        approvals.removeAll { $0.id == a.id }
        pipe?.send(["id": a.raw, "result": ["decision": ["acceptWithExecpolicyAmendment": ["execpolicy_amendment": a.rule]]]])
    }

    /// Only a look at files (ls, cat, grep…), one plain command: allowed without asking, as Codex
    /// itself does on a computer. Anything a shell could make more of it is asked about.
    static func onlyLooks(_ command: String) -> Bool {
        guard !command.isEmpty, !command.contains(where: { $0.isNewline || "<>;&|$`\\(){}".contains($0) }) else { return false }
        return ["ls", "cat", "head", "tail", "wc", "pwd", "grep"].contains(String(command.split(separator: " ").first ?? ""))
    }

    func answer(_ q: Question, _ answers: [String: String]) {
        question = nil
        pipe?.send(["id": q.raw, "result": ["answers": answers.mapValues { ["answers": [$0]] }]])
    }

    // MARK: messages

    private func ask(_ method: String, _ params: [String: Any]?, _ done: @escaping ([String: Any]?, String?) -> Void) {
        next += 1
        waiting[next] = done
        var m: [String: Any] = ["id": next, "method": method]
        if let params { m["params"] = params }
        pipe?.send(m)
    }

    private func fail(_ s: String) {
        items.append(Item(id: UUID().uuidString, kind: .error, text: s.isEmpty ? String(localized: "Codex did not answer.") : s))
    }

    private func receive(_ m: [String: Any]) {
        let p = m["params"] as? [String: Any] ?? [:]
        guard let method = m["method"] as? String else {           // an answer to something asked
            guard let id = (m["id"] as? NSNumber)?.intValue, let f = waiting.removeValue(forKey: id) else { return }
            if let e = m["error"] as? [String: Any] { f(nil, e["message"] as? String ?? "") } else { f(m["result"] as? [String: Any] ?? [:], nil) }
            return
        }
        if let id = m["id"] { request(method, id, p); return }
        switch method {
        case "account/login/completed":
            signingIn = false
            if p["success"] as? Bool == true {
                Session.dismissSafari()
                readAccount()
            } else if phase == .signIn, code == nil, let e = p["error"] as? String, !e.contains("not completed") { problem = e }
            return
        case "account/updated":
            if phase == .signIn { readAccount() }
            return
        default: break
        }
        guard let t = p["threadId"] as? String, t == threadID else { return }   // (another chat's)
        let itemID = p["itemId"] as? String ?? ""
        switch method {
        case "turn/started":
            busy = true
            turnID = (p["turn"] as? [String: Any])?["id"] as? String
            if stopSoon { stopSoon = false; held = []; interrupt() }
            else if !held.isEmpty, let turnID {
                ask("turn/steer", ["threadId": t, "expectedTurnId": turnID, "input": held]) { [weak self] _, e in if let e { self?.fail(e) } }
                held = []
            }
        case "turn/completed":
            let turn = p["turn"] as? [String: Any] ?? [:]
            busy = false; turnID = nil; approvals = []; question = nil
            for i in items.indices where items[i].running { items[i].running = false }
            items.removeAll { $0.kind == .thinking && $0.text.isEmpty }
            if turn["status"] as? String == "failed", let e = (turn["error"] as? [String: Any])?["message"] as? String, items.last?.text != e { fail(e) }
            if turn["status"] as? String == "interrupted" { items.append(Item(id: UUID().uuidString, kind: .note, text: String(localized: "Stopped."))) }
            readChats()
            tell()
        case "item/started": if let i = p["item"] as? [String: Any] { put(i, running: true) }
        case "item/completed": if let i = p["item"] as? [String: Any] { put(i, running: false) }
        case "item/agentMessage/delta": add(itemID, .answer, p["delta"] as? String ?? "")
        case "item/reasoning/summaryTextDelta": add(itemID, .thinking, p["delta"] as? String ?? "")
        case "item/reasoning/summaryPartAdded": if items.contains(where: { $0.id == itemID && !$0.text.isEmpty }) { add(itemID, .thinking, "\n\n") }
        case "item/commandExecution/outputDelta":
            if let i = items.lastIndex(where: { $0.id == itemID }) {
                items[i].output += p["delta"] as? String ?? ""
                if items[i].output.count > 24_000 { items[i].output = String(items[i].output.suffix(16_000)) }
            }
        case "turn/plan/updated":
            plan = (p["plan"] as? [[String: Any]] ?? []).map { Step(text: $0["step"] as? String ?? "", status: $0["status"] as? String ?? "") }
        case "serverRequest/resolved":
            if let r = p["requestId"] { let k = "\(r)"; approvals.removeAll { $0.id == k }; if question?.id == k { question = nil } }
        case "error":
            if p["willRetry"] as? Bool != true, let e = (p["error"] as? [String: Any])?["message"] as? String { fail(e) }
        default: break
        }
    }

    private func add(_ id: String, _ kind: Item.Kind, _ s: String) {
        if let i = items.lastIndex(where: { $0.id == id }) { items[i].text += s } else { items.append(Item(id: id, kind: kind, text: s, running: true)) }
    }

    /// An item as Codex describes it, new or changed.
    private func put(_ d: [String: Any], running: Bool) {
        guard let id = d["id"] as? String, let type = d["type"] as? String else { return }
        let status = d["status"] as? String ?? ""
        var it = Item(id: id, kind: .tool, running: running)
        it.failed = status == "failed" || status == "declined"
        switch type {
        case "userMessage":
            it.kind = .user; it.running = false
            let parts = d["content"] as? [[String: Any]] ?? []
            it.text = parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
            let pics = parts.filter { ($0["type"] as? String ?? "").lowercased().contains("image") }.count
            if pics > 0 { it.text += (it.text.isEmpty ? "" : "\n") + "🖼 \(pics)" }
            if let i = items.firstIndex(where: { $0.id.hasPrefix("mine-") && $0.text == it.text }) { items[i] = it; return }
        case "agentMessage", "plan": it.kind = .answer; it.text = d["text"] as? String ?? ""
        case "reasoning":
            it.kind = .thinking
            it.text = (d["summary"] as? [String] ?? []).joined(separator: "\n\n")
            if !running && it.text.isEmpty { items.removeAll { $0.id == id }; return }
        case "commandExecution":
            it.kind = .command
            it.text = CodexAgent.plainCommand(d)
            it.output = String((d["aggregatedOutput"] as? String ?? "").suffix(16_000))
            if let c = (d["exitCode"] as? NSNumber)?.intValue, c != 0 { it.failed = true }
        case "fileChange":
            it.kind = .files
            it.changes = (d["changes"] as? [[String: Any]] ?? []).map {
                Change(path: $0["path"] as? String ?? "", kind: ($0["kind"] as? [String: Any])?["type"] as? String ?? "update", diff: $0["diff"] as? String ?? "")
            }
        case "webSearch": it.text = d["query"] as? String ?? String(localized: "Web search"); it.output = "globe"
        case "mcpToolCall", "dynamicToolCall": it.text = d["tool"] as? String ?? type; it.output = "wrench.and.screwdriver"
        case "imageView": it.text = d["path"] as? String ?? ""; it.output = "photo"
        case "contextCompaction": it.kind = .note; it.text = String(localized: "The earlier part of this chat was summarized.")
        default: return
        }
        if let i = items.lastIndex(where: { $0.id == id }) {
            if it.text.isEmpty { it.text = items[i].text }
            if it.output.isEmpty { it.output = items[i].output }
            if it.changes.isEmpty { it.changes = items[i].changes }
            items[i] = it
        } else { items.append(it) }
    }

    /// "/bin/bash -lc 'ls -l'" as "ls -l". For the chat, Codex's own short form (commandActions);
    /// for a permission the command itself: the short form leaves out parts ("| tee FILE").
    private static func plainCommand(_ d: [String: Any], exact: Bool = false) -> String {
        let whole = d["command"] as? String ?? ""
        let acts = exact ? [] : (d["commandActions"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String }
        if acts.count == 1, !acts[0].isEmpty { return acts[0] }
        for shell in ["/bin/bash -lc ", "/usr/bin/bash -lc ", "bash -lc ", "/bin/sh -c "] where whole.hasPrefix(shell) {
            var s = String(whole.dropFirst(shell.count))
            if s.count > 1, let q = s.first, q == "'" || q == "\"", s.last == q { s = String(s.dropFirst().dropLast()) }
            return s
        }
        return whole
    }

    private func request(_ method: String, _ id: Any, _ p: [String: Any]) {
        guard let raw = id as? AnyHashable else { return }
        let key = "\(id)"
        switch method {
        case "item/commandExecution/requestApproval", "item/fileChange/requestApproval":
            let offered = p["availableDecisions"] as? [Any]
            let names = offered?.compactMap { $0 as? String }
            let command = method.hasPrefix("item/command") ? CodexAgent.plainCommand(p, exact: true) : nil
            if let command, CodexAgent.onlyLooks(command) { pipe?.send(["id": raw, "result": ["decision": "accept"]]); return }
            let rule = offered?.compactMap { (($0 as? [String: Any])?["acceptWithExecpolicyAmendment"] as? [String: Any])?["execpolicy_amendment"] as? [String] }.first ?? []
            approvals.append(Approval(id: key, raw: raw, command: command, reason: p["reason"] as? String ?? "", itemID: p["itemId"] as? String ?? "",
                                      session: names?.contains("acceptForSession") ?? true, rule: rule, no: names?.contains("decline") ?? true ? "decline" : "cancel"))
            tell()
        case "item/tool/requestUserInput":
            let parts = (p["questions"] as? [[String: Any]] ?? []).map { q in
                Question.Part(id: q["id"] as? String ?? "", text: q["question"] as? String ?? "",
                              options: (q["options"] as? [[String: Any]] ?? []).compactMap { $0["label"] as? String }, secret: q["isSecret"] as? Bool ?? false)
            }
            question = Question(id: key, raw: raw, parts: parts)
            tell()
        case "mcpServer/elicitation/request":
            pipe?.send(["id": raw, "result": ["action": "decline", "content": NSNull(), "_meta": NSNull()]])
        default:                                                   // (nothing this window can do: said so, not left waiting)
            pipe?.send(["id": raw, "error": ["code": -32601, "message": "not supported by this client"]])
        }
    }

    /// In the background: a note when it is done or needs an answer.
    private func tell() {
        guard UIApplication.shared.applicationState != .active else { return }
        let c = UNMutableNotificationContent()
        c.title = "Codex"
        c.body = approvals.isEmpty && question == nil ? String(localized: "Done for now: waiting for you.") : String(localized: "Codex asks for your permission.")
        c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "codex-chat", content: c, trigger: nil))
    }

    #if DEBUG
    /// CI's screenshot: a chat as it looks at work, without a sign-in.
    func demo() {
        phase = .ready
        items = [Item(id: "1", kind: .user, text: "Add a dark mode to my website"),
                 Item(id: "2", kind: .answer, text: "I'll look at the styles first, then add a **dark** theme that follows the system.\n\n```css\n@media (prefers-color-scheme: dark) {\n  body { background: #111; color: #eee; }\n}\n```"),
                 Item(id: "3", kind: .command, text: "cat style.css", output: "body { background: #fff; }\n"),
                 Item(id: "4", kind: .files, changes: [Change(path: "/root/site/style.css", kind: "update", diff: "@@ -1 +1,4 @@\n body { background: #fff; }\n+@media (prefers-color-scheme: dark) {\n+  body { background: #111; }\n+}")])]
        approvals = [Approval(id: "9", raw: 9, command: "npm test", reason: "", itemID: "5", session: true, no: "decline")]
        busy = true
    }
    #endif
}

/// A program in Linux that speaks JSON lines, on a terminal of its own.
final class AgentPipe: @unchecked Sendable {
    static let ready = "POCKET-READY"
    private let lock = NSLock()
    private var handle: NativeSession?
    private var over = false
    private var buffer = Data()
    private var started = false
    private let out = DispatchQueue(label: "agent-pipe")
    private var onReady: (@MainActor () -> Void)?
    private var onMessages: (@MainActor ([[String: Any]]) -> Void)?
    private var onEnd: (@MainActor () -> Void)?

    func open(_ command: String, root: String?, ready: @escaping @MainActor () -> Void,
              messages: @escaping @MainActor ([[String: Any]]) -> Void, ended: @escaping @MainActor () -> Void) -> Bool {
        onReady = ready; onMessages = messages; onEnd = ended
        let ctx = Unmanaged.passRetained(self).toOpaque()
        let h = lx_session_run(root, command, { ctx, s, n in
            guard let ctx, let s else { return }
            Unmanaged<AgentPipe>.fromOpaque(ctx).takeUnretainedValue().took(Data(bytes: s, count: n))
        }, { ctx in
            guard let ctx else { return }
            Unmanaged<AgentPipe>.fromOpaque(ctx).takeUnretainedValue().ended()
        }, ctx)
        guard let session = NativeSession(h, context: ctx) else { return false }
        lock.withLock { if !over { handle = session } }
        return true
    }

    private func took(_ d: Data) {
        var found: [[String: Any]] = []
        var first = false
        lock.lock()
        guard !over else { lock.unlock(); return }
        buffer.append(d)
        while let n = buffer.firstIndex(of: 10) {
            let line = buffer[buffer.startIndex..<n]
            if !started {
                if String(decoding: line, as: UTF8.self).contains(AgentPipe.ready) { started = true; first = true }
            } else if let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] { found.append(o) }
            buffer = Data(buffer[buffer.index(after: n)...])
        }
        lock.unlock()
        if first { DispatchQueue.main.async { MainActor.assumeIsolated { self.onReady?() } } }
        if !found.isEmpty { DispatchQueue.main.async { MainActor.assumeIsolated { self.onMessages?(found) } } }
    }

    private func ended() {
        lock.lock()
        guard !over else { lock.unlock(); return }
        over = true
        handle = nil
        lock.unlock()
        DispatchQueue.main.async { MainActor.assumeIsolated { self.onEnd?() } }
    }

    /// One message, one line; a long one in pieces, as the terminal's buffer takes them.
    func send(_ m: [String: Any]) {
        guard var d = try? JSONSerialization.data(withJSONObject: m, options: [.withoutEscapingSlashes]) else { return }
        d.append(10)
        out.async { [self] in
            var at = 0
            while at < d.count {
                guard let h = lock.withLock({ over ? nil : handle }) else { return }
                let room = 32_768 - Int(h.use(lx_session_pending))
                if room > 0 {
                    let n = min(room, d.count - at)
                    d.withUnsafeBytes { b in
                        h.use { lx_session_input($0, b.baseAddress!.advanced(by: at).assumingMemoryBound(to: CChar.self), n) }
                    }
                    at += n
                }
                if room <= 0 { usleep(5_000) }
            }
        }
    }

    func close() {
        lock.lock()
        let h = handle
        handle = nil
        over = true
        lock.unlock()
        h?.close()
    }
}
