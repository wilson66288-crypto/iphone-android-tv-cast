package com.example.iphonecasttv

import android.util.Log
import android.view.Surface
import java.io.BufferedInputStream
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketException

/**
 * TCP 接收伺服器：監聽 [Protocol.TCP_PORT]，一次接受一台 iPhone 連線，
 * 中斷後自動回到等待狀態。
 */
class StreamReceiver(
    private val surfaceProvider: () -> Surface?,
    private val onStatusChanged: (String) -> Unit,
    private val onVideoSizeChanged: (Int, Int) -> Unit
) {
    @Volatile
    private var running = false
    private var serverSocket: ServerSocket? = null
    private var clientSocket: Socket? = null
    private var thread: Thread? = null
    private val decoder = H264Decoder()
    private val clock = PlaybackClock()
    private val audioDecoder = AacDecoder(clock)

    fun start() {
        if (running) return
        running = true
        audioDecoder.start()
        thread = Thread({ serveLoop() }, "stream-receiver").apply {
            isDaemon = true
            start()
        }
    }

    fun stop() {
        running = false
        audioDecoder.stop()
        closeQuietly(clientSocket)
        closeQuietly(serverSocket)
        thread?.interrupt()
        thread = null
    }

    private fun serveLoop() {
        try {
            val server = ServerSocket()
            server.reuseAddress = true
            server.bind(java.net.InetSocketAddress(Protocol.TCP_PORT))
            serverSocket = server
            while (running) {
                onStatusChanged("等待 iPhone 連線…")
                val client = try {
                    server.accept()
                } catch (e: SocketException) {
                    if (running) Log.e(TAG, "accept 失敗", e)
                    break
                }
                clientSocket = client
                client.tcpNoDelay = true
                client.receiveBufferSize = 1024 * 1024
                Log.i(TAG, "iPhone 已連線：${client.inetAddress?.hostAddress}")
                onStatusChanged("iPhone 已連線，等待畫面與聲音…")
                try {
                    receiveFrom(client)
                } catch (e: Exception) {
                    if (running) Log.w(TAG, "連線中斷：${e.message}")
                } finally {
                    decoder.release()
                    audioDecoder.clear()
                    clock.reset()
                    closeQuietly(client)
                    clientSocket = null
                    if (running) onStatusChanged("連線中斷，等待 iPhone 重新連線…")
                }
            }
        } catch (e: Exception) {
            Log.e(TAG, "無法啟動接收伺服器", e)
            onStatusChanged("無法開啟連接埠 ${Protocol.TCP_PORT}：${e.message}")
        } finally {
            decoder.release()
            audioDecoder.clear()
            clock.reset()
            closeQuietly(serverSocket)
            serverSocket = null
        }
    }

    private fun receiveFrom(client: Socket) {
        val input = BufferedInputStream(client.getInputStream(), 256 * 1024)
        var waitingForKeyframe = true
        var framesReceived = 0L

        while (running) {
            val packet = Protocol.readPacket(input) ?: break
            when (packet.type) {
                Protocol.TYPE_CONFIG -> {
                    val config = Protocol.parseConfig(packet.payload)
                    val surface = surfaceProvider()
                    if (surface == null || !surface.isValid) {
                        Log.w(TAG, "Surface 尚未就緒，略過 config")
                        waitingForKeyframe = true
                        continue
                    }
                    decoder.configure(surface, packet.width, packet.height, config.sps, config.pps)
                    onVideoSizeChanged(packet.width, packet.height)
                    waitingForKeyframe = false
                    onStatusChanged("投放中")
                }
                Protocol.TYPE_VIDEO -> {
                    if (!decoder.isConfigured) {
                        // 還沒收到 config，無法解碼。
                        continue
                    }
                    if (decoder.needsReconfigure(packet.width, packet.height)) {
                        // 尺寸改變但還沒收到新 config，等 iOS 送來。
                        waitingForKeyframe = true
                        continue
                    }
                    if (waitingForKeyframe && !packet.isKeyframe) {
                        continue
                    }
                    val accepted = decoder.decode(packet.payload, packet.timestampUs, clock)
                    if (accepted) {
                        waitingForKeyframe = false
                        framesReceived++
                        if (framesReceived == 1L) {
                            onStatusChanged("投放中")
                        }
                    } else if (!packet.isKeyframe) {
                        // 丟棄了參考幀，必須等下一個關鍵幀才能繼續解碼。
                        waitingForKeyframe = true
                    }
                }
                Protocol.TYPE_AUDIO_CONFIG -> {
                    val audioConfig = Protocol.parseAudioConfig(packet.payload)
                    audioDecoder.configure(audioConfig)
                    Log.i(
                        TAG,
                        "收到音訊設定：${audioConfig.sampleRate} Hz, " +
                            "${audioConfig.channelCount} ch, ${audioConfig.bitRate} bps"
                    )
                }
                Protocol.TYPE_AUDIO -> {
                    audioDecoder.enqueue(packet.payload, packet.timestampUs)
                }
                else -> Log.w(TAG, "忽略未知封包類型：${packet.type}")
            }
        }
    }

    private fun closeQuietly(socket: Socket?) {
        try {
            socket?.close()
        } catch (_: Exception) {
        }
    }

    private fun closeQuietly(socket: ServerSocket?) {
        try {
            socket?.close()
        } catch (_: Exception) {
        }
    }

    private companion object {
        const val TAG = "StreamReceiver"
    }
}
