import ReplayKit
import UIKit

/// Broadcast Setup UI Extension。
///
/// 系統在開始廣播前顯示這個畫面。使用者選擇自動搜尋或手動輸入電視 IP，
/// 結果透過 setupInfo 直接傳給 Broadcast Upload Extension，
/// 因此不需要 App Group，主 App 與擴充功能也不需要共享 UserDefaults。
final class BroadcastSetupViewController: UIViewController {
    private let modeControl = UISegmentedControl(items: ["自動搜尋", "手動 IP"])
    private let ipTextField = UITextField()
    private let messageLabel = UILabel()
    private let defaultsKey = "lastManualTVIPAddress"

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        title = "投放到 Android TV"

        let titleLabel = UILabel()
        titleLabel.text = "選擇電視連線方式"
        titleLabel.font = .preferredFont(forTextStyle: .headline)

        let detailLabel = UILabel()
        detailLabel.text = "自動搜尋會找同一個 Wi-Fi 上已開啟「iPhone 投放接收」的電視。若找不到，請切換到手動 IP，輸入電視畫面上顯示的區網 IP。投放包含畫面與 App 聲音，不包含麥克風。"
        detailLabel.font = .preferredFont(forTextStyle: .footnote)
        detailLabel.textColor = .secondaryLabel
        detailLabel.numberOfLines = 0

        modeControl.selectedSegmentIndex = 0
        modeControl.addTarget(self, action: #selector(modeChanged), for: .valueChanged)

        ipTextField.placeholder = "電視 IP，例如 192.168.0.50"
        ipTextField.keyboardType = .decimalPad
        ipTextField.autocapitalizationType = .none
        ipTextField.autocorrectionType = .no
        ipTextField.borderStyle = .roundedRect
        ipTextField.text = UserDefaults.standard.string(forKey: defaultsKey)
        ipTextField.isEnabled = false
        ipTextField.alpha = 0.45

        messageLabel.font = .preferredFont(forTextStyle: .footnote)
        messageLabel.textColor = .systemRed
        messageLabel.numberOfLines = 0

        let startButton = UIButton(type: .system)
        startButton.setTitle("開始投放", for: .normal)
        startButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        startButton.addTarget(self, action: #selector(startBroadcast), for: .touchUpInside)

        let cancelButton = UIButton(type: .system)
        cancelButton.setTitle("取消", for: .normal)
        cancelButton.addTarget(self, action: #selector(cancelBroadcast), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [
            titleLabel,
            detailLabel,
            modeControl,
            ipTextField,
            messageLabel,
            startButton,
            cancelButton
        ])
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 32),
            ipTextField.heightAnchor.constraint(equalToConstant: 44)
        ])
    }

    @objc private func modeChanged() {
        let manual = modeControl.selectedSegmentIndex == 1
        ipTextField.isEnabled = manual
        ipTextField.alpha = manual ? 1 : 0.45
        messageLabel.text = nil
        if manual {
            ipTextField.becomeFirstResponder()
        } else {
            view.endEditing(true)
        }
    }

    @objc private func startBroadcast() {
        let manual = modeControl.selectedSegmentIndex == 1
        var setupInfo: [String: NSCoding & NSObjectProtocol] = [
            CastConfig.setupDiscoveryModeKey: (manual
                ? CastConfig.discoveryModeManual
                : CastConfig.discoveryModeAuto) as NSString
        ]

        if manual {
            let ipAddress = (ipTextField.text ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard CastConfig.isValidIPv4(ipAddress) else {
                messageLabel.text = "請輸入正確的電視 IPv4 位址，例如 192.168.0.50。"
                return
            }
            // 只存在 Setup UI Extension 自己的容器，下次預填用；
            // Upload Extension 收到的是 setupInfo，不依賴共享儲存。
            UserDefaults.standard.set(ipAddress, forKey: defaultsKey)
            setupInfo[CastConfig.setupManualIPAddressKey] = ipAddress as NSString
        }

        // broadcastURL 在本專案不使用（不是上傳到網路服務），
        // ReplayKit API 要求傳入 URL，使用本機佔位位址。
        let broadcastURL = URL(string: "http://localhost/iphonecast")!
        extensionContext?.completeRequest(
            withBroadcast: broadcastURL,
            setupInfo: setupInfo
        )
    }

    @objc private func cancelBroadcast() {
        let error = NSError(
            domain: "com.example.iphonecast.setup",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "使用者取消投放設定。"]
        )
        extensionContext?.cancelRequest(withError: error)
    }
}
