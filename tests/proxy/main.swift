import Foundation

VSCodeProxy.shared.start()
DispatchQueue.main.asyncAfter(deadline: .now() + 1) { print("proxy ready:", VSCodeProxy.shared.ready); fflush(stdout) }
RunLoop.main.run()
