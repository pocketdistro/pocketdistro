import MetricKit
import UIKit

/// What happened when the app went away without a word: iOS hands the app its own crash and
/// hang reports (MetricKit) at the next launch, and they go to Documents/Diagnostics
/// (Files › Pocket Distro), next to a short log of what the app was doing just before
/// (links opened, servers started, memory warnings). Nothing leaves the phone.
final class Diagnostics: NSObject, MXMetricManagerSubscriber {
    static let shared = Diagnostics()
    static let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Diagnostics")
    static let events = dir.appendingPathComponent("events.log")
    private static let queue = DispatchQueue(label: "diagnostics")

    func start() {
        try? FileManager.default.createDirectory(at: Self.dir, withIntermediateDirectories: true)
        MXMetricManager.shared.add(self)
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil) { _ in
            Diagnostics.note("memory warning, footprint \(Diagnostics.footprintMB()) MB")
        }
        let v = Bundle.main.infoDictionary
        Self.note("launch \(v?["CFBundleShortVersionString"] ?? "?") (\(v?["CFBundleVersion"] ?? "?")), footprint \(Self.footprintMB()) MB")
    }

    /// One line in events.log (kept to its last ~200 KB).
    static func note(_ s: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(s)\n"
        queue.async {
            let f = events
            if let h = try? FileHandle(forWritingTo: f) {
                // (the throwing calls: the old ones end the app when the storage is full)
                _ = try? h.seekToEnd(); try? h.write(contentsOf: Data(line.utf8))
                let size = (try? h.offset()) ?? 0; try? h.close()
                if size > 400_000, let d = try? Data(contentsOf: f) { try? d.suffix(200_000).write(to: f) }
            } else {
                try? Data(line.utf8).write(to: f)
            }
        }
    }

    static func footprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return r == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : -1
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for p in payloads {
            let name = "diagnostic-\(Int(p.timeStampEnd.timeIntervalSince1970)).json"
            try? p.jsonRepresentation().write(to: Self.dir.appendingPathComponent(name))
            if p.crashDiagnostics?.isEmpty == false { UserDefaults.standard.set(name, forKey: Report.crashKey) }
            Self.note("iOS report saved: \(name) (crashes \(p.crashDiagnostics?.count ?? 0), hangs \(p.hangDiagnostics?.count ?? 0))")
        }
    }

    func didReceive(_ payloads: [MXMetricPayload]) {
        for p in payloads {
            guard let exits = p.applicationExitMetrics else { continue }
            let f = exits.foregroundExitData, b = exits.backgroundExitData
            Self.note("exits: foreground crash \(f.cumulativeBadAccessExitCount + f.cumulativeAbnormalExitCount + f.cumulativeIllegalInstructionExitCount), memory \(f.cumulativeMemoryResourceLimitExitCount), watchdog \(f.cumulativeAppWatchdogExitCount); background memory \(b.cumulativeMemoryResourceLimitExitCount + b.cumulativeMemoryPressureExitCount), suspended-with-lock \(b.cumulativeSuspendedWithLockedFileExitCount), crash \(b.cumulativeBadAccessExitCount + b.cumulativeAbnormalExitCount)")
        }
    }
}
