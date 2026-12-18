import Foundation
import Network
import SwiftUI

/// 主 App 只負責說明與開啟系統廣播選單。
/// 電視搜尋在 Broadcast Extension 內完成；手動 IP 在系統廣播的
/// Setup UI 輸入，透過 setupInfo 傳給擴充功能，因此不需要 App Group。
struct ContentView: View {
    @StateObject private var discovery = TVDiscoveryModel()

    var body: some View {
        NavigationStack {
            Form {
                Section("自動搜尋 Android TV") {
                    Label(discovery.statusText, systemImage: discovery.isFound ? "tv.fill" : "magnifyingglass")
                        .foregroundStyle(discovery.isFound ? .green : .secondary)

                    Text("請先在電視開啟「iPhone 投放接收」，並確認 iPhone 與電視連到同一個 Wi-Fi。開始投放後，擴充功能會自動搜尋電視，不需要輸入 IP。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    Button("重新搜尋") {
                        discovery.restart()
                    }
                }

                Section("開始投放（畫面 + 聲音）") {
                    HStack {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("點右邊的廣播按鈕")
                                .font(.headline)
                            Text("選擇「iPhoneCast」後會出現設定畫面：保持「自動搜尋」直接開始，或切換到手動輸入電視 IP。聲音會一起投放到電視；麥克風不會傳送。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        BroadcastPickerView()
                            .frame(width: 60, height: 60)
                    }
                }

                Section("停止投放") {
                    Text("從螢幕頂端下滑開啟控制中心，點紅色的螢幕錄製／廣播圖示，再按停止。也可以回到這裡點廣播按鈕停止。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("說明") {
                    Text("投放包含 App 聲音，不包含麥克風。請只在可信的家庭區網使用，不要把電視的 \(CastConfig.tcpPort) 連接埠開放到網際網路。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("iPhone 投放到電視")
            .onAppear { discovery.start() }
            .onDisappear { discovery.stop() }
        }
    }
}

/// 主 App 內的搜尋狀態顯示（只瀏覽 Bonjour，不建立串流連線）。
/// 真正連線由 Broadcast Extension 在開始廣播後自行搜尋完成，
/// 避免主 App 與擴充功能之間需要共享狀態。
@MainActor
final class TVDiscoveryModel: ObservableObject {
    @Published private(set) var statusText = "正在搜尋電視…"
    @Published private(set) var isFound = false

    private var browser: NWBrowser?
    private let queue = DispatchQueue(label: "com.example.iphonecast.discovery-ui")

    func start() {
        guard browser == nil else { return }
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = false
        let browser = NWBrowser(
            for: .bonjour(type: CastConfig.bonjourServiceType, domain: nil),
            using: parameters
        )
        self.browser = browser

        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                switch state {
                case .failed:
                    self.isFound = false
                    self.statusText = "搜尋失敗，請確認已允許「區域網路」權限"
                case .waiting(_):
                    self.statusText = "等待區域網路…"
                default:
                    break
                }
            }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let names = results.compactMap { result -> String? in
                if case let .service(name, _, _, _) = result.endpoint {
                    return name
                }
                return nil
            }
            Task { @MainActor in
                guard let self else { return }
                if let first = names.first {
                    self.isFound = true
                    self.statusText = names.count > 1
                        ? "找到 \(names.count) 台接收端，將連到第一台：\(first)"
                        : "已找到電視：\(first)"
                } else {
                    self.isFound = false
                    self.statusText = "尚未找到電視，請確認電視 App 已開啟"
                }
            }
        }
        browser.start(queue: queue)
    }

    func restart() {
        stop()
        statusText = "正在搜尋電視…"
        isFound = false
        start()
    }

    func stop() {
        browser?.cancel()
        browser = nil
    }
}
