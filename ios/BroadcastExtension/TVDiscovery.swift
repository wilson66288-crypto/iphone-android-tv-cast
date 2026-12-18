import Foundation
import Network

/// Broadcast Extension 內的 Bonjour 搜尋。
/// Android TV 接收端以 NSD 廣播 _iphonecast._tcp；這裡找到後
/// 直接用 NWEndpoint.service 連線，不需要知道電視 IP，也不需要 App Group。
final class TVDiscovery {
    private let queue = DispatchQueue(label: "com.example.iphonecast.tv-discovery")
    private var browser: NWBrowser?
    private var endpointsByName: [String: NWEndpoint] = [:]

    /// 找到的接收端 endpoint 清單（依名稱排序，結果穩定）。
    var onEndpointsChanged: (([NWEndpoint]) -> Void)?
    var onFailure: ((NWError) -> Void)?

    func start() {
        queue.async { [weak self] in
            guard let self, self.browser == nil else { return }
            let parameters = NWParameters.tcp
            parameters.includePeerToPeer = false
            let browser = NWBrowser(
                for: .bonjour(type: CastConfig.bonjourServiceType, domain: nil),
                using: parameters
            )
            self.browser = browser

            browser.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                if case let .failed(error) = state {
                    self.onFailure?(error)
                }
            }
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                guard let self else { return }
                var found: [String: NWEndpoint] = [:]
                for result in results {
                    if case let .service(name, _, _, _) = result.endpoint {
                        found[name] = result.endpoint
                    }
                }
                self.endpointsByName = found
                let endpoints = found.keys.sorted().compactMap { found[$0] }
                self.onEndpointsChanged?(endpoints)
            }
            browser.start(queue: self.queue)
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.browser?.cancel()
            self?.browser = nil
            self?.endpointsByName.removeAll()
        }
    }
}
