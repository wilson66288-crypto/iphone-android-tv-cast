import Foundation
import Network

/// 區網 TCP 傳送端，含優先佇列與背壓丟幀。
///
/// 優先順序：config / audio config / AAC 音訊 / 關鍵幀為 high，
/// 一般影格為 normal。網路塞車時先丟 normal 影格，保留聲音與關鍵幀，
/// 避免聲音斷續或電視端失去解碼同步。
final class TCPSender {
    enum Priority {
        case high
        case normal
    }

    enum SendResult {
        case queued
        case droppedNeedsKeyframe
        case dropped
        case notConnected
    }

    private struct QueuedPacket {
        let data: Data
        let priority: Priority
        let order: UInt64
    }

    private let queue = DispatchQueue(label: "com.example.iphonecast.tcp-sender")
    private var connection: NWConnection?
    private var queuedPackets: [QueuedPacket] = []
    private var inFlightBytes = 0
    private var isSending = false
    private var isReady = false
    private var nextOrder: UInt64 = 0
    private let maxQueuedBytes = 2 * 1024 * 1024
    private let hardMaxQueuedBytes = 4 * 1024 * 1024

    var onStateChange: ((Bool) -> Void)?

    func connect(host: String, port: UInt16) {
        connect(endpoint: .hostPort(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port) ?? 8765
        ))
    }

    func connect(endpoint: NWEndpoint) {
        queue.async { [weak self] in
            guard let self else { return }
            self.disconnectLocked(notify: false)

            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            parameters.includePeerToPeer = false
            if let tcpOptions = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
                tcpOptions.version = .v4
            }

            let connection = NWConnection(to: endpoint, using: parameters)
            self.connection = connection
            connection.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                self.queue.async {
                    switch state {
                    case .ready:
                        self.isReady = true
                        self.onStateChange?(true)
                        self.pumpLocked()
                    case .failed, .cancelled:
                        let wasReady = self.isReady
                        self.isReady = false
                        self.queuedPackets.removeAll()
                        self.inFlightBytes = 0
                        self.isSending = false
                        if wasReady || self.connection === connection {
                            self.onStateChange?(false)
                        }
                    default:
                        break
                    }
                }
            }
            connection.start(queue: self.queue)
        }
    }

    /// 同步判斷是否接受封包；實際送出由內部佇列依優先順序進行。
    func send(_ data: Data, priority: Priority, droppableVideo: Bool = false) -> SendResult {
        var result: SendResult = .notConnected
        let semaphore = DispatchSemaphore(value: 0)
        queue.async { [weak self] in
            defer { semaphore.signal() }
            guard let self, self.connection != nil, self.isReady else {
                result = .notConnected
                return
            }

            let queuedBytes = self.queuedPackets.reduce(0) { $0 + $1.data.count }
                + self.inFlightBytes
            if droppableVideo && queuedBytes + data.count > self.maxQueuedBytes {
                result = .droppedNeedsKeyframe
                return
            }
            if queuedBytes + data.count > self.hardMaxQueuedBytes {
                // 極端塞車時連 high 也要丟，避免 extension 記憶體爆掉。
                // 音訊封包很小，正常情況下不會走到這裡。
                result = droppableVideo ? .droppedNeedsKeyframe : .dropped
                return
            }

            self.nextOrder &+= 1
            self.queuedPackets.append(QueuedPacket(
                data: data,
                priority: priority,
                order: self.nextOrder
            ))
            result = .queued
            self.pumpLocked()
        }
        semaphore.wait()
        return result
    }

    func disconnect() {
        queue.async { [weak self] in
            self?.disconnectLocked(notify: false)
        }
    }

    private func pumpLocked() {
        guard isReady, !isSending, let connection, !queuedPackets.isEmpty else { return }

        let index = queuedPackets.firstIndex(where: { $0.priority == .high }) ?? 0
        let packet = queuedPackets.remove(at: index)
        isSending = true
        inFlightBytes = packet.data.count

        connection.send(content: packet.data, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            self.queue.async {
                self.isSending = false
                self.inFlightBytes = 0
                if error != nil {
                    self.isReady = false
                    self.queuedPackets.removeAll()
                    self.onStateChange?(false)
                    return
                }
                self.pumpLocked()
            }
        })
    }

    private func disconnectLocked(notify: Bool) {
        connection?.cancel()
        connection = nil
        queuedPackets.removeAll()
        inFlightBytes = 0
        isSending = false
        isReady = false
        if notify {
            onStateChange?(false)
        }
    }
}
