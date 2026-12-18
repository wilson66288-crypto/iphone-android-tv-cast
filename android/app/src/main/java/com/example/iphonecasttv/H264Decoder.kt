package com.example.iphonecasttv

import android.media.MediaCodec
import android.media.MediaFormat
import android.util.Log
import android.view.Surface
import java.nio.ByteBuffer

/**
 * MediaCodec H.264 解碼器，輸出到 Surface。
 *
 * 執行緒模型：所有方法都只在接收執行緒呼叫，避免 MediaCodec 並發存取。
 * Surface 由 MainActivity 提供；Surface 銷毀時呼叫 [release]。
 */
class H264Decoder {
    private var codec: MediaCodec? = null
    private var configuredWidth = 0
    private var configuredHeight = 0
    private val bufferInfo = MediaCodec.BufferInfo()

    val isConfigured: Boolean get() = codec != null

    /**
     * 依 config 封包（SPS/PPS + 尺寸）設定或重設解碼器。
     * 尺寸改變（例如 iPhone 旋轉）時會完整重建 codec。
     */
    fun configure(surface: Surface, width: Int, height: Int, sps: ByteArray, pps: ByteArray) {
        release()
        val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height)
        // MediaCodec 的 csd-0 / csd-1 需要 Annex B 格式（帶 start code）。
        format.setByteBuffer("csd-0", ByteBuffer.wrap(withStartCode(sps)))
        format.setByteBuffer("csd-1", ByteBuffer.wrap(withStartCode(pps)))
        format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, Protocol.MAX_PAYLOAD_SIZE)
        format.setInteger(MediaFormat.KEY_FRAME_RATE, 60)

        val newCodec = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        newCodec.configure(format, surface, null, 0)
        newCodec.start()
        codec = newCodec
        configuredWidth = width
        configuredHeight = height
        Log.i(TAG, "解碼器已設定：${width}x$height")
    }

    fun needsReconfigure(width: Int, height: Int): Boolean {
        return codec == null || width != configuredWidth || height != configuredHeight
    }

    /**
     * 送入一個 Annex B access unit 並盡量輸出已解碼畫面。
     * 拿不到 input buffer 時丟棄這一幀（回傳 false），避免延遲累積。
     */
    fun decode(annexBData: ByteArray, timestampUs: Long, clock: PlaybackClock): Boolean {
        val activeCodec = codec ?: return false
        return try {
            val inputIndex = activeCodec.dequeueInputBuffer(INPUT_TIMEOUT_US)
            if (inputIndex < 0) {
                drainOutput(activeCodec, clock)
                return false
            }
            val inputBuffer = activeCodec.getInputBuffer(inputIndex)
            if (inputBuffer == null) {
                activeCodec.queueInputBuffer(inputIndex, 0, 0, timestampUs, 0)
                return false
            }
            inputBuffer.clear()
            if (annexBData.size > inputBuffer.capacity()) {
                Log.w(TAG, "畫面資料 ${annexBData.size} 超過 input buffer ${inputBuffer.capacity()}，丟棄")
                activeCodec.queueInputBuffer(inputIndex, 0, 0, timestampUs, 0)
                return false
            }
            inputBuffer.put(annexBData)
            activeCodec.queueInputBuffer(inputIndex, 0, annexBData.size, timestampUs, 0)
            drainOutput(activeCodec, clock)
            true
        } catch (e: IllegalStateException) {
            Log.e(TAG, "解碼失敗，釋放 codec 等待重新設定", e)
            release()
            false
        }
    }

    private fun drainOutput(activeCodec: MediaCodec, clock: PlaybackClock) {
        while (true) {
            val outputIndex = activeCodec.dequeueOutputBuffer(bufferInfo, 0)
            when {
                outputIndex >= 0 -> {
                    if (bufferInfo.size > 0) {
                        // 以影音共用時鐘排程顯示時間，與 AAC 聲音基本對齊；
                        // 已過期的畫面立即顯示，避免延遲累積。
                        val renderTimeNs = clock.renderTimeNs(bufferInfo.presentationTimeUs)
                        if (renderTimeNs > System.nanoTime()) {
                            activeCodec.releaseOutputBuffer(outputIndex, renderTimeNs)
                        } else {
                            activeCodec.releaseOutputBuffer(outputIndex, true)
                        }
                    } else {
                        activeCodec.releaseOutputBuffer(outputIndex, false)
                    }
                }
                outputIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                    Log.i(TAG, "輸出格式改變：${activeCodec.outputFormat}")
                }
                else -> return
            }
        }
    }

    fun release() {
        val activeCodec = codec ?: return
        codec = null
        configuredWidth = 0
        configuredHeight = 0
        try {
            activeCodec.stop()
        } catch (e: IllegalStateException) {
            Log.w(TAG, "停止 codec 時發生錯誤", e)
        }
        activeCodec.release()
    }

    private fun withStartCode(nal: ByteArray): ByteArray {
        val result = ByteArray(nal.size + 4)
        result[3] = 1
        System.arraycopy(nal, 0, result, 4, nal.size)
        return result
    }

    private companion object {
        const val TAG = "H264Decoder"
        const val INPUT_TIMEOUT_US = 10_000L
    }
}
