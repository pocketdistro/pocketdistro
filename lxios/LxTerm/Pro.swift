import StoreKit
import SwiftUI

/// Pocket Distro Pro: one purchase, kept for good (a non-consumable in-app purchase). It adds
/// new things only (Pocket Distro Desktop); everything the app did before stays free.
@MainActor
final class Pro: ObservableObject {
    static let shared = Pro()
    static let productID = "com.heyobi.lxterm.pro"
    /// The free trial: a purchase of its own that costs nothing (App Review guideline 3.1.1), so
    /// the App Store remembers its date, also after the app was deleted.
    static let trialID = "com.heyobi.lxterm.pro.trial3"
    static let trialDays = 3

    @Published private(set) var owned = UserDefaults.standard.bool(forKey: "proOwned")
    @Published private(set) var product: Product?
    @Published private(set) var trial: Product?
    @Published private(set) var trialEnd = UserDefaults.standard.object(forKey: "proTrialEnd") as? Date
    /// The trial counts for this launch. It ends with the next one: nobody is thrown out of open windows.
    @Published private(set) var trialOn = (UserDefaults.standard.object(forKey: "proTrialEnd") as? Date ?? .distantPast) > Date()
    @Published private(set) var busy = false
    @Published var message: String?
    private var updates: Task<Void, Never>?

    /// The products could not be loaded (no network): the screen offers to try again.
    @Published private(set) var unreachable = false

    /// A TestFlight build (its receipt is the sandbox's): buying costs nothing there, and what was
    /// bought there does not count in the App Store's version, nor does its trial.
    private static var place: String { Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt" ? "sandbox" : "store" }

    init() {
        let d = UserDefaults.standard
        if let was = d.string(forKey: "proPlace"), was != Pro.place {
            for k in ["proOwned", "proTrialEnd", "proTrialEndTold", "proPlace"] { d.removeObject(forKey: k) }
            owned = false; trialEnd = nil; trialOn = false
        }
    }

    /// Pro's things may be used: bought, or in the trial (or CI's screenshots).
    var unlocked: Bool { owned || trialOn || ProcessInfo.processInfo.arguments.contains("-desktop") }

    var trialEnded: Bool { !owned && !trialOn && trialEnd != nil }
    var trialDaysLeft: Int { max(1, Int((max(0, trialEnd?.timeIntervalSinceNow ?? 0) / 86_400).rounded(.up))) }

    /// Once after the trial: the Pro screen comes by itself, then never again.
    func tellTrialEnded() -> Bool {
        guard trialEnded, !unlocked, !UserDefaults.standard.bool(forKey: "proTrialEndTold") else { return false }
        UserDefaults.standard.set(true, forKey: "proTrialEndTold")
        return true
    }

    func start() {
        guard updates == nil else { return }
        updates = Task {
            for await r in Transaction.updates {
                if case .verified(let t) = r { await t.finish(); await self.refresh() }
            }
        }
        Task { await load() }
    }

    func load() async {
        await refresh()                                            // (first: it needs no network)
        if product == nil || trial == nil, let all = try? await Product.products(for: [Pro.productID, Pro.trialID]) {
            product = all.first { $0.id == Pro.productID }
            trial = all.first { $0.id == Pro.trialID }
        }
        unreachable = product == nil
    }

    /// The purchase as the App Store has it (also offline: StoreKit keeps it on the device).
    func refresh() async {
        var found = false
        for await r in Transaction.currentEntitlements {
            guard case .verified(let t) = r, t.revocationDate == nil else { continue }
            if t.productID == Pro.productID { found = true }
            if t.productID == Pro.trialID { setTrial(from: t.originalPurchaseDate) }
        }
        if found { set(true); return }
        // Not in the list is no proof: StoreKit's copy can be missing for a while (a restored device, no
        // network). Taken away only for a purchase that was given back, or one never noted here.
        guard owned else { return }
        if UserDefaults.standard.string(forKey: "proPlace") == nil { set(false); return }
        if case .verified(let t)? = await Transaction.latest(for: Pro.productID), t.revocationDate != nil { set(false) }
    }

    private func set(_ v: Bool) {
        owned = v
        UserDefaults.standard.set(v, forKey: "proOwned")
        if v { UserDefaults.standard.set(Pro.place, forKey: "proPlace") }
    }

    func setTrial(from began: Date) {
        let end = began.addingTimeInterval(Double(Pro.trialDays) * 86_400)
        trialEnd = end
        UserDefaults.standard.set(end, forKey: "proTrialEnd")
        UserDefaults.standard.set(Pro.place, forKey: "proPlace")
        if end > Date() { trialOn = true }
    }

    func buy() async { await purchase(Pro.productID) }
    func startTrial() async { await purchase(Pro.trialID) }

    private func purchase(_ id: String) async {
        if product == nil || trial == nil { await load() }
        guard let p = id == Pro.trialID ? trial : product else {
            message = String(localized: "The App Store could not be reached. Try again in a moment.")
            return
        }
        busy = true; defer { busy = false }
        do {
            switch try await p.purchase() {
            case .success(let v):
                if case .verified(let t) = v {
                    if t.productID == Pro.trialID { setTrial(from: t.originalPurchaseDate) } else { set(true) }
                    await t.finish()
                } else {
                    message = String(localized: "The App Store could not confirm this purchase. Try Restore Purchase.")
                }
            case .pending:
                message = String(localized: "The purchase is waiting for approval.")
            default: break
            }
        } catch {
            message = error.localizedDescription
        }
    }

    func restore() async {
        busy = true; defer { busy = false }
        var reached = true
        do { try await AppStore.sync() } catch {
            if case StoreKitError.userCancelled = error { return }
            reached = false
        }
        await refresh()
        if owned { return }
        if !reached { message = String(localized: "The App Store could not be reached. Try again in a moment.") } else { message = String(localized: "No earlier purchase of Pocket Distro Pro was found for this Apple Account.") }
    }
}

/// The small mark on what is part of Pro.
struct ProTag: View {
    var body: some View {
        Text(verbatim: "Pro").font(.caption.weight(.bold)).foregroundStyle(.tint)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(.tint.opacity(0.16), in: Capsule())
    }
}

/// The Desktop as it looks: the pictures in the app ("pro-1"...), else a drawing.
struct DesktopPictures: View {
    static let names = (1...4).map { "pro-\($0)" }.filter { UIImage(named: $0) != nil }
    var body: some View {
        if DesktopPictures.names.isEmpty { DesktopPreview() } else {
            TabView {
                ForEach(DesktopPictures.names, id: \.self) { Image($0).resizable().scaledToFit() }
            }
            .tabViewStyle(.page)
        }
    }
}

/// What Pro is, and the buttons to try and to buy it. What is sold is the Desktop, this app's own
/// work; the programs that open on it are free software of others, and the screen says so.
struct ProView: View {
    @ObservedObject private var pro = Pro.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    /// The program whose window was wanted.
    var program: String?
    var onUnlocked: () -> Void = {}

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    DesktopPictures()
                        .frame(height: DesktopPictures.names.isEmpty ? 170 : 260)
                        .clipShape(RoundedRectangle(cornerRadius: 18))
                        .padding(.top, 8)
                        .accessibilityHidden(true)
                    VStack(spacing: 6) {
                        Text(verbatim: "Pocket Distro Pro").font(.largeTitle.bold()).multilineTextAlignment(.center)
                        if let program {
                            Text("\(program) is free software. The Desktop, where it opens in a window, is part of Pro.").font(.body.weight(.medium)).multilineTextAlignment(.center)
                        }
                        Text("A Linux desktop in your pocket: windows side by side on an iPad, an iPhone on its side or a monitor.")
                            .font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    buttons
                    VStack(alignment: .leading, spacing: 14) {
                        feature("macwindow.on.rectangle", "Windows you move and resize", "Shells, files and pages side by side, with a taskbar and the Pocket menu.")
                        feature("doc.text", "Linux programs in windows", "Writing, spreadsheets, drawing, Python: they open here by touch, with the on-screen keyboard.")
                        feature("chevron.left.forwardslash.chevron.right", "A code editor", "VS Code (code-server) in a window next to your shell.")
                        feature("bubble.left.and.text.bubble.right", "Codex as a chat", "Talk to Codex in a window made for touch: its changes, its commands and its questions with buttons. With your own OpenAI account.")
                        feature("square.stack.3d.up", "Layouts, servers and backup", "Save window layouts and SSH servers, and back up your home folder.")
                        feature("display", "On a monitor", "Plug in a monitor, keyboard and mouse and work like on a computer.")
                    }
                    .frame(maxWidth: 460, alignment: .leading)
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Always free", systemImage: "checkmark.circle").font(.headline)
                        Text("Linux and every distribution, the terminal, all programs for the terminal, coding agents among them, ssh and your files.")
                        Text("The programs that open on the Desktop are free software from their own projects. Pro pays for the Desktop, not for them.")
                    }
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: 460, alignment: .leading)
                }
                .padding(24)
                .frame(maxWidth: .infinity)
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .alert(Text(verbatim: pro.message ?? ""), isPresented: Binding(get: { pro.message != nil }, set: { if !$0 { pro.message = nil } })) {
                Button("OK", role: .cancel) {}
            }
            .task { await pro.load() }
        }
    }

    private func done() { dismiss(); onUnlocked() }
    /// On the prominent buttons: the accent is a light green in the dark.
    private var onAccent: Color { scheme == .dark ? .black : .white }

    @ViewBuilder private var buttons: some View {
        VStack(spacing: 10) {
            if pro.owned {
                Label("You own Pocket Distro Pro. Thank you!", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                go
            } else if pro.trialOn {
                Label("Trial: \(pro.trialDaysLeft) days left", systemImage: "clock").foregroundStyle(.secondary)
                go
                buyButton(false)
            } else if pro.trial != nil, let price = pro.product?.displayPrice, pro.trialEnd == nil {
                Button { Task { await pro.startTrial(); if pro.unlocked { done() } } } label: {
                    Text("Try Free for \(Pro.trialDays) Days").foregroundStyle(onAccent).frame(maxWidth: 320)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(pro.busy)
                // (App Review guideline 3.1.1: how long, what closes afterwards, what it then costs)
                Text("Everything in Pro for \(Pro.trialDays) days. Then the Desktop with its windows, VS Code, the Codex chat, saved layouts, saved SSH servers and backups close unless you buy Pro, once, for \(price). No subscription, nothing is charged by itself, and your files stay.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
                buyButton(false)
            } else {
                if pro.trialEnded {
                    Text("Your free trial has ended. Your files and programs are still here: buy Pro once to go on.")
                        .font(.callout).multilineTextAlignment(.center).frame(maxWidth: 420)
                }
                if pro.unreachable {
                    Text("The App Store could not be reached. Try again in a moment.").font(.footnote).foregroundStyle(.secondary)
                    Button("Try again") { Task { await pro.load() } }.buttonStyle(.bordered)
                } else { buyButton(true) }
            }
            if !pro.owned {
                Button("Restore Purchase") { Task { await pro.restore(); if pro.owned { done() } } }.disabled(pro.busy)
            }
            if pro.busy { ProgressView() }
            Text("One purchase, yours for good, also on your other devices with the same Apple Account.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
        }
    }

    private var go: some View {
        Button { done() } label: { Text("Open the Desktop").foregroundStyle(onAccent) }
            .buttonStyle(.borderedProminent).controlSize(.large)
    }

    @ViewBuilder private func buyButton(_ main: Bool) -> some View {
        let title = pro.product.map { String(localized: "Buy once · \($0.displayPrice)") } ?? String(localized: "Buy Pocket Distro Pro")
        let b = Button { Task { await pro.buy(); if pro.owned { done() } } } label: {
            if main { Text(title).foregroundStyle(onAccent).frame(maxWidth: 320) } else { Text(title).frame(maxWidth: 320) }
        }
        .controlSize(.large).disabled(pro.busy)
        if main { b.buttonStyle(.borderedProminent) } else { b.buttonStyle(.bordered) }
    }

    private func feature(_ icon: String, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title2).foregroundStyle(.tint).frame(width: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}

/// Settings › Pocket Distro Pro: what one has, and the way to the screen above.
struct ProSettingsRow: View {
    @ObservedObject private var pro = Pro.shared
    @State private var show = false
    var body: some View {
        Button { show = true } label: {
            LabeledContent {
                if pro.owned { Text("Yours") } else if pro.trialOn { Text("Trial: \(pro.trialDaysLeft) days left") } else { Image(systemName: "chevron.forward").font(.footnote).foregroundStyle(.tertiary) }
            } label: { Label("Pocket Distro Pro", systemImage: "macwindow.on.rectangle") }
        }
        .foregroundStyle(.primary)
        .sheet(isPresented: $show) {
            ProView {
                NotificationCenter.default.post(name: .lxCloseSheets, object: nil)
                UserDefaults.standard.set(true, forKey: "desktop")
            }
        }
    }
}
