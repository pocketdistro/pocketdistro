import BackgroundTasks
import UIKit
import UserNotifications

/// iOS 26: a command still working when Pocket Distro leaves the screen (an install, a
/// download of Programs (with its real progress),
/// download, a build, Claude Code at work) keeps running in the background as a continued
/// processing task, with its progress in the system's Live Activity, until it ends or the
/// person stops it there. Earlier iOS versions pause the app as before (Awake keeps the
/// screen on instead). Settings › Keep commands running in the background.
///
/// Only interpreter tabs: the accelerated engine runs in WebKit's own process, which iOS
/// suspends regardless. A program counts as working when it printed something in the last
/// seconds or is a known long task (apt, dnf, curl…), so an idle vim or a REPL waiting for
/// input does not start a task that never ends.
@MainActor
final class KeepRunning {
    static let shared = KeepRunning()
    static let prefix = "com.heyobi.lxterm.continue."        // (Info.plist: com.heyobi.lxterm.continue.*)
    private static let longTasks: Set<String> = [
        "apt", "apt-get", "aptitude", "dpkg", "dnf", "dnf-3", "dnf5", "yum", "microdnf", "rpm", "pacman", "zypper", "apk",
        "pip", "pip3", "npm", "npx", "pnpm", "yarn", "make", "cmake", "ninja", "cargo", "rustc", "go", "gcc", "g++", "cc1",
        "clang", "ld", "curl", "wget", "git", "tar", "unzip", "xz", "gzip", "zstd", "rsync", "scp", "dd"]
    /// Coding agents: working while they printed in the last minute (an answer can think quietly
    /// for a while); a few minutes quiet, they wait for you: the task ends with a note.
    private static let agents: Set<String> = ["claude", "codex", "opencode", "gemini", "aider", "crush", "goose", "qwen"]

    private var task: AnyObject?                                  // the running BGContinuedProcessingTask
    private var timer: Timer?
    private var ids: [String] = []
    private var downloads: [String] = []                          // Programs downloading ("distro/program")
    private var names = ""
    private var started = Date()
    private var ticks = 0
    private weak var store: Store?

    static var available: Bool { if #available(iOS 26.0, *) { return true } else { return false } }
    var enabled: Bool { UserDefaults.standard.object(forKey: "keepRunning") as? Bool ?? true }

    /// The tabs whose command is working now.
    private func working(_ s: Store) -> [Session] {
        s.sessions.filter { $0.runningProgram && ($0.secondsSinceOutput < 10 || KeepRunning.longTasks.contains($0.program)
                                                  || KeepRunning.agents.contains($0.program) && $0.secondsSinceOutput < 60) }
    }

    /// The app is leaving the screen (scene active → inactive, still in the foreground, where
    /// a request may be submitted).
    func leaving(_ s: Store) {
        guard #available(iOS 26.0, *), enabled, task == nil else { return }
        let busy = working(s)
        let dl = Array(ProgramManager.shared.downloading.keys)
        guard !busy.isEmpty || !dl.isEmpty || CodexAgent.shared.working else {
            let progs = s.sessions.filter(\.runningProgram).map { "\($0.program) quiet \(Int($0.secondsSinceOutput)) s" }
            if !progs.isEmpty { log("leaving, nothing counted as working: \(progs.joined(separator: ", "))") }
            return
        }
        store = s
        ids = busy.map(\.id)
        downloads = dl
        names = (busy.map(\.title) + dl.map(ProgramManager.name) + (CodexAgent.shared.working ? ["Codex"] : [])).joined(separator: ", ")
        let id = KeepRunning.prefix + UUID().uuidString
        // One handler per identifier, registered right before the request: iOS blocks a single
        // handler for the wildcard (Apple's developer forums, 2025).
        let ok = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { t in
            guard let t = t as? BGContinuedProcessingTask else { t.setTaskCompleted(success: false); return }
            MainActor.assumeIsolated { KeepRunning.shared.run(t) }
        }
        log("leaving: \(names) (\(busy.map(\.program).joined(separator: ", "))), registered \(ok)")
        guard ok else { return }
        // (asked once; the answer only decides whether "paused" below is shown)
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        let req = BGContinuedProcessingTaskRequest(identifier: id, title: String(localized: "Running in Pocket Distro"), subtitle: names)
        req.strategy = .fail                                      // (now or not at all: it is about this moment)
        do { try BGTaskScheduler.shared.submit(req) } catch { log("submit failed: \(error)") }
    }

    /// Back on screen. While the command still runs, the task (and its one Live Activity)
    /// stays: leaving again keeps it instead of ending it and starting a second one, which
    /// left a finished Live Activity above the new one each time.
    func back() {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [KeepRunning.pausedNote])
        guard task != nil else { return }
        let running = stillWorking
        log("back on screen after \(Int(Date().timeIntervalSince(started))) s, last tick \(Int(Date().timeIntervalSince(lastTick))) s ago\(running ? ", task kept" : "")")
        if !running { finish(success: true) }
    }

    /// iOS ended the task (it allows about an hour): the command waits until the app is opened
    /// again, so the person is told.
    private static let pausedNote = "com.heyobi.lxterm.paused"
    private func notifyPaused() {
        let c = UNMutableNotificationContent()
        c.title = String(localized: "Paused in the background")
        c.body = String(localized: "\(names) waits until you open Pocket Distro again.")
        c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: KeepRunning.pausedNote, content: c, trigger: nil))
    }

    /// Documents/keeprunning.log (Files › Pocket Distro): when iOS starts, keeps and ends the
    /// background task, and whether the command still printed meanwhile, to see where a long
    /// install stops in the background.
    private static let logFile = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("keeprunning.log")
    private var lastTick = Date()
    func log(_ line: String) {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let text = f.string(from: Date()) + "  " + line + "\n"
        let url = KeepRunning.logFile
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            if let size = try? h.seekToEnd(), size > 256 * 1024 { try? h.truncate(atOffset: 0) }
            try? h.write(contentsOf: Data(text.utf8))
        } else {
            try? Data(text.utf8).write(to: url)
        }
    }

    @available(iOS 26.0, *)
    private func run(_ t: BGContinuedProcessingTask) {
        if UIApplication.shared.applicationState == .active { t.setTaskCompleted(success: true); return }   // (already back)
        task = t
        started = Date()
        lastTick = Date()
        log("background task started (thermal \(ProcessInfo.processInfo.thermalState.rawValue), low power \(ProcessInfo.processInfo.isLowPowerModeEnabled))")
        t.progress.totalUnitCount = KeepRunning.units
        t.progress.completedUnitCount = 0
        t.expirationHandler = { Task { @MainActor in
            KeepRunning.shared.log("iOS ended the task after \(Int(Date().timeIntervalSince(KeepRunning.shared.started))) s (thermal \(ProcessInfo.processInfo.thermalState.rawValue))")
            let stillRunning = KeepRunning.shared.stillWorking
            if stillRunning && UIApplication.shared.applicationState != .active { KeepRunning.shared.notifyPaused() }
            KeepRunning.shared.finish(success: false)
        } }
        ticks = 0
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            MainActor.assumeIsolated { KeepRunning.shared.tick() }
        }
    }

    /// A command of the tabs it started for still runs, or a download of Programs.
    private var stillWorking: Bool {
        (store?.sessions.contains { ids.contains($0.id) && $0.runningProgram } ?? false)
            || downloads.contains { ProgramManager.shared.downloading[$0] != nil } || CodexAgent.shared.working
    }

    private func tick() {
        guard #available(iOS 26.0, *), let t = task as? BGContinuedProcessingTask else { return }
        let left = store?.sessions.filter { ids.contains($0.id) && $0.runningProgram } ?? []
        let dl = downloads.filter { ProgramManager.shared.downloading[$0] != nil }
        let now = Date()
        let gap = now.timeIntervalSince(lastTick)
        lastTick = now
        if gap > 6 { log("no tick for \(Int(gap)) s: the app was paused") }
        if left.isEmpty && dl.isEmpty && !CodexAgent.shared.working { log("command finished after \(Int(now.timeIntervalSince(started))) s"); finish(success: true); return }
        if dl.isEmpty, !left.isEmpty, !CodexAgent.shared.working, left.allSatisfy({ KeepRunning.agents.contains($0.program) && $0.secondsSinceOutput > 150 }) {
            log("\(left.map(\.program).joined(separator: ", ")) waiting for input after \(Int(now.timeIntervalSince(started))) s")
            let c = UNMutableNotificationContent()
            c.title = left.map(\.title).joined(separator: ", ")
            c.body = String(localized: "Done for now: waiting for you.")
            c.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
            finish(success: true); return
        }
        // How far a shell command is, nobody knows: the bar creeps towards the end and never
        // reaches it or goes back (it once jumped from 99 to 50%), and still moves by some
        // units every tick, because iOS ends first the tasks that show no progress.
        // Downloads alone know how far they are: their own fraction.
        let p = t.progress
        let elapsed = now.timeIntervalSince(started)
        var target = Int64(Double(KeepRunning.units) * (1 - exp(-elapsed / 900)))
        if left.isEmpty, !dl.isEmpty {
            let f = dl.map { ProgramManager.shared.downloading[$0] ?? 0 }.reduce(0, +) / Double(dl.count)
            target = Int64(Double(KeepRunning.units) * f)
        }
        p.completedUnitCount = min(KeepRunning.units - 1, max(p.completedUnitCount + 1, target))
        ticks += 1
        if ticks % 15 == 0 {
            let quiet = left.map { "\($0.program) quiet \(Int($0.secondsSinceOutput)) s" }.joined(separator: ", ")
            log("\(Int(now.timeIntervalSince(started))) s: \(quiet), bar \(p.completedUnitCount * 100 / max(1, p.totalUnitCount))%, thermal \(ProcessInfo.processInfo.thermalState.rawValue)")
        }
        if ticks % 5 == 1 {
            let s = Int(Date().timeIntervalSince(started))
            t.updateTitle(String(localized: "Running in Pocket Distro"),
                          subtitle: (left.map(\.title) + dl.map(ProgramManager.name) + (CodexAgent.shared.working ? ["Codex"] : [])).joined(separator: ", ") + String(format: " · %d:%02d", s / 60, s % 60))
        }
    }

    private static let units: Int64 = 1_000_000_000

    private func finish(success: Bool) {
        timer?.invalidate()
        timer = nil
        if #available(iOS 26.0, *), let t = task as? BGContinuedProcessingTask {
            if success { t.progress.completedUnitCount = t.progress.totalUnitCount }
            t.setTaskCompleted(success: success)
        }
        task = nil
        if UIApplication.shared.applicationState != .active { store?.saveAll() }   // (iOS pauses the app now, and may end it)
    }
}
