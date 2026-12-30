import SwiftUI
import WebKit

/// A browser inside LxTerm for servers running in the shells (python3 -m http.server, Flask,
/// Jupyter): opening Safari would send LxTerm to the background, where iOS soon suspends it
/// and the server with it. Opened from Ports, a port's notice, or a localhost link.
struct BrowserPage: Identifiable { let id = UUID(); let url: URL }

@MainActor
final class BrowserModel: NSObject, ObservableObject, WKUIDelegate, WKDownloadDelegate {
    @Published var title = ""
    @Published var url: URL?
    @Published var canBack = false
    @Published var canForward = false
    @Published var loading = false
    @Published var failed: String?
    let web: WKWebView
    private var watch: [NSKeyValueObservation] = []

    override init() {
        let c = WKWebViewConfiguration()
        // Safari's own name for the engine it is: sign-ins (Google's) refuse a page that
        // calls itself an app's web view, and sites give their full version to Safari
        let v = UIDevice.current.systemVersion.split(separator: ".").prefix(2).joined(separator: ".")
        c.applicationNameForUserAgent = "Version/\(v) Mobile/15E148 Safari/604.1"
        web = WKWebView(frame: .zero, configuration: c)
        super.init()
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        watch = [
            web.observe(\.title) { [weak self] w, _ in Task { @MainActor in self?.title = w.title ?? "" } },
            web.observe(\.url) { [weak self] w, _ in Task { @MainActor in self?.url = w.url } },
            web.observe(\.canGoBack) { [weak self] w, _ in Task { @MainActor in self?.canBack = w.canGoBack } },
            web.observe(\.canGoForward) { [weak self] w, _ in Task { @MainActor in self?.canForward = w.canGoForward } },
            web.observe(\.isLoading) { [weak self] w, _ in Task { @MainActor in self?.loading = w.isLoading } },
        ]
    }

    /// A page's own window (window.open: a "Continue with Google" sign-in) as a sheet, with
    /// its opener kept, so the sign-in reports back to the page that asked; it closes itself.
    private var popups: [UIViewController] = []
    fileprivate var saving: [ObjectIdentifier: String] = [:]      // (downloads under way: the name each file gets)

    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        let p = WKWebView(frame: .zero, configuration: c)
        p.uiDelegate = self
        let vc = UIViewController()
        vc.view = p
        let nav = UINavigationController(rootViewController: vc)
        vc.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self, weak nav] _ in
            nav?.dismiss(animated: true); self?.popups.removeAll { $0 === nav }
        })
        vc.title = action.request.url?.host
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive }),
              var top = scene.keyWindow?.rootViewController else { return nil }
        while let q = top.presentedViewController { top = q }
        popups.append(nav)
        top.present(nav, animated: true)
        return p
    }

    func webViewDidClose(_ w: WKWebView) {
        guard w !== web, let i = popups.firstIndex(where: { ($0 as? UINavigationController)?.viewControllers.first?.view === w }) else { return }
        popups[i].dismiss(animated: true)
        popups.remove(at: i)
    }

    /// Asked for last: a page whose first load failed has no address of its own yet.
    private var asked: URL?
    func again() { if let u = url ?? asked { load(u) } else { web.reload() } }

    func load(_ u: URL) {
        asked = u
        failed = nil
        web.load(URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData))
    }
}

// MARK: what a page asks (alert, confirm, prompt) and files it gives

extension BrowserModel {
    /// Answered once, whatever becomes of the alert (WebKit ends the app when it never is).
    private final class Answer<T> {
        private var f: ((T) -> Void)?, none: T
        init(_ none: T, _ f: @escaping (T) -> Void) { self.none = none; self.f = f }
        func callAsFunction(_ v: T) { let g = f; f = nil; g?(v) }
        deinit { f?(none) }
    }

    private func present(_ a: UIAlertController) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive }),
              var top = scene.keyWindow?.rootViewController else { return }
        while let q = top.presentedViewController, !q.isBeingDismissed { top = q }
        top.present(a, animated: true)
    }

    @objc(webView:runJavaScriptAlertPanelWithMessage:initiatedByFrame:completionHandler:)
    func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void) {
        let done = Answer<Void>(()) { completionHandler() }
        let a = UIAlertController(title: f.request.url?.host, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: String(localized: "OK"), style: .default) { _ in done(()) })
        present(a)
    }

    @objc(webView:runJavaScriptConfirmPanelWithMessage:initiatedByFrame:completionHandler:)
    func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void) {
        let done = Answer(false) { completionHandler($0) }
        let a = UIAlertController(title: f.request.url?.host, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in done(false) })
        a.addAction(UIAlertAction(title: String(localized: "OK"), style: .default) { _ in done(true) })
        present(a)
    }

    @objc(webView:runJavaScriptTextInputPanelWithPrompt:defaultText:initiatedByFrame:completionHandler:)
    func webView(_ w: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping @MainActor (String?) -> Void) {
        let done = Answer<String?>(nil) { completionHandler($0) }
        let a = UIAlertController(title: f.request.url?.host, message: prompt, preferredStyle: .alert)
        a.addTextField { $0.text = defaultText }
        a.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in done(nil) })
        a.addAction(UIAlertAction(title: String(localized: "OK"), style: .default) { [weak a] _ in done(a?.textFields?.first?.text ?? "") })
        present(a)
    }

    static func policy(_ a: WKNavigationAction) -> WKNavigationActionPolicy {
        if a.shouldPerformDownload { return .download }
        if let u = a.request.url, ["mailto", "tel", "sms"].contains(u.scheme?.lowercased() ?? "") { UIApplication.shared.open(u); return .cancel }
        return .allow
    }

    static func policy(_ r: WKNavigationResponse) -> WKNavigationResponsePolicy {
        let given = (r.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased().hasPrefix("attachment") == true
        return given || !r.canShowMIMEType ? .download : .allow
    }

    /// WebKit's word for a load that went on as a download ("Frame load interrupted").
    nonisolated static func becameDownload(_ e: Error) -> Bool { (e as NSError).domain == "WebKitErrorDomain" && (e as NSError).code == 102 }

    func download(_ d: WKDownload, decideDestinationUsing r: URLResponse, suggestedFilename name: String, completionHandler: @escaping @MainActor (URL?) -> Void) {
        let to = FileDrop.free(name, in: SharedFiles.shared.root)
        saving[ObjectIdentifier(d)] = to.lastPathComponent
        completionHandler(to)
    }

    func downloadDidFinish(_ d: WKDownload) {
        guard let n = saving.removeValue(forKey: ObjectIdentifier(d)) else { return }
        SharedFiles.changed()
        say(String(localized: "\(n) is in the Files folder."))
    }

    func download(_ d: WKDownload, didFailWithError e: Error, resumeData: Data?) {
        if let n = saving.removeValue(forKey: ObjectIdentifier(d)) { try? FileManager.default.removeItem(at: SharedFiles.shared.root.appendingPathComponent(n)) }
        if (e as NSError).code != NSURLErrorCancelled { say(e.localizedDescription) }
    }

    private func say(_ t: String) {
        let a = UIAlertController(title: nil, message: t, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
        present(a)
    }
}

struct BarTest: ViewModifier {
    func body(content: Content) -> some View {
        if ProcessInfo.processInfo.arguments.contains("-oldbar") { content } else { content.presentationBackground { Color(.systemBackground).ignoresSafeArea() } }
    }
}

struct BrowserView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = BrowserModel()
    @ObservedObject private var ports = Ports.shared
    let start: URL

    init(url: URL) { start = url }

    private var heading: String {
        if let u = model.url, let h = u.host { return u.port.map { "\(h):\($0)" } ?? h }
        return start.host ?? ""
    }

    var body: some View {
        NavigationStack {
            WebPage(model: model)
                .ignoresSafeArea(edges: .bottom)
                .background { if !ProcessInfo.processInfo.arguments.contains("-oldbar") { Color(.systemBackground).ignoresSafeArea() } }
                .overlay {
                    if let f = model.failed {
                        ContentUnavailableView {
                            Label("Nothing answers here", systemImage: "network.slash")
                        } description: {
                            Text(f)
                        } actions: {
                            Button("Try again") { model.load(model.url ?? start) }
                        }
                        .background(Color(.systemBackground))
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                    ToolbarItem(placement: .principal) {
                        Menu {
                            ForEach(ports.shown) { p in
                                Button { model.load(Ports.url(p.port)) } label: {
                                    Text(verbatim: p.program.isEmpty ? "localhost:\(p.port)" : "localhost:\(p.port) · \(p.program)")
                                }
                            }
                        } label: {
                            VStack(spacing: 0) {
                                Text(model.title.isEmpty ? heading : model.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                if !model.title.isEmpty { Text(heading).font(.caption2).foregroundStyle(.secondary) }
                            }
                            .foregroundStyle(.primary)
                        }
                        .disabled(ports.shown.count < 2)
                    }
                    ToolbarItemGroup(placement: .bottomBar) {
                        Button { model.web.goBack() } label: { Image(systemName: "chevron.backward") }
                            .disabled(!model.canBack).accessibilityLabel(Text("Back"))
                        Spacer()
                        Button { model.web.goForward() } label: { Image(systemName: "chevron.forward") }
                            .disabled(!model.canForward).accessibilityLabel(Text("Forward"))
                        Spacer()
                        Button { if model.loading { model.web.stopLoading() } else { model.load(model.url ?? start) } } label: {
                            Image(systemName: model.loading ? "xmark" : "arrow.clockwise")
                        }
                        .accessibilityLabel(model.loading ? Text("Stop") : Text("Reload"))
                        Spacer()
                        ShareLink(item: model.url ?? start) { Image(systemName: "square.and.arrow.up") }
                    }
                }
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(.visible, for: .navigationBar, .bottomBar)
        }
        .modifier(BarTest())   // (the tabs showed through the bar)
        .onAppear { model.load(start) }
    }

    /// 0.0.0.0 (what servers print) is this phone.
    static func local(_ u: URL?) -> URL? {
        guard let u, var c = URLComponents(url: u, resolvingAgainstBaseURL: false) else { return u }
        if c.host == "0.0.0.0" || c.host == "[::]" || c.host == "::" { c.host = "localhost" }
        return c.url
    }

    static func isLocal(_ u: URL) -> Bool {
        ["localhost", "127.0.0.1", "0.0.0.0", "[::1]", "::1", "::"].contains(u.host ?? "")
    }
}

private struct WebPage: UIViewRepresentable {
    let model: BrowserModel

    final class Coordinator: NSObject, WKNavigationDelegate {
        let model: BrowserModel
        init(_ m: BrowserModel) { model = m }
        func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) {
            let code = (e as NSError).code
            if code == NSURLErrorCancelled || BrowserModel.becameDownload(e) { return }
            Task { @MainActor in
                model.failed = code == NSURLErrorCannotConnectToHost
                    ? String(localized: "No server is listening on this port. Start one in a shell, then try again.")
                    : e.localizedDescription
            }
        }
        func webView(_ w: WKWebView, didFinish n: WKNavigation!) { Task { @MainActor in model.failed = nil } }
        @objc(webView:decidePolicyForNavigationAction:decisionHandler:)
        func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) { decisionHandler(BrowserModel.policy(a)) }
        @objc(webView:decidePolicyForNavigationResponse:decisionHandler:)
        func webView(_ w: WKWebView, decidePolicyFor r: WKNavigationResponse, decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) { decisionHandler(BrowserModel.policy(r)) }
        func webView(_ w: WKWebView, navigationAction: WKNavigationAction, didBecome d: WKDownload) { d.delegate = model }
        func webView(_ w: WKWebView, navigationResponse: WKNavigationResponse, didBecome d: WKDownload) { d.delegate = model }
    }
    func makeCoordinator() -> Coordinator { Coordinator(model) }

    func makeUIView(context: Context) -> WKWebView {
        model.web.navigationDelegate = context.coordinator
        return model.web
    }

    func updateUIView(_ w: WKWebView, context: Context) {}
}

extension Notification.Name {
    static let lxOpenBrowser = Notification.Name("lxOpenBrowser")
}
