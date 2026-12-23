import FileProvider
import Foundation
import UIKit

/// "Pocket Distro" in the Files app's Locations: the File Provider domain of lxios/LxTermFiles,
/// added once at launch; while the app runs, the working set is signalled every few seconds
/// so that what Linux programs write into /root/Files shows up in Files.
enum FilesDomain {
    static let domain = NSFileProviderDomain(identifier: NSFileProviderDomainIdentifier("lxterm"), displayName: "Pocket Distro")
    private static var timer: Timer?

    static func register() {
        guard FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: SharedFiles.group) != nil else { return }
        // A domain added before the rename keeps its old name ("LxTerm") in Files: adding it
        // again does not rename it. Such a domain is removed and added anew; the files stay,
        // they live in the app group's folder (/root/Files), not in the system's copy.
        NSFileProviderManager.getDomainsWithCompletionHandler { domains, _ in
            let add = {
                NSFileProviderManager.add(domain) { e in
                    UserDefaults.standard.set(e.map { "\($0)" }, forKey: "filesDomainError")   // (diagnostics)
                }
            }
            if let old = domains.first(where: { $0.identifier == domain.identifier && $0.displayName != domain.displayName }) {
                NSFileProviderManager.remove(old) { _ in add() }
            } else { add() }
        }
        // (each time the extension looks through the whole folder: not too often while Linux is
        // on screen, and once when the person leaves, perhaps for Files)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in SharedFiles.changed() }
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in SharedFiles.changed() }
    }
}
