import Foundation
import Network
import Darwin

/// Observes the phone's CarPlay control service. Discovery is diagnostic until a
/// service can be matched to the intended phone; never triggers unrelated peers.
final class CarPlayControlBrowser {
    private var browser: NWBrowser?
    var onLog: ((String) -> Void)?
    func start() {
        stop()
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_carplay-ctrl._tcp", domain: nil), using: .tcp)
        self.browser = browser
        browser.stateUpdateHandler = { [weak self] state in
            if case .failed(let error) = state { self?.onLog?(CWL("CarPlay 控制服务发现失败：{1}", [String(describing: error.localizedDescription)])) }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            self?.onLog?(CWL("发现 {1} 个 CarPlay 控制服务", [String(describing: results.count)]))
            for result in results { self?.onLog?(CWL("CarPlay 控制端点：{1}", [String(describing: result.endpoint)])) }
        }
        browser.start(queue: .main)
    }
    func stop() { browser?.cancel(); browser = nil }
}
