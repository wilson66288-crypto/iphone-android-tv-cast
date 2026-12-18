import Foundation

/// 主 App、Broadcast Setup UI Extension 與 Broadcast Upload Extension 共用常數。
///
/// 本專案刻意不使用 App Group：Sideloadly 以免費 Apple ID 重簽時，
/// App Group entitlement 可能被移除，導致主 App 存的設定擴充功能讀不到。
/// 電視位置改由 Bonjour 自動搜尋；手動 IP 則由 Broadcast Setup UI
/// 透過 setupInfo 直接傳給 Upload Extension。
enum CastConfig {
    static let broadcastExtensionBundleID = "com.example.iphonecast.BroadcastExtension"
    static let bonjourServiceType = "_iphonecast._tcp"
    static let tcpPort: UInt16 = 8765

    /// Broadcast Setup UI -> Upload Extension 的 setupInfo key。
    static let setupManualIPAddressKey = "manualTVIPAddress"
    static let setupDiscoveryModeKey = "discoveryMode"
    static let discoveryModeAuto = "auto"
    static let discoveryModeManual = "manual"

    static func isValidIPv4(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard !part.isEmpty,
                  part.allSatisfy(\.isNumber),
                  let number = Int(part),
                  (0...255).contains(number) else {
                return false
            }
            return String(number) == String(part)
        }
    }
}

/// ICTV 串流協定 v2（與 Android 端 Protocol.kt 必須一致，詳見 docs/PROTOCOL.md）。
///
/// 每個封包 = 32 bytes header（big-endian）+ payload：
///   magic      UInt32  0x49435456 ("ICTV")
///   version    UInt8   2
///   type       UInt8   1 = video config, 2 = video, 3 = audio config, 4 = audio
///   flags      UInt16  bit0 = keyframe, bit1 = has SPS/PPS
///   payloadLen UInt32
///   timestamp  UInt64  微秒，ReplayKit presentation timestamp
///   width      UInt32  video: 畫面寬；audio: sample rate
///   height     UInt32  video: 畫面高；audio: channel count
///   sequence   UInt32
///
/// 新版 Android 接收端同時接受 v1（只有畫面）與 v2（畫面 + AAC 聲音）；
/// 舊版接收端會拒絕 v2，升級時請兩端一起更新。
enum CastProtocol {
    static let magic: UInt32 = 0x4943_5456
    static let version: UInt8 = 2
    static let headerSize = 32
    static let maxPayloadSize = 8 * 1024 * 1024

    static let audioSampleRate = 48_000
    static let audioChannelCount = 2
    static let audioBitRate = 128_000
    /// AAC-LC、48 kHz、立體聲的 AudioSpecificConfig。
    static let audioSpecificConfig = Data([0x11, 0x90])

    enum PacketType: UInt8 {
        case config = 1
        case video = 2
        case audioConfig = 3
        case audio = 4
    }

    struct Flag: OptionSet {
        let rawValue: UInt16
        static let keyframe = Flag(rawValue: 1 << 0)
        static let hasParameterSets = Flag(rawValue: 1 << 1)
    }

    static func makePacket(
        type: PacketType,
        flags: Flag,
        timestampUs: UInt64,
        width: Int,
        height: Int,
        sequence: UInt32,
        payload: Data
    ) -> Data {
        var data = Data(capacity: headerSize + payload.count)
        data.appendBigEndian(magic)
        data.append(version)
        data.append(type.rawValue)
        data.appendBigEndian(flags.rawValue)
        data.appendBigEndian(UInt32(payload.count))
        data.appendBigEndian(timestampUs)
        data.appendBigEndian(UInt32(width))
        data.appendBigEndian(UInt32(height))
        data.appendBigEndian(sequence)
        data.append(payload)
        return data
    }

    /// Video config payload：spsLen UInt16 + ppsLen UInt16 + SPS + PPS（raw NAL）。
    static func makeConfigPayload(sps: Data, pps: Data) -> Data {
        var payload = Data(capacity: 4 + sps.count + pps.count)
        payload.appendBigEndian(UInt16(sps.count))
        payload.appendBigEndian(UInt16(pps.count))
        payload.append(sps)
        payload.append(pps)
        return payload
    }

    /// Audio config payload：
    /// sampleRate UInt32 + channelCount UInt16 + bitRate UInt32 +
    /// audioSpecificConfigLen UInt16 + AudioSpecificConfig bytes。
    static func makeAudioConfigPayload() -> Data {
        var payload = Data(capacity: 12 + audioSpecificConfig.count)
        payload.appendBigEndian(UInt32(audioSampleRate))
        payload.appendBigEndian(UInt16(audioChannelCount))
        payload.appendBigEndian(UInt32(audioBitRate))
        payload.appendBigEndian(UInt16(audioSpecificConfig.count))
        payload.append(audioSpecificConfig)
        return payload
    }
}

extension Data {
    mutating func appendBigEndian(_ value: UInt16) {
        var bigEndian = value.bigEndian
        Swift.withUnsafeBytes(of: &bigEndian) { append(contentsOf: $0) }
    }

    mutating func appendBigEndian(_ value: UInt32) {
        var bigEndian = value.bigEndian
        Swift.withUnsafeBytes(of: &bigEndian) { append(contentsOf: $0) }
    }

    mutating func appendBigEndian(_ value: UInt64) {
        var bigEndian = value.bigEndian
        Swift.withUnsafeBytes(of: &bigEndian) { append(contentsOf: $0) }
    }
}
