import ReplayKit
import SwiftUI
import UIKit

/// 系統的螢幕廣播選擇器。iOS 不允許 App 直接開始擷取整個畫面，
/// 必須由使用者在這個系統介面中選擇本 App 的 Broadcast Extension 並確認。
struct BroadcastPickerView: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(
            frame: CGRect(x: 0, y: 0, width: 60, height: 60)
        )
        picker.preferredExtension = CastConfig.broadcastExtensionBundleID
        picker.showsMicrophoneButton = false
        return picker
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {}
}
