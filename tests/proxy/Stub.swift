import Foundation

// tests/proxy: the app's VSCodeProxy.swift on a Mac, code-server's folder from CS_ROOT.
struct Distro {
    let root: URL
    static let debian = Distro(root: URL(fileURLWithPath: ProcessInfo.processInfo.environment["CS_ROOT"] ?? "/tmp/csroot"))
}
