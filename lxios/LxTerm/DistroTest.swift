import Foundation

/// Simulator smoke tests. scripts/check-simulator.sh waits for the final line of
/// ci-status.log. The individual terminal logs are diagnostics, never a pass signal.
@MainActor
enum DistroTest {
    private static let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    private static var lines: [String] = []
    private struct Failure: LocalizedError {
        let reason: String
        init(_ reason: String) { self.reason = reason }
        var errorDescription: String? { reason }
    }

    private static func log(_ text: String) {
        lines.append(text)
        try? Data((lines.joined(separator: "\n") + "\n").utf8)
            .write(to: docs.appendingPathComponent("ci-status.log"), options: .atomic)
    }

    private static func wait(_ description: String, seconds: Int, until ready: () throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while try !ready() {
            guard ContinuousClock.now < deadline else { throw Failure("Timed out waiting for \(description)") }
            try await Task.sleep(for: .milliseconds(250))
        }
    }

    private static func shell(_ store: Store, _ name: String) async throws -> Session {
        guard let s = store.current else { throw Failure("No \(name) session") }
        try await wait("\(name) shell", seconds: 120) {
            if s.exited { throw Failure("\(name) shell exited") }
            return (s.handle != nil || s.webID != nil) && !s.tail(512).isEmpty
        }
        return s
    }

    private static func save(_ s: Session, _ name: String) {
        let text = s.tail(64 * 1024) + "\n[title] " + s.title + "\n"
        try? Data(text.utf8).write(to: docs.appendingPathComponent("\(name).log"), options: .atomic)
    }

    /// The shell expands the exit status. A command echoed by the tty cannot
    /// contain the resulting marker and a previous command cannot satisfy it.
    private static func check(_ s: Session, _ file: String, _ command: String, seconds: Int = 120) async throws {
        let id = String(UUID().uuidString.prefix(8))
        let marker = "PD-\(id)-"
        s.sendKeys(Array((command + "; printf '\\nPD-%s-%s\\n' \(id) \"$?\"\r").utf8))
        defer { save(s, file) }
        try await wait(file, seconds: seconds) {
            let output = s.tail(8192)
            if let range = output.range(of: marker) {
                let suffix = output[range.upperBound...]
                guard let end = suffix.firstIndex(where: { !$0.isNumber }) else { return false }
                let status = suffix[..<end]
                guard status == "0" else { throw Failure("\(file) command failed (\(status))") }
                return true
            }
            if s.exited { throw Failure("\(file) shell exited") }
            return false
        }
    }

    static func run(_ store: Store, mode: String) {
        Task { @MainActor in
            log("start \(mode)")
            do {
                switch mode {
                case "-demo": try await demo(store)
                case "-distros": try await distributions(store)
                case "-accel", "-accel2": try await accelerated(store, again: mode == "-accel2")
                default: throw Failure("Unknown test \(mode)")
                }
                log("done \(mode)")
            } catch { log("FAILED \(mode) \(error.localizedDescription)") }
        }
    }

    private static func demo(_ store: Store) async throws {
        let s = try await shell(store, "Debian")
        defer { save(s, "demo") }
        try await check(s, "demo", "head -n 2 /etc/os-release && python3 -c 'import sys; print(sys.version)'")
        s.sendKeys(Array("tmux\r".utf8))
        try await wait("tmux", seconds: 60) { s.tail(8192).contains("\u{1b}[?1049h") }
        try await check(s, "demo", "test -n \"$TMUX\" && echo inside tmux: $TMUX && ls /")
    }

    private static func waitForPort(_ port: Int) async throws {
        let deadline = ContinuousClock.now + .seconds(90)
        repeat {
            Ports.shared.scan()
            if Ports.shared.list.contains(where: { $0.port == port }) { return }
            try await Task.sleep(for: .milliseconds(500))
        } while ContinuousClock.now < deadline
        throw Failure("Missing listener on port \(port)")
    }

    private static func distributions(_ store: Store) async throws {
        let deb = try await shell(store, "Debian")
        try await check(deb, "distro-debian", "cd /tmp && python3 -m http.server 8123 --bind 127.0.0.1 > /tmp/srv.log 2>&1 & echo $!")
        try await waitForPort(8123)
        try await check(deb, "distro-debian", "curl -fsSI --max-time 20 http://127.0.0.1:8123/")
        for id in ["ubuntu", "alpine", "fedora", "almalinux", "arch"] {
            let d = Distro.named(id)
            let t0 = Date()
            log("installing \(id)")
            do { try await d.install { _ in } }
            catch { throw Failure("\(id) install failed. \(error.localizedDescription)") }
            let size = await Task.detached(priority: .utility) { d.diskUsage() }.value
            log("\(id) installed in \(Int(Date().timeIntervalSince(t0))) s, \(size / 1_000_000) MB")
            DistroManager.shared.refresh()
            store.newSession(d)
            let s = try await shell(store, id)
            let file = "distro-\(id)"
            defer { save(s, file) }
            switch id {
            case "alpine":
                try await check(s, file, "head -n 2 /etc/os-release && apk add --no-progress python3 && python3 -c 'print(6*7)'", seconds: 300)
                try await check(s, file, "python3 -m http.server 8124 --bind 127.0.0.1 > /tmp/srv.log 2>&1 & echo $!")
                try await waitForPort(8124)
                try await check(deb, "distro-debian", "curl -fsSI --max-time 20 http://127.0.0.1:8124/")
            case "arch":
                let marker = d.root.appendingPathComponent(".lxterm-firstrun")
                try await wait("Arch setup", seconds: 900) {
                    if s.exited || s.tail(8192).contains("did not check out") { throw Failure("Arch setup failed") }
                    return !FileManager.default.fileExists(atPath: marker.path)
                }
                try await check(s, file, "head -n 2 /etc/os-release && pacman -Q pacman && pacman -Qk pacman && tput clear > /dev/null")
            case "almalinux":
                try await check(s, file, "head -n 2 /etc/os-release && echo alma-ok")
                store.close(s)
                let keep = d.root.appendingPathComponent("root/keep.txt")
                try Data("kept\n".utf8).write(to: keep)
                try FileManager.default.removeItem(at: d.root.appendingPathComponent("usr/lib/ld-linux-aarch64.so.1"))
                guard !(await Distro.shellStarts(in: d.root)) else { throw Failure("Broken AlmaLinux still starts") }
                try await d.install(keepUserFiles: true) { _ in }
                guard await Distro.shellStarts(in: d.root),
                      try String(contentsOf: keep, encoding: .utf8) == "kept\n" else {
                    throw Failure("AlmaLinux repair did not restore the shell and preserve /root")
                }
                log("AlmaLinux repaired and /root preserved")
            case "fedora":
                try await check(s, file, "head -n 2 /etc/os-release && rpm -q bash && dnf --version", seconds: 300)
            default:
                try await check(s, file, "head -n 2 /etc/os-release && apt-get update && apt-get install -y hello && hello", seconds: 600)
            }
            log("\(id) passed")
        }
        try await waitForPort(8123)
        try await waitForPort(8124)
        log("ports " + Ports.shared.list.map { "\($0.port)=\($0.program)" }.joined(separator: " "))
        guard Set(Ports.shared.list.map(\.port)).isSuperset(of: [8123, 8124]) else {
            throw Failure("Debian and Alpine servers must both be present")
        }
    }

    private static func accelerated(_ store: Store, again: Bool) async throws {
        let first = try await shell(store, "accelerated")
        if again {
            try await check(first, "accel", "test \"$(cat /root/accel-mark)\" = saved && grep -q 'hello from Linux' /root/Files/hello.txt && ls /root/Files")
            return
        }
        try await check(first, "accel", "uname -a && head -n 2 /etc/os-release && echo saved > /root/accel-mark")
        try await check(first, "accel", "python3 -c 'import time; t=time.time(); s=sum(i*i for i in range(2000000)); print(\"py loop\", round(time.time()-t, 2), \"s\")'")
        try await check(first, "accel", "curl -fsSI --max-time 45 https://deb.debian.org/")
        try await check(first, "accel", "echo hello from Linux > /root/Files/hello.txt && cat /root/Files/hello.txt")
        let file = SharedFiles.shared.root.appendingPathComponent("hello.txt")
        guard try String(contentsOf: file, encoding: .utf8) == "hello from Linux\n" else { throw Failure("Shared file mismatch") }
        try await check(first, "accel", "python3 -m http.server 8000 --directory /root/Files --bind 127.0.0.1 > /tmp/srv.log 2>&1 & echo $!")
        try await waitForPort(8000)
        try await check(first, "accel", "curl --max-time 30 -fsS http://127.0.0.1:8000/hello.txt | grep 'hello from Linux'")
        try await check(first, "accel", "apt-get update", seconds: 300)
        store.newSession(.debian)
        let second = try await shell(store, "second tab")
        guard first !== second, second.accelerated else { throw Failure("Missing accelerated tab") }
        try await check(second, "accel-2", "grep 'hello from Linux' /root/Files/hello.txt && ls /root/Files")
        await withCheckedContinuation { done in WebEngine.shared.save { done.resume() } }
    }
}
