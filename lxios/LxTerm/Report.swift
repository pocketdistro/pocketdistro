import MessageUI
import SwiftUI
import UIKit

/// "Report a Problem": an email to us that the person writes, sees and sends. Nothing goes by itself.
/// With it go what the app knows about the problem: its version, the device, the error shown and,
/// after a crash, iOS's own report of it (Diagnostics). Never what is in the terminal, nor files.
@MainActor enum Report {
    nonisolated static let address = "hello@pocketdistro.com"
    nonisolated static let crashKey = "crashToReport"              // (the report of a crash nobody was asked about yet)

    /// Over whatever is open, also from an alert (which closes first).
    static func open(error: String? = nil, crash: Bool = false) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard var top = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive })?.keyWindow?.rootViewController else { return }
            while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
            top.present(UIHostingController(rootView: ReportView(error: error, crash: crash)), animated: true)
        }
    }

    /// The newest report of a crash that iOS gave the app, of the last two weeks.
    static func lastCrash() -> URL? {
        let fm = FileManager.default
        let all = ((try? fm.contentsOfDirectory(at: Diagnostics.dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("diagnostic-") && $0.pathExtension == "json" }
            .compactMap { u -> (URL, Date)? in
                guard let v = try? u.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]), let d = v.contentModificationDate,
                      d.timeIntervalSinceNow > -14 * 86400, (v.fileSize ?? 0) < 5_000_000 else { return nil }
                return (u, d)
            }
            .sorted { $0.1 > $1.1 }
        for (u, _) in all {                                        // (some are only about a moment without an answer)
            if let d = try? Data(contentsOf: u), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               (j["crashDiagnostics"] as? [Any])?.isEmpty == false { return u }
        }
        return nil
    }

    /// What goes with the person's words, as they see it.
    static func details(error: String?) -> String {
        let i = Bundle.main.infoDictionary, d = UIDevice.current
        var u = utsname(); uname(&u)
        let model = withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        var out = ["Pocket Distro \(i?["CFBundleShortVersionString"] ?? "?") (\(i?["CFBundleVersion"] ?? "?"))",
                   "\(model), \(d.systemName) \(d.systemVersion)",
                   "Distributions: " + DistroManager.shared.installed.map(\.name).joined(separator: ", ")]
        if let e = error, !e.isEmpty { out.append("Error: " + String(e.prefix(1000))) }
        let log = (try? String(contentsOf: Diagnostics.events, encoding: .utf8)) ?? ""
        let last = recent(log)
        if !last.isEmpty { out.append("\nLast events of the app:\n" + last.joined(separator: "\n")) }
        return out.joined(separator: "\n")
    }

    /// Only lines about the app itself: not the addresses opened or the programs run.
    nonisolated static func recent(_ log: String) -> [String] {
        let own = ["launch ", "active", "to background", "memory warning", "exits:", "iOS report saved", "download:", "linux app ", "a desktop page's process ended"]
        return log.split(separator: "\n").filter { l in
            guard let s = l.firstIndex(of: " ") else { return false }
            let t = l[l.index(after: s)...]
            return own.contains { t.hasPrefix($0) }
        }.suffix(20).map(String.init)
    }
}

/// In an alert or a screen about something that went wrong.
struct ReportButton: View {
    let error: String?
    var body: some View {
        if error != ProgramInstaller.Failure.offline.errorDescription {   // (nothing we could do about that one)
            Button("Report…") { Report.open(error: error) }
        }
    }
}

/// Once after a crash, unless the person wants none of it: the box says so, whichever button follows.
struct CrashQuestion: ViewModifier {
    @AppStorage(Report.crashKey) private var crash = ""
    @AppStorage("askAfterCrash") private var ask = true
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .background {
                Color.clear.sheet(isPresented: $shown) { CrashSheet(ask: $ask) }
            }
            .task(id: crash) {
                guard !crash.isEmpty else { return }
                if ask {
                    try? await Task.sleep(for: .seconds(2))        // (what was open comes back first)
                    if Task.isCancelled { return }
                    shown = true
                }
                crash = ""
            }
    }
}

private struct CrashSheet: View {
    @Binding var ask: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var never = false
    @State private var height: CGFloat = 330

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: "exclamationmark.bubble").font(.system(size: 34)).foregroundStyle(.tint).accessibilityHidden(true)
                Text("Pocket Distro closed unexpectedly").font(.headline).multilineTextAlignment(.center)
                Text("Would you like to tell us about it? You see the report before it is sent.")
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button { close(); Report.open(crash: true) } label: { Text("Report…").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).foregroundStyle(Color.onAccent)
                Button { close() } label: { Text("Not Now").frame(maxWidth: .infinity) }.buttonStyle(.bordered)
                Button { never.toggle() } label: {
                    HStack(spacing: 10) {
                        Image(systemName: never ? "checkmark.square.fill" : "square").font(.title3).foregroundStyle(never ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        Text("Don't ask again").foregroundStyle(.primary)
                    }
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(never ? .isSelected : [])
            }
            .controlSize(.large)
            .padding(.horizontal, 24).padding(.top, 28).padding(.bottom, 8)
            .frame(maxWidth: 420).frame(maxWidth: .infinity)
            .background(GeometryReader { g in Color.clear.onAppear { height = g.size.height }.onChange(of: g.size.height) { _, h in height = h } })
        }
        .task { if ProcessInfo.processInfo.arguments.contains("-boxtest") { try? await Task.sleep(for: .seconds(2)); never = true; try? await Task.sleep(for: .seconds(14)); close() } }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.height(height)])
        .interactiveDismissDisabled()                              // (one of the two buttons: the box counts with both)
    }

    private func close() { if never { ask = false }; dismiss() }
}

struct ReportView: View {
    let error: String?
    let crash: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var words = ""
    @State private var details = ""
    @State private var file: URL?
    @State private var withFile = true
    @State private var mail = false
    @State private var copied = false
    @State private var noMail = false
    @FocusState private var writing: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $words).frame(minHeight: 110).focused($writing).accessibilityIdentifier("report-words")
                } header: { Text("What happened?") } footer: { Text("What did you do, and what did you expect? We read every report.") }
                Section {
                    if let file {
                        Toggle("Crash report from iOS", isOn: $withFile)
                        if withFile { ShareLink(item: file) { Text(verbatim: file.lastPathComponent).font(.footnote) } }
                    }
                    Text(verbatim: details).font(.caption.monospaced()).textSelection(.enabled)
                } header: { Text("Sent with it") } footer: { Text("Nothing from your terminal and none of your files are included.") }
                Section {
                    Button { UIPasteboard.general.string = text; copied = true } label: { copied ? Text("Copied") : Text("Copy the Report") }
                } footer: { Text("Without an email app, copy the report and send it to \(Report.address) from anywhere.") }
            }
            .navigationTitle("Report a Problem")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Continue") { send() } }
            }
            .onAppear {
                guard details.isEmpty else { return }
                details = Report.details(error: error)
                file = Report.lastCrash()
                writing = !crash
            }
            .onChange(of: words) { _, _ in copied = false }
            .sheet(isPresented: $mail) {
                MailSheet(subject: subject, text: text, file: withFile ? file : nil) { sent in
                    mail = false
                    if sent { dismiss() }
                }
                .ignoresSafeArea()
            }
            .alert("No email app is set up", isPresented: $noMail) { Button("OK", role: .cancel) {} } message: {
                Text("The report was copied. Send it to \(Report.address) from anywhere.")
            }
        }
    }

    private var subject: String { "Pocket Distro: " + (crash ? "crash" : "problem") }
    private var text: String { words.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n---\n" + details + "\n" }

    private func send() {
        if MFMailComposeViewController.canSendMail() { mail = true; return }
        // (another email app: it takes the text, not the file)
        var c = URLComponents()
        c.scheme = "mailto"; c.path = Report.address
        c.queryItems = [URLQueryItem(name: "subject", value: subject), URLQueryItem(name: "body", value: text)]
        guard let u = c.url else { return }
        openURL(u) { opened in
            if opened { dismiss() } else { UIPasteboard.general.string = text; noMail = true }
        }
    }
}

private struct MailSheet: UIViewControllerRepresentable {
    let subject: String, text: String, file: URL?
    let done: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(done) }
    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let m = MFMailComposeViewController()
        m.mailComposeDelegate = context.coordinator
        m.setToRecipients([Report.address])
        m.setSubject(subject)
        m.setMessageBody(text, isHTML: false)
        if let file, let d = try? Data(contentsOf: file) { m.addAttachmentData(d, mimeType: "application/json", fileName: file.lastPathComponent) }
        return m
    }
    func updateUIViewController(_: MFMailComposeViewController, context: Context) {}

    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        let done: (Bool) -> Void
        init(_ done: @escaping (Bool) -> Void) { self.done = done }
        func mailComposeController(_: MFMailComposeViewController, didFinishWith r: MFMailComposeResult, error _: Error?) { done(r == .sent || r == .saved) }
    }
}
