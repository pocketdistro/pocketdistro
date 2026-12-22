#if DEBUG
import Foundation

/// CI (launch argument -closetest): terminals closed while programs in them still print (build
/// 133 crashed there: the engine wrote to a Session that was gone). Documents/closetest.txt
/// says how far it got.
@MainActor enum CloseTest {
    private struct Gone { weak var session: Session? }

    static func run(_ d: Distro) {
        let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("closetest.txt")
        func say(_ s: String) { try? Data(s.utf8).write(to: file) }
        Task { @MainActor in
            var gone: [Gone] = []
            for round in 1...12 {
                say("round \(round)")
                var open = (0..<3).map { _ in Session(distro: d) }
                for s in open { s.start() }
                try? await Task.sleep(for: .milliseconds(1200))
                let noise = "for i in 1 2 3; do (while :; do printf '\\033]0;x\\007%s\\n' aaaaaaaaaaaaaaaaaaaaaaaa; done) & done; wait\r"
                for s in open { s.sendKeys(Array(noise.utf8)) }
                try? await Task.sleep(for: .milliseconds(1200))
                for s in open { s.close(); gone.append(Gone(session: s)) }
                open = []
                try? await Task.sleep(for: .milliseconds(300))
            }
            try? await Task.sleep(for: .seconds(2))
            say("done: \(gone.count) closed, \(gone.filter { $0.session == nil }.count) freed")
        }
    }
}
#endif
