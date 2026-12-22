import Foundation
import WebKit
// Swift's shared threads all taken (as WebKit's Screen Time check does): which waits still go on?
setvbuf(stdout, nil, _IONBF, 0)
enum P {
    @MainActor static func checked(_ s: Double) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            RunLoop.main.add(Timer(timeInterval: s, repeats: false) { _ in c.resume() }, forMode: .common) }
    }
    @MainActor static func unsafe(_ s: Double) async {
        await withUnsafeContinuation { (c: UnsafeContinuation<Void, Never>) in
            RunLoop.main.add(Timer(timeInterval: s, repeats: false) { _ in c.resume() }, forMode: .common) }
    }
    @MainActor static func iso(_ s: Double) async {
        await withCheckedContinuation(isolation: MainActor.shared) { (c: CheckedContinuation<Void, Never>) in
            RunLoop.main.add(Timer(timeInterval: s, repeats: false) { _ in c.resume() }, forMode: .common) }
    }
}
let web = WKWebView(frame: .zero)
web.loadHTMLString("<p>a</p>", baseURL: nil)
RunLoop.main.run(until: Date().addingTimeInterval(4))
let t0 = Date()
func at(_ s: String) { print(String(format: "%5.1f s  %@", Date().timeIntervalSince(t0), s)) }
let cores = ProcessInfo.processInfo.activeProcessorCount
let free = CommandLine.arguments.contains("free")
print("cores \(cores), pool \(free ? "free" : "taken for 20 s")")
if !free { for _ in 0..<(cores * 4) { Task.detached(priority: .userInitiated) { Thread.sleep(forTimeInterval: 20) } } }
RunLoop.main.run(until: Date().addingTimeInterval(1))
at("start")
Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { _ in at("timer alone") }
DispatchQueue.main.async { at("main queue") }
DispatchQueue.main.asyncAfter(deadline: .now() + 1) { at("asyncAfter") }
Task { @MainActor in at("main actor task begins"); await P.checked(1); at("checked continuation"); await P.checked(1); at("checked, second") }
Task { @MainActor in await P.unsafe(1); at("unsafe continuation") }
Task { @MainActor in await P.iso(1); at("checked, isolation given") }
Task { @MainActor in try? await Task.sleep(for: .seconds(1)); at("Task.sleep") }
Task.detached { at("detached task") }
web.evaluateJavaScript("1+1") { r, e in at("page asked, completion handler: \(String(describing: r))") }
Task { @MainActor in let r = try? await web.evaluateJavaScript("1+2"); at("page asked, await: \(String(describing: r))") }
RunLoop.main.run(until: Date().addingTimeInterval(30))
