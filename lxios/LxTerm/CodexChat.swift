import PhotosUI
import SwiftUI

/// Codex in a window of the app's own: the conversation, what it runs and changes, and its
/// questions as buttons. CodexAgent has the conversation; this only draws it.
struct CodexChat: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var agent = CodexAgent.shared
    @ObservedObject private var programs = ProgramManager.shared
    @State private var showChats = false
    @State private var askKey = false
    @State private var key = ""
    @State private var photos: [PhotosPickerItem] = []
    @State private var images: [String] = []                       // (paths inside Linux)
    @FocusState private var typing: Bool
    @State private var follow = true                               // (the end stays in sight until the reader scrolls up)

    private var program: Program? { Program.all.first { $0.id == "codex" } }
    private var installed: Bool { Launcher.installed().contains { $0.id == "codex" } }

    var body: some View {
        let _ = programs.revision
        VStack(spacing: 0) {
            switch agent.phase {
            case .ready: chat
            case .signIn: signIn
            case .starting: welcome { ProgressView(); Text("Starting Codex…").font(.footnote).foregroundStyle(.secondary) }
            case .stopped(let log): stopped(log)
            case .off: if installed { welcome { ProgressView() } } else { install }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.07))
        .tint(.green)
        .onAppear { if installed { agent.start() } }
        .onChange(of: programs.revision) { _, _ in if installed { agent.start() } }
        .alert("Codex", isPresented: Binding(get: { agent.problem != nil }, set: { if !$0 { agent.problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(verbatim: agent.problem ?? "") }
        .alert("Sign In with an API Key", isPresented: $askKey) {
            SecureField("API key", text: $key)
            Button("Sign In") { agent.signIn(key: key); key = "" }
            Button("Cancel", role: .cancel) { key = "" }
        } message: { Text("Codex keeps it in Linux on this device. Usage is billed to your OpenAI account.") }
        .sheet(isPresented: $showChats) { ChatsList() }
    }

    // MARK: before a chat

    private func welcome<C: View>(@ViewBuilder _ more: () -> C) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "brain").font(.system(size: 46, weight: .light)).foregroundStyle(.tint)
            Text(verbatim: "Codex").font(.title2.bold())
            more()
        }
        .padding().frame(maxWidth: 420, maxHeight: .infinity)
    }

    private var install: some View {
        welcome {
            Text("OpenAI's coding agent. It works on the files in Linux on this device.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let p = program, let d = agent.distro {
                if let f = programs.progress[programs.key(p, d)] {
                    ProgressView(value: f).frame(maxWidth: 240)
                } else {
                    Button("Download Codex") { programs.install(p, into: d) }.buttonStyle(.borderedProminent)
                }
                if let f = programs.failure { Text(verbatim: f).font(.caption).foregroundStyle(.red) }
            }
        }
    }

    private var signIn: some View {
        welcome {
            Text("Sign in once with your own account. Codex does it itself, on OpenAI's page.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let c = agent.code {
                Text("Copy this code, then enter it on the page:").font(.footnote)
                HStack(spacing: 10) {
                    Text(verbatim: c.code).font(.title2.monospaced().bold()).textSelection(.enabled)
                    CopyButton(text: c.code)
                }
                Button("Open the Page") { UIPasteboard.general.string = c.code; Session.presentSafari(c.url) }.buttonStyle(.borderedProminent)
            } else {
                Button { agent.signIn() } label: { Text("Sign in with ChatGPT").frame(maxWidth: 260) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
            }
            Menu("Other ways to sign in") {
                Button("With a Code") { agent.signInWithCode() }
                Button("With an API Key") { askKey = true }
            }
            .font(.footnote)
        }
    }

    private func stopped(_ log: String) -> some View {
        welcome {
            Text("Codex stopped.").font(.footnote.weight(.semibold)).foregroundStyle(.orange)
            if !log.isEmpty {
                Text(verbatim: log).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    .padding(10).background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.05)))
            }
            Button("Start Again") { agent.start() }.buttonStyle(.borderedProminent)
            Button("Open in the Terminal") { terminal() }.font(.footnote)
        }
    }

    // MARK: the chat

    private var chat: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if agent.items.isEmpty { empty }
                    ForEach(agent.items) { ItemRow(item: $0) }
                    if agent.busy && agent.approvals.isEmpty && agent.question == nil { Working() }
                    Color.clear.frame(height: 1).id("end").onAppear { follow = true }
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .frame(maxWidth: 760).frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { if $0.translation.height > 12 { follow = false } })
            .onChange(of: agent.items.count) { _, _ in
                if agent.items.last?.kind == .user { follow = true }
                if follow { withAnimation(.easeOut(duration: 0.2)) { scroll.scrollTo("end", anchor: .bottom) } }
            }
            .onChange(of: agent.items.last) { _, _ in if follow { scroll.scrollTo("end", anchor: .bottom) } }   // (an answer grows)
            .onChange(of: agent.busy) { _, _ in if follow { scroll.scrollTo("end", anchor: .bottom) } }
            .onChange(of: typing) { _, _ in                        // the keyboard comes: once it is up
                guard follow else { return }
                Task { try? await Task.sleep(for: .milliseconds(350)); withAnimation(.easeOut(duration: 0.2)) { scroll.scrollTo("end", anchor: .bottom) } }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 10) {
            if agent.opening { ProgressView().frame(maxWidth: .infinity) } else {
                Text("What should we build?").font(.title2.bold())
                ForEach(CodexChat.ideas, id: \.self) { s in
                    Button { agent.draft = s; typing = true } label: {
                        Text(verbatim: s).font(.subheadline).multilineTextAlignment(.leading)
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .background(RoundedRectangle(cornerRadius: 12).fill(.white.opacity(0.07)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.top, 24)
    }

    private static let ideas = [String(localized: "Make a small website and show it to me"),
                                String(localized: "Explain what the files in this folder do"),
                                String(localized: "Write a Python script that renames my photos by date")]

    private var header: some View {
        HStack(spacing: 4) {
            round("clock.arrow.circlepath", "Earlier chats") { agent.readChats(); showChats = true }
            Menu {
                Section("Folder") {
                    ForEach(folders(), id: \.self) { f in
                        Button { agent.newChat(in: f) } label: {
                            if f == agent.folder { Label(f, systemImage: "checkmark") } else { Text(verbatim: f) }
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "folder")
                    Text(verbatim: (agent.folder as NSString).lastPathComponent == "root" ? String(localized: "Home Folder") : (agent.folder as NSString).lastPathComponent).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption2)
                }
                .font(.footnote.weight(.medium)).foregroundStyle(.primary)
                .padding(.horizontal, 12).frame(height: 36)
                .modifier(PocketGlass(shape: Capsule(), interactive: true))
            }
            .buttonStyle(.plain)
            Spacer(minLength: 4)
            Menu {
                if !agent.models.isEmpty {
                    Picker("Model", selection: $agent.model) {
                        Text("Default").tag("")
                        ForEach(agent.models) { Text(verbatim: $0.name).tag($0.id) }
                    }
                    .pickerStyle(.menu)
                    let efforts = agent.models.first { $0.id == agent.model }?.efforts ?? agent.models.first?.efforts ?? []
                    Picker("Thinking", selection: $agent.effort) {
                        Text("Default").tag("")
                        ForEach(efforts, id: \.self) { Text(verbatim: effortName($0)).tag($0) }
                    }
                    .pickerStyle(.menu)
                }
                Toggle("Ask before running commands", isOn: $agent.asks)
                Divider()
                Button { terminal() } label: { Label("Open in the Terminal", systemImage: "terminal") }
                Section(agent.account) {
                    Button(role: .destructive) { agent.signOut() } label: { Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right") }
                }
            } label: { disc("slider.horizontal.3") }                   // (a menu's glass takes its label's whole frame)
            .buttonStyle(.plain)
            .frame(width: 42, height: 42)
            .accessibilityLabel(Text("Options"))
            round("square.and.pencil", "New chat") { agent.newChat(); typing = true }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .frame(maxWidth: 780).frame(maxWidth: .infinity)
        .background { shade(.top) }
    }

    /// The conversation fades out under the buttons (its words were read through them).
    private func shade(_ edge: UnitPoint) -> some View {
        let c = Color(white: 0.07)
        return LinearGradient(stops: [.init(color: c, location: 0), .init(color: c.opacity(0.92), location: 0.7), .init(color: c.opacity(0), location: 1)],
                              startPoint: edge, endPoint: edge == .top ? .bottom : .top)
            .allowsHitTesting(false)
    }

    private func disc(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
            .frame(width: 36, height: 36)
            .modifier(PocketGlass(shape: Circle(), interactive: true))
    }

    private func circle(_ symbol: String) -> some View {
        disc(symbol).frame(width: 42, height: 42).contentShape(Rectangle())
    }

    private func round(_ symbol: String, _ label: LocalizedStringKey, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { circle(symbol) }.buttonStyle(.plain).accessibilityLabel(Text(label))
    }

    private func folders() -> [String] {
        guard let r = agent.distro?.root else { return ["/root"] }
        let home = r.appendingPathComponent("root")
        let inside = ((try? FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false }
            .map { "/root/" + $0.lastPathComponent }.sorted()
        return ["/root"] + inside.prefix(30)
    }

    private var footer: some View {
        VStack(spacing: 8) {
            if !agent.plan.isEmpty && agent.busy { PlanView(steps: agent.plan) }
            if let q = agent.question { QuestionCard(question: q).id(q.id) }
            if let a = agent.approvals.first { ApprovalCard(approval: a, changes: agent.items.first { $0.id == a.itemID }?.changes ?? []) }
            composer
        }
        .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 8)
        .frame(maxWidth: 780).frame(maxWidth: .infinity)
        .background { shade(.bottom) }
        .animation(.spring(duration: 0.3), value: agent.approvals)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !images.isEmpty {
                HStack(spacing: 6) {
                    ForEach(images, id: \.self) { p in
                        Button { images.removeAll { $0 == p } } label: {
                            Label((p as NSString).lastPathComponent, systemImage: "xmark.circle.fill").font(.caption).lineLimit(1)
                        }
                        .buttonStyle(.bordered).controlSize(.small)
                    }
                }
                .padding(.leading, 8)
            }
            HStack(alignment: .bottom, spacing: 4) {
                PhotosPicker(selection: $photos, maxSelectionCount: 4, matching: .images) {
                    Image(systemName: "plus").font(.body.weight(.medium)).foregroundStyle(.secondary).frame(width: 38, height: 38).contentShape(Rectangle())
                }
                .accessibilityLabel(Text("Add photos"))
                TextField(agent.busy ? "Add to what it is doing…" : "Ask Codex…", text: $agent.draft, axis: .vertical)
                    .lineLimit(1...6).focused($typing).padding(.vertical, 9)
                    .onSubmit { send() }                           // (a hardware keyboard's Return)
                if agent.busy && agent.draft.isEmpty {
                    button("stop.fill", "Stop", .red) { agent.interrupt() }
                } else {
                    button("arrow.up", "Send", .green) { send() }
                        .disabled(agent.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && images.isEmpty)
                }
            }
        }
        .padding(5)
        .modifier(PocketGlass(shape: RoundedRectangle(cornerRadius: 24), fallback: AnyShapeStyle(Color(white: 0.17))))
        .onChange(of: photos) { _, p in if !p.isEmpty { Task { await take(p) } } }
    }

    private func button(_ symbol: String, _ label: LocalizedStringKey, _ c: Color, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.body.weight(.bold)).foregroundStyle(.white)
                .frame(width: 34, height: 34).background(Circle().fill(c.opacity(0.85)))
                .frame(width: 38, height: 38).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(Text(label))
    }

    private func send() {
        guard !agent.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty else { return }
        agent.send(agent.draft, images: images)
        agent.draft = ""; images = []
        UINotificationFeedbackGenerator().prepare()
    }

    /// The photos picked, as JPEG files in Linux's /tmp for Codex to open.
    private func take(_ p: [PhotosPickerItem]) async {
        photos = []
        guard let root = agent.distro?.root else { return }
        for i in p {
            guard let d = try? await i.loadTransferable(type: Data.self), let img = UIImage(data: d) else { continue }
            let k = min(1, 1600 / max(img.size.width, img.size.height, 1))
            let size = CGSize(width: img.size.width * k, height: img.size.height * k)
            let f = UIGraphicsImageRendererFormat(); f.scale = 1
            let small = UIGraphicsImageRenderer(size: size, format: f).jpegData(withCompressionQuality: 0.85) { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
            let path = "/tmp/photo-\(UUID().uuidString.prefix(6)).jpg"
            if (try? small.write(to: root.appendingPathComponent(String(path.dropFirst())))) != nil { images.append(path) }
        }
    }

    private func terminal() {
        guard let l = Launcher.known.first(where: { $0.id == "codex" }) else { return }
        Desktop.shared.launchInTerminal(l, store)
    }
}

// MARK: - one entry

private struct ItemRow: View {
    let item: CodexAgent.Item
    @State private var open = false

    var body: some View {
        switch item.kind {
        case .user:
            Text(verbatim: item.text).textSelection(.enabled)
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 18).fill(Color.green.opacity(0.28)))
                .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 40)
        case .answer:
            AnswerText(text: item.text)
        case .thinking:
            if !item.text.isEmpty {
                fold(symbol: "lightbulb", title: Text(item.running ? "Thinking…" : "Thought about it")) {
                    AnswerText(text: item.text).font(.footnote).foregroundStyle(.secondary)
                }
            }
        case .command:
            fold(symbol: "terminal", title: Text(verbatim: item.text).font(.footnote.monospaced())) {
                VStack(alignment: .leading, spacing: 6) {
                    code("$ " + item.text)
                    if !item.output.isEmpty { code(Headless.plain(item.output)) }
                    else if item.failed { Text("It failed and printed nothing.").font(.caption).foregroundStyle(.secondary) }
                }
            }
        case .files:
            VStack(alignment: .leading, spacing: 8) { ForEach(Array(item.changes.enumerated()), id: \.offset) { DiffView(change: $0.element) } }
        case .tool:
            Label { Text(verbatim: item.text).lineLimit(2) } icon: { Image(systemName: item.output.isEmpty ? "wrench.and.screwdriver" : item.output) }
                .font(.footnote).foregroundStyle(.secondary)
        case .note:
            Text(verbatim: item.text).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
        case .error:
            Label { Text(verbatim: item.text).textSelection(.enabled) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                .font(.footnote).foregroundStyle(.orange)
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12).fill(.orange.opacity(0.1)))
        }
    }

    private func code(_ s: String) -> some View {
        Text(verbatim: s).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fold<C: View>(symbol: String, title: Text, @ViewBuilder _ inside: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.easeOut(duration: 0.18)) { open.toggle() } } label: {
                HStack(spacing: 8) {
                    Image(systemName: symbol).font(.caption).foregroundStyle(.secondary).frame(width: 18)
                    title.lineLimit(1).font(.footnote).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if item.running { ProgressView().controlSize(.mini) }
                    else if item.failed { Image(systemName: "xmark.circle.fill").font(.caption).foregroundStyle(.red) }
                    else if item.kind == .command { Image(systemName: "checkmark").font(.caption).foregroundStyle(.green) }
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary).rotationEffect(.degrees(open ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open { inside() }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 12).fill(.white.opacity(0.05)))
    }
}

/// Its answer: paragraphs, headings and lists with their emphasis, code in boxes with Copy.
struct AnswerText: View {
    let text: String

    private struct Part: Identifiable { let id: Int; let code: Bool; let lang: String; let text: String }

    private var parts: [Part] {
        var out: [Part] = [], lines: [Substring] = [], lang = "", inCode = false
        func close() {
            let t = lines.joined(separator: "\n")
            if inCode || !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(Part(id: out.count, code: inCode, lang: lang, text: t)) }
            lines = []
        }
        for l in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") {
                close()
                inCode.toggle()
                lang = inCode ? String(t.dropFirst(3)) : ""
            } else { lines.append(l) }
        }
        close()
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(parts) { p in
                if p.code {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text(verbatim: p.lang).font(.caption2).foregroundStyle(.secondary)
                            Spacer()
                            CopyButton(text: p.text)
                        }
                        .padding(.leading, 12)
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(verbatim: p.text).font(.caption.monospaced()).textSelection(.enabled).padding(.horizontal, 12).padding(.bottom, 10)
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: 12).fill(.black.opacity(0.45)))
                } else {
                    Text(AnswerText.styled(p.text)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private static func styled(_ s: String) -> AttributedString {
        var out = AttributedString()
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let lines = s.trimmingCharacters(in: .newlines).components(separatedBy: "\n")
        for (n, line) in lines.enumerated() {
            var l = line, bold = false
            let t = l.trimmingCharacters(in: .whitespaces)
            if let h = t.range(of: "^#{1,6} ", options: .regularExpression) { l = String(t[h.upperBound...]); bold = true }
            else if t.hasPrefix("- ") || t.hasPrefix("* ") { l = l.prefix { $0 == " " } + "•  " + t.dropFirst(2) }
            var a = (try? AttributedString(markdown: l, options: opts)) ?? AttributedString(l)
            if bold { a.font = .headline }
            out += a
            if n < lines.count - 1 { out += AttributedString("\n") }
        }
        return out
    }
}

private struct CopyButton: View {
    let text: String
    @State private var done = false
    var body: some View {
        Button { UIPasteboard.general.string = text; done = true; Task { try? await Task.sleep(for: .seconds(1.5)); done = false } } label: {
            Image(systemName: done ? "checkmark" : "doc.on.doc").font(.caption).foregroundStyle(.secondary).frame(width: 40, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(Text("Copy"))
    }
}

private struct DiffView: View {
    let change: CodexAgent.Change
    @State private var open = false

    private var lines: [String] { change.diff.components(separatedBy: "\n").filter { !$0.hasPrefix("+++") && !$0.hasPrefix("---") } }
    private var added: Int { change.kind == "add" ? lines.filter { !$0.isEmpty }.count : lines.filter { $0.hasPrefix("+") }.count }
    private var removed: Int { change.kind == "delete" ? lines.filter { !$0.isEmpty }.count : change.kind == "add" ? 0 : lines.filter { $0.hasPrefix("-") }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(.easeOut(duration: 0.18)) { open.toggle() } } label: {
                HStack(spacing: 8) {
                    Image(systemName: change.kind == "add" ? "doc.badge.plus" : change.kind == "delete" ? "trash" : "pencil").font(.caption).foregroundStyle(.secondary).frame(width: 18)
                    Text(verbatim: (change.path as NSString).lastPathComponent).font(.footnote.weight(.medium)).lineLimit(1)
                    if added > 0 { Text(verbatim: "+\(added)").font(.caption.monospacedDigit()).foregroundStyle(.green) }
                    if removed > 0 { Text(verbatim: "−\(removed)").font(.caption.monospacedDigit()).foregroundStyle(.red) }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary).rotationEffect(.degrees(open ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                ScrollView(.horizontal, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(lines.prefix(400).enumerated()), id: \.offset) { _, l in
                            let c: Color = change.kind == "add" || l.hasPrefix("+") ? .green : change.kind == "delete" || l.hasPrefix("-") ? .red : .clear
                            Text(verbatim: l.isEmpty ? " " : l).font(.caption.monospaced())
                                .foregroundStyle(l.hasPrefix("@@") ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                                .padding(.horizontal, 6).frame(minWidth: 300, alignment: .leading).background(c.opacity(0.16))
                        }
                    }
                }
                Button("Open the File") { Desktop.shared.open(.editor(LinuxPath.join(CodexAgent.shared.distro ?? .debian, change.path))) }.font(.caption)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 12).fill(.white.opacity(0.05)))
    }
}

private struct Working: View {
    @State private var since = Date()
    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Working…")
            Text(since, style: .timer).monospacedDigit()
        }
        .font(.footnote).foregroundStyle(.secondary)
    }
}

private struct PlanView: View {
    let steps: [CodexAgent.Step]
    @State private var open = false
    var body: some View {
        let done = steps.filter { $0.status == "completed" }.count
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation { open.toggle() } } label: {
                HStack {
                    Image(systemName: "checklist")
                    Text(verbatim: steps.first { $0.status == "inProgress" }?.text ?? steps.last?.text ?? "").lineLimit(1)
                    Spacer()
                    Text(verbatim: "\(done)/\(steps.count)").monospacedDigit().foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                ForEach(Array(steps.enumerated()), id: \.offset) { _, s in
                    Label { Text(verbatim: s.text) } icon: {
                        Image(systemName: s.status == "completed" ? "checkmark.circle.fill" : s.status == "inProgress" ? "circle.dotted" : "circle")
                            .foregroundStyle(s.status == "completed" ? .green : .secondary)
                    }
                }
            }
        }
        .font(.footnote)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .modifier(PocketGlass(shape: RoundedRectangle(cornerRadius: 18), fallback: AnyShapeStyle(Color(white: 0.15))))
    }
}

/// "May it run this?": the command or the change itself, and the answers.
private struct ApprovalCard: View {
    let approval: CodexAgent.Approval
    let changes: [CodexAgent.Change]
    @ObservedObject private var agent = CodexAgent.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(approval.command == nil ? "Codex wants to change files" : "Codex wants to run a command", systemImage: "hand.raised.fill")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.yellow)
            if let c = approval.command {
                ScrollView { Text(verbatim: c).font(.footnote.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 110).fixedSize(horizontal: false, vertical: true)
                    .padding(10).background(RoundedRectangle(cornerRadius: 10).fill(.black.opacity(0.4)))
            } else {
                ScrollView { VStack(spacing: 6) { ForEach(Array(changes.enumerated()), id: \.offset) { DiffView(change: $0.element) } } }
                    .frame(maxHeight: 200).fixedSize(horizontal: false, vertical: true)
            }
            if !approval.reason.isEmpty { Text(verbatim: approval.reason).font(.footnote).foregroundStyle(.secondary) }
            HStack(spacing: 8) {
                Button { agent.answer(approval, approval.no) } label: { Text("Decline").frame(maxWidth: .infinity) }.buttonStyle(.bordered).tint(.red)
                if approval.session || !approval.rule.isEmpty {
                    Button { agent.always(approval) } label: { Text("Always").frame(maxWidth: .infinity) }.buttonStyle(.bordered)
                }
                Button { agent.answer(approval, "accept") } label: { Text("Allow").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent)
            }
            .controlSize(.large).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(14)
        .modifier(PocketGlass(shape: RoundedRectangle(cornerRadius: 22), fallback: AnyShapeStyle(Color(white: 0.16))))
    }
}

private struct QuestionCard: View {
    let question: CodexAgent.Question
    @State private var answers: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(question.parts) { p in
                Text(verbatim: p.text).font(.subheadline.weight(.semibold))
                ForEach(p.options, id: \.self) { o in
                    Button { answers[p.id] = o } label: {
                        Label { Text(verbatim: o) } icon: { Image(systemName: answers[p.id] == o ? "largecircle.fill.circle" : "circle") }
                            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).font(.subheadline)
                }
                let own = Binding<String>(get: { () -> String in let a = answers[p.id] ?? ""; return p.options.contains(a) ? "" : a }, set: { (v: String) in answers[p.id] = v })
                if p.secret { SecureField("Your answer", text: own).textFieldStyle(.roundedBorder) }
                else { TextField("Your answer", text: own).textFieldStyle(.roundedBorder) }
            }
            Button { CodexAgent.shared.answer(question, answers) } label: { Text("Send").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent)
                .disabled(!question.parts.allSatisfy { !(answers[$0.id] ?? "").isEmpty })
        }
        .padding(14)
        .modifier(PocketGlass(shape: RoundedRectangle(cornerRadius: 22), fallback: AnyShapeStyle(Color(white: 0.16))))
    }
}

private struct ChatsList: View {
    @ObservedObject private var agent = CodexAgent.shared
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        NavigationStack {
            List {
                ForEach(agent.chats.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }) { c in
                    Button { dismiss(); agent.open(c) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: c.title).lineLimit(2).foregroundStyle(.primary)
                            HStack(spacing: 6) {
                                Text(c.date, format: .relative(presentation: .named))
                                Text(verbatim: c.folder).lineLimit(1)
                            }
                            .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions { Button("Archive", role: .destructive) { agent.delete(c) } }
                }
            }
            .overlay { if agent.chats.isEmpty { ContentUnavailableView("No chats yet", systemImage: "bubble.left.and.bubble.right") } }
            .searchable(text: $search)
            .navigationTitle("Earlier chats").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// Codex's thinking levels, in the person's language (one it adds later: its own word).
private func effortName(_ e: String) -> String {
    switch e {
    case "minimal": return String(localized: "Minimal")
    case "low": return String(localized: "Low")
    case "medium": return String(localized: "Medium")
    case "high": return String(localized: "High")
    case "xhigh": return String(localized: "Very high")
    default: return e.capitalized
    }
}
