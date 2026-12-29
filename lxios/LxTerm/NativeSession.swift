import Foundation

/// One ownership token for the app's side of a session. Background saves and
/// delayed pastes can keep their own strong reference while the tab closes.
final class NativeSession: @unchecked Sendable {
    private let pointer: OpaquePointer

    /// Consumes a passRetained callback context, including on startup failure.
    init?(_ pointer: OpaquePointer?, context: UnsafeMutableRawPointer) {
        guard let pointer else {
            Unmanaged<AnyObject>.fromOpaque(context).release()
            return nil
        }
        self.pointer = pointer
        lx_session_set_cleanup(pointer) { ctx in
            if let ctx { Unmanaged<AnyObject>.fromOpaque(ctx).release() }
        }
    }

    deinit { lx_session_release(pointer) }

    func use<T>(_ body: (OpaquePointer) -> T) -> T {
        withExtendedLifetime(self) { body(pointer) }
    }

    func close() { use(lx_session_close) }
}

/// Keep the owner alive until the bridge finishes reading the bytes.
func lx_session_input(_ session: NativeSession, _ bytes: UnsafePointer<CChar>, _ count: Int) {
    session.use { lx_session_input($0, bytes, count) }
}

func lx_session_resize(_ session: NativeSession, _ cols: Int32, _ rows: Int32) {
    session.use { lx_session_resize($0, cols, rows) }
}
