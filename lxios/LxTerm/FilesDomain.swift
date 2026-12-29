import FileProvider
import Foundation
import UIKit

/// "Pocket Distro" in the Files app's Locations: the File Provider domain of lxios/LxTermFiles,
/// added once at launch; while the app runs, the working set is signalled every few seconds
/// so that what Linux programs write into /root/Files shows up in Files.
@MainActor
enum FilesDomain {
    static let domain = NSFileProviderDomain(identifier: NSFileProviderDomainIdentifier("lxterm"), displayName: "Pocket Distro")
    private static var timer: Timer?
    private static var pending: Timer?
    private static var signalling = false
    private static var again = false

    /// Coalesce bursts from drag/drop and downloads. Flush immediately when
    /// leaving the app, even if the normal delay has not elapsed yet.
    static func changed(immediately: Bool = false) {
        if !immediately {
            guard pending == nil else { return }
            pending = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { _ in
                Task { @MainActor in changed(immediately: true) }
            }
            return
        }
        pending?.invalidate()
        pending = nil
        guard !signalling else { again = true; return }
        guard let manager = NSFileProviderManager(for: domain) else { return }
        signalling = true
        manager.signalEnumerator(for: .workingSet) { _ in
            Task { @MainActor in
                signalling = false
                if again { again = false; changed(immediately: true) }
            }
        }
    }

    static func register() {
        guard timer == nil, FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: SharedFiles.group) != nil else { return }
        // A domain added before the rename keeps its old name ("LxTerm") in Files: adding it
        // again does not rename it. Such a domain is removed and added anew; the files stay,
        // they live in the app group's folder (/root/Files), not in the system's copy.
        let id = domain.identifier.rawValue, name = domain.displayName
        let add: @Sendable () -> Void = {
            Task { @MainActor in
                do {
                    try await NSFileProviderManager.add(domain)
                    UserDefaults.standard.removeObject(forKey: "filesDomainError")
                } catch {
                    UserDefaults.standard.set(String(describing: error), forKey: "filesDomainError")
                }
            }
        }
        NSFileProviderManager.getDomainsWithCompletionHandler { domains, _ in
            if let old = domains.first(where: { $0.identifier.rawValue == id && $0.displayName != name }) {
                NSFileProviderManager.remove(old) { _ in add() }
            } else { add() }
        }
        // (each time the extension looks through the whole folder: not too often while Linux is
        // on screen, and once when the person leaves, perhaps for Files)
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in
            Task { @MainActor in changed() }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { changed(immediately: true) }
        }
    }
}
