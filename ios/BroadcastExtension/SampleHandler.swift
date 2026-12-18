import CoreMedia
import Foundation
import Network
import ReplayKit

/// ReplayKit Broadcast Upload Extension 入口。
///
/// 處理整個 iPhone 畫面（.video）與 App 聲音（.audioApp），
/// 不傳送麥克風（.audioMic）。電視位置由 Setup UI 的 setupInfo 決定：
/// 手動 IP 直接連線；自動模式用 Bonjour 搜尋 Android TV 接收端。
/// 全程不使用 App Group，Sideloadly 免費簽名也能運作。
final class SampleHandler: RPBroadcastSampleHandler {
    private let videoEncoder = H264Encoder()
    private let audioEncoder = AACEncoder()
    private let sender = TCPSender()
    private let discovery = TVDiscovery()

    private var sequence: UInt32 = 0
    private var hasSentVideoConfigForCurrentSize = false
    private var needsAudioConfig = true
    private var lastEncodedWidth = 0
    private var lastEncodedHeight = 0
    private var isConnected = false
    private var isBroadcastActive = false
    private var manualIPAddress: String?
    private var discoveredEndpoints: [NWEndpoint] = []
    private var triedEndpointDescriptions: Set<String> = []
    private var reconnectAttempts = 0
    private var discoveryTimeoutWorkItem: DispatchWorkItem?
    private let maxReconnectAttempts = 5

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        isBroadcastActive = true
        reconnectAttempts = 0
        triedEndpointDescriptions.removeAll()

        if let ipAddress = setupInfo?[CastConfig.setupManualIPAddressKey] as? String,
           CastConfig.isValidIPv4(ipAddress) {
            manualIPAddress = ipAddress
        } else {
            manualIPAddress = nil
        }

        videoEncoder.onEncodedFrame = { [weak self] frame in
            self?.sendVideo(frame)
        }
        audioEncoder.onConfigurationReady = { [weak self] in
            self?.needsAudioConfig = true
        }
        audioEncoder.onEncodedAudio = { [weak self] audio in
            self?.sendAudio(audio)
        }
        sender.onStateChange = { [weak self] connected in
            self?.handleConnectionChange(connected)
        }
        discovery.onEndpointsChanged = { [weak self] endpoints in
            guard let self, self.isBroadcastActive, self.manualIPAddress == nil else { return }
            self.discoveredEndpoints = endpoints
            if !self.isConnected {
                self.connectToNextDiscoveredEndpoint()
            }
        }
        discovery.onFailure = { [weak self] _ in
            guard let self, self.isBroadcastActive, !self.isConnected else { return }
            self.scheduleReconnectOrFail(
                message: "無法搜尋電視。請確認已允許「區域網路」權限，電視 App 已開啟，且 iPhone 與電視連到同一個 Wi-Fi。"
            )
        }

        if let manualIPAddress {
            sender.connect(host: manualIPAddress, port: CastConfig.tcpPort)
            scheduleDiscoveryTimeout()
        } else {
            discovery.start()
            scheduleDiscoveryTimeout()
        }
    }

    override func broadcastPaused() {
        // 暫停期間系統不會送畫面與聲音；不需要特別處理。
    }

    override func broadcastResumed() {
        videoEncoder.requestKeyframe()
        needsAudioConfig = true
    }

    override func broadcastFinished() {
        isBroadcastActive = false
        discoveryTimeoutWorkItem?.cancel()
        discoveryTimeoutWorkItem = nil
        discovery.stop()
        videoEncoder.invalidate()
        audioEncoder.invalidate()
        sender.disconnect()
    }

    override func processSampleBuffer(
        _ sampleBuffer: CMSampleBuffer,
        with sampleBufferType: RPSampleBufferType
    ) {
        switch sampleBufferType {
        case .video:
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            let sourceWidth = CVPixelBufferGetWidth(pixelBuffer)
            let sourceHeight = CVPixelBufferGetHeight(pixelBuffer)
            let target = videoEncoder.prepare(sourceWidth: sourceWidth, sourceHeight: sourceHeight)
            if target.width != lastEncodedWidth || target.height != lastEncodedHeight {
                lastEncodedWidth = target.width
                lastEncodedHeight = target.height
                hasSentVideoConfigForCurrentSize = false
            }
            let presentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            videoEncoder.encode(pixelBuffer: pixelBuffer, presentationTime: presentationTime)

        case .audioApp:
            // 未連線時不編碼，避免浪費 extension 的有限資源；
            // 連線後第一包音訊前會先送 audio config。
            guard isConnected else { return }
            audioEncoder.encode(sampleBuffer: sampleBuffer)

        case .audioMic:
            // 刻意不傳麥克風。
            return

        @unknown default:
            return
        }
    }

    // MARK: - 連線管理

    private func handleConnectionChange(_ connected: Bool) {
        guard isBroadcastActive else { return }
        isConnected = connected
        if connected {
            reconnectAttempts = 0
            discoveryTimeoutWorkItem?.cancel()
            discoveryTimeoutWorkItem = nil
            discovery.stop()
            // 新連線必須從 config + 關鍵幀開始，電視端才能解碼。
            hasSentVideoConfigForCurrentSize = false
            needsAudioConfig = true
            videoEncoder.requestKeyframe()
        } else {
            scheduleReconnectOrFail(
                message: "與電視的連線中斷。請確認電視 App 仍在前景，且 iPhone 與電視連到同一個 Wi-Fi。"
            )
        }
    }

    private func connectToNextDiscoveredEndpoint() {
        guard let endpoint = discoveredEndpoints.first(where: {
            !triedEndpointDescriptions.contains(String(describing: $0))
        }) else {
            return
        }
        triedEndpointDescriptions.insert(String(describing: endpoint))
        sender.connect(endpoint: endpoint)
    }

    private func scheduleReconnectOrFail(message: String) {
        guard isBroadcastActive, !isConnected else { return }
        reconnectAttempts += 1
        guard reconnectAttempts <= maxReconnectAttempts else {
            finishBroadcastWithError(NSError(
                domain: "com.example.iphonecast",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: message]
            ))
            return
        }

        let delay = min(1.0 * Double(reconnectAttempts), 5.0)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.isBroadcastActive, !self.isConnected else { return }
            if let manualIPAddress = self.manualIPAddress {
                self.sender.connect(host: manualIPAddress, port: CastConfig.tcpPort)
            } else {
                // 還有沒試過的接收端就直接試下一個，否則重新搜尋。
                let hasUntried = self.discoveredEndpoints.contains {
                    !self.triedEndpointDescriptions.contains(String(describing: $0))
                }
                if hasUntried {
                    self.connectToNextDiscoveredEndpoint()
                } else {
                    self.triedEndpointDescriptions.removeAll()
                    self.discovery.stop()
                    self.discovery.start()
                }
            }
        }
    }

    private func scheduleDiscoveryTimeout() {
        discoveryTimeoutWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.isBroadcastActive, !self.isConnected else { return }
            self.finishBroadcastWithError(NSError(
                domain: "com.example.iphonecast",
                code: 3,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "找不到電視。請確認電視已開啟「iPhone 投放接收」，iPhone 與電視連到同一個 Wi-Fi，並已允許「區域網路」權限；或改用手動 IP。"
                ]
            ))
        }
        discoveryTimeoutWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: workItem)
    }

    // MARK: - 封包傳送

    private func nextSequence() -> UInt32 {
        sequence &+= 1
        return sequence
    }

    private func sendVideo(_ frame: H264Encoder.EncodedFrame) {
        guard isConnected else {
            videoEncoder.requestKeyframe()
            return
        }

        if !hasSentVideoConfigForCurrentSize {
            guard frame.isKeyframe, let sps = frame.sps, let pps = frame.pps else {
                videoEncoder.requestKeyframe()
                return
            }
            let configPacket = CastProtocol.makePacket(
                type: .config,
                flags: [.keyframe, .hasParameterSets],
                timestampUs: frame.timestampUs,
                width: frame.width,
                height: frame.height,
                sequence: nextSequence(),
                payload: CastProtocol.makeConfigPayload(sps: sps, pps: pps)
            )
            if sender.send(configPacket, priority: .high) == .queued {
                hasSentVideoConfigForCurrentSize = true
            } else {
                videoEncoder.requestKeyframe()
                return
            }
        }

        var flags: CastProtocol.Flag = []
        if frame.isKeyframe { flags.insert(.keyframe) }
        if frame.sps != nil && frame.pps != nil { flags.insert(.hasParameterSets) }

        let packet = CastProtocol.makePacket(
            type: .video,
            flags: flags,
            timestampUs: frame.timestampUs,
            width: frame.width,
            height: frame.height,
            sequence: nextSequence(),
            payload: frame.annexBData
        )
        let result = sender.send(
            packet,
            priority: frame.isKeyframe ? .high : .normal,
            droppableVideo: !frame.isKeyframe
        )
        if result == .droppedNeedsKeyframe {
            videoEncoder.requestKeyframe()
        }
    }

    private func sendAudio(_ audio: AACEncoder.EncodedAudio) {
        guard isConnected else { return }

        if needsAudioConfig {
            let configPacket = CastProtocol.makePacket(
                type: .audioConfig,
                flags: [],
                timestampUs: audio.timestampUs,
                width: CastProtocol.audioSampleRate,
                height: CastProtocol.audioChannelCount,
                sequence: nextSequence(),
                payload: CastProtocol.makeAudioConfigPayload()
            )
            guard sender.send(configPacket, priority: .high) == .queued else {
                return
            }
            needsAudioConfig = false
        }

        let packet = CastProtocol.makePacket(
            type: .audio,
            flags: [],
            timestampUs: audio.timestampUs,
            width: CastProtocol.audioSampleRate,
            height: CastProtocol.audioChannelCount,
            sequence: nextSequence(),
            payload: audio.data
        )
        // 聲音優先於一般影格；若被丟棄，下一包 AAC 仍可獨立解碼，
        // 不需要像 H.264 參考幀那樣等待關鍵幀。
        _ = sender.send(packet, priority: .high)
    }
}
