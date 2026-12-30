import SwiftUI
import UIKit

/// Coding agents in a tab whose work must not be lost: iOS may end the app while one works (after
/// its hour in the background, or when memory is short), and then the tab comes back with a fresh
/// shell. Which agent worked in which folder is kept, so the tab can offer to go on.
enum AgentWork {
    struct Cut: Equatable { let agent: String, folder: String }

    private static let key = "agentWork"
    /// What goes on with the last conversation of the folder one is in.
    private static let resume = ["claude": "claude --continue", "codex": "codex resume --last"]
    static let names = ["claude": "Claude Code", "codex": "Codex"]

    private static var all: [String: [String]] {
        get { UserDefaults.standard.dictionary(forKey: key) as? [String: [String]] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    /// The tab's foreground program is `program` now, in `folder`.
    static func note(_ tab: String, program: String, atPrompt: Bool, folder: () -> String?) {
        if resume[program] != nil {
            let now = [program, folder() ?? "/root"]
            if all[tab] != now { all[tab] = now }
        } else if atPrompt, all[tab] != nil { all[tab] = nil }     // (it ended, with the person there)
    }

    static func forget(_ tab: String) { if all[tab] != nil { all[tab] = nil } }

    /// What was cut off in this tab (kept until it is taken up or put aside).
    static func cut(_ tab: String) -> Cut? {
        guard let a = all[tab], a.count == 2, resume[a[0]] != nil else { return nil }
        return Cut(agent: a[0], folder: a[1])
    }

    static func command(_ c: Cut) -> String { "cd " + LinuxPath.quoted(c.folder) + " && " + (resume[c.agent] ?? c.agent) }

    enum Voice { case off, tap, other }
    /// Claude Code's dictation, as its own settings file has it.
    static func voice(_ settings: Data?) -> Voice {
        guard let settings, let j = try? JSONSerialization.jsonObject(with: settings) as? [String: Any],
              let v = j["voice"] as? [String: Any], v["enabled"] as? Bool == true else { return .off }
        return v["mode"] as? String == "tap" ? .tap : .other
    }
}

extension Session {
    /// The microphone key: Space starts Claude Code's dictation, and Space sends it. Not on yet: asked first.
    func dictate() {
        let file = LinuxPath.host(distro, "/root/.claude/settings.json")
        if AgentWork.voice(try? Data(contentsOf: file)) == .tap { sendKeys([0x20]); return }
        let a = UIAlertController(title: String(localized: "Turn on dictation?"),
                                  message: String(localized: "This types /voice tap in Claude Code. Send or clear what you have typed first. After that, tap the microphone to talk and tap it again to send."),
                                  preferredStyle: .alert)
        a.addAction(UIAlertAction(title: String(localized: "Not Now"), style: .cancel))
        a.addAction(UIAlertAction(title: String(localized: "Turn On"), style: .default) { [weak self] _ in self?.sendKeys(Array("/voice tap\r".utf8)) })
        a.preferredAction = a.actions.last
        var top = view.window?.rootViewController
        while let next = top?.presentedViewController { top = next }
        top?.present(a, animated: true)
    }
}

/// A terminal, and over it the offer to go on with an agent's work that was cut off.
struct ShellView: View {
    @ObservedObject var session: Session
    var focus = true

    var body: some View {
        TerminalHost(session: session, focus: focus)
            .overlay(alignment: .bottom) {
                if let c = session.cut {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(AgentWork.names[c.agent] ?? c.agent) was interrupted").font(.subheadline.weight(.semibold))
                            Text("Go on with the last conversation?").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Button("Continue") { session.goOn() }
                            .font(.subheadline.weight(.semibold)).buttonStyle(.borderedProminent).foregroundStyle(Color.onAccent)
                        Button { session.cut = nil; AgentWork.forget(session.id) } label: { Image(systemName: "xmark").font(.caption.bold()).finger() }
                            .foregroundStyle(.secondary).accessibilityLabel(Text("Dismiss"))
                    }
                    .padding(.leading, 14).padding(.trailing, 4).padding(.vertical, 8)
                    .modifier(PocketGlass(shape: RoundedRectangle(cornerRadius: 14), interactive: true, fallback: AnyShapeStyle(.regularMaterial)))
                    .frame(maxWidth: 460)
                    .padding(10)
                }
            }
    }
}
