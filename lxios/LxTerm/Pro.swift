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

    /// A TestFlight build (its receipt is the sandbox's): testers may try Pro without buying.
    static var testFlight: Bool { Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt" }
    @Published var trying = UserDefaults.standard.bool(forKey: "proTry") {
        didSet { UserDefaults.standard.set(trying, forKey: "proTry") }
    }

    /// Pro's things may be used: bought, or tried in a TestFlight build (or CI's screenshots).
    var unlocked: Bool {
        owned || trialOn || (Pro.testFlight && trying) || ProcessInfo.processInfo.arguments.contains("-desktop")
    }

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
        if product == nil || trial == nil, let all = try? await Product.products(for: [Pro.productID, Pro.trialID]) {
            product = all.first { $0.id == Pro.productID }
            trial = all.first { $0.id == Pro.trialID }
        }
        await refresh()
    }

    /// The purchase as the App Store has it (also offline: StoreKit keeps it on the device).
    func refresh() async {
        var found = false
        for await r in Transaction.currentEntitlements {
            guard case .verified(let t) = r, t.revocationDate == nil else { continue }
            if t.productID == Pro.productID { found = true }
            if t.productID == Pro.trialID { setTrial(from: t.originalPurchaseDate) }
        }
        set(found)
    }

    private func set(_ v: Bool) {
        owned = v
        UserDefaults.standard.set(v, forKey: "proOwned")
    }

    func setTrial(from began: Date) {
        let end = began.addingTimeInterval(Double(Pro.trialDays) * 86_400)
        trialEnd = end
        UserDefaults.standard.set(end, forKey: "proTrialEnd")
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
        try? await AppStore.sync()
        await refresh()
        if !owned { message = String(localized: "No earlier purchase of Pocket Distro Pro was found for this Apple Account.") }
    }
}

/// What Pro adds, and the button to buy it.
struct ProView: View {
    @ObservedObject private var pro = Pro.shared
    @Environment(\.dismiss) private var dismiss
    var onUnlocked: () -> Void = {}

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    DesktopPreview()
                        .frame(height: 170)
                        .clipShape(RoundedRectangle(cornerRadius: 18))
                        .padding(.top, 8)
                    VStack(spacing: 6) {
                        Text("Pocket Distro Desktop").font(.largeTitle.bold()).multilineTextAlignment(.center)
                        Text("A Linux desktop in your pocket: windows side by side on an iPad, an iPhone on its side or a monitor.")
                            .font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    VStack(spacing: 10) {
                        if pro.owned {
                            Label("You own Pocket Distro Pro. Thank you!", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                            Button("Open the Desktop") { dismiss(); onUnlocked() }.buttonStyle(.borderedProminent).controlSize(.large)
                        } else {
                            if pro.trialOn {
                                Label("Trial: \(pro.trialDaysLeft) days left", systemImage: "clock").foregroundStyle(.secondary)
                                Button("Open the Desktop") { dismiss(); onUnlocked() }.buttonStyle(.borderedProminent).controlSize(.large)
                                buyButton.buttonStyle(.bordered)
                            } else if pro.trial != nil && pro.trialEnd == nil {
                                Button {
                                    Task { await pro.startTrial(); if pro.unlocked { dismiss(); onUnlocked() } }
                                } label: { Text("Try Free for \(Pro.trialDays) Days").frame(maxWidth: 320) }
                                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(pro.busy)
                                buyButton.buttonStyle(.bordered)
                                Text("Everything in Pro for \(Pro.trialDays) days, free. Then the Desktop, VS Code and programs with windows lock unless you buy Pro once. Nothing is charged by itself, and your files stay.")
                                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
                            } else {
                                if pro.trialEnded {
                                    Text("Your free trial has ended. Your files and programs are still here: buy Pro once to go on.")
                                        .font(.callout).multilineTextAlignment(.center).frame(maxWidth: 420)
                                }
                                buyButton.buttonStyle(.borderedProminent)
                            }
                            Button("Restore Purchase") { Task { await pro.restore(); if pro.owned { dismiss(); onUnlocked() } } }
                                .disabled(pro.busy)
                            if Pro.testFlight {
                                Button("Try it in this TestFlight build") { pro.trying = true; dismiss(); onUnlocked() }
                                    .font(.footnote)
                            }
                        }
                        if pro.busy { ProgressView() }
                        Text("One purchase, yours for good, also on your other devices with the same Apple Account. Everything else in Pocket Distro stays free.")
                            .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
                    }
                    VStack(alignment: .leading, spacing: 14) {
                        feature("macwindow.on.rectangle", "Windows you move and resize", "Shells, files and pages side by side, with a taskbar and a start menu.")
                        feature("chevron.left.forwardslash.chevron.right", "VS Code", "The real VS Code editor in a window, with Claude Code in its terminal.")
                        feature("paintbrush", "Linux programs with windows", "LibreOffice Writer, Gnumeric, Thonny and more, ready-made: downloaded once, each in a window of its own.")
                        feature("bubble.left.and.text.bubble.right", "Codex as a chat", "Talk to Codex in a window made for touch: its changes, its commands and its questions with buttons. With your own OpenAI account.")
                        feature("folder", "Files", "Browse your Linux home folder and edit text files in a window.")
                        feature("display", "On a monitor", "Plug in a monitor, keyboard and mouse and work like on a computer.")
                    }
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

    private var buyButton: some View {
        Button {
            Task { await pro.buy(); if pro.owned { dismiss(); onUnlocked() } }
        } label: {
            Text(pro.product.map { String(localized: "Buy once · \($0.displayPrice)") } ?? String(localized: "Buy Pocket Distro Pro"))
                .frame(maxWidth: 320)
        }
        .controlSize(.large).disabled(pro.busy)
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
