package com.example.iphonecasttv

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.media.MediaCodec
import android.media.MediaFormat
import android.util.Log
import java.nio.ByteBuffer
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.TimeUnit

/**
 * AAC-LC 解碼與播放。
 *
 * 所有 MediaCodec / AudioTrack 操作都在專用音訊執行緒執行；
 * 接收執行緒只把封包放進有界佇列，避免聲音解碼阻塞畫面接收。
 * 佇列滿時丟棄最舊音訊封包，優先保持低延遲。
 */
class AacDecoder(private val clock: PlaybackClock) {
    private sealed class Item {
        class Configure(val config: Protocol.AudioConfig) : Item()
        class Data(val payload: ByteArray, val timestampUs: Long) : Item()
        object Clear : Item()
    }

    private val queue = ArrayBlockingQueue<Item>(MAX_QUEUED_ITEMS)
    @Volatile
    private var running = false
    private var thread: Thread? = null

    // 以下狀態只在音訊執行緒存取。
    private var codec: MediaCodec? = null
    private var audioTrack: AudioTrack? = null
    private var configuredSampleRate = 0
    private var configuredChannelCount = 0
    private var hasWrittenAudio = false
    private val bufferInfo = MediaCodec.BufferInfo()

    fun start() {
        if (running) return
        running = true
        thread = Thread({ runLoop() }, "aac-decoder").apply {
            isDaemon = true
            start()
        }
    }

    fun configure(config: Protocol.AudioConfig) {
        start()
        offerDroppingOldest(Item.Configure(config))
    }

    fun enqueue(payload: ByteArray, timestampUs: Long) {
        start()
        // 太舊的聲音直接丟棄，避免影音越差越多。
        if (clock.delayMsUntil(timestampUs) == 0L &&
            System.nanoTime() - clock.renderTimeNs(timestampUs) > MAX_AUDIO_LATE_NS
        ) {
            return
        }
        offerDroppingOldest(Item.Data(payload, timestampUs))
    }

    fun clear() {
        queue.clear()
        offerDroppingOldest(Item.Clear)
    }

    fun stop() {
        running = false
        queue.clear()
        thread?.interrupt()
        thread = null
    }

    private fun offerDroppingOldest(item: Item) {
        while (!queue.offer(item)) {
            queue.poll() ?: break
        }
    }

    private fun runLoop() {
        while (running) {
            val item = try {
                queue.poll(200, TimeUnit.MILLISECONDS)
            } catch (_: InterruptedException) {
                break
            } ?: continue

            try {
                when (item) {
                    is Item.Configure -> configureLocked(item.config)
                    is Item.Data -> decodeLocked(item.payload, item.timestampUs)
                    Item.Clear -> releaseLocked()
                }
            } catch (e: Exception) {
                Log.e(TAG, "AAC 處理失敗，等待下一個 audio config", e)
                releaseLocked()
            }
        }
        releaseLocked()
    }

    private fun configureLocked(config: Protocol.AudioConfig) {
        if (codec != null &&
            config.sampleRate == configuredSampleRate &&
            config.channelCount == configuredChannelCount
        ) {
            return
        }
        releaseLocked()

        val format = MediaFormat.createAudioFormat(
            MediaFormat.MIMETYPE_AUDIO_AAC,
            config.sampleRate,
            config.channelCount
        )
        format.setInteger(MediaFormat.KEY_BIT_RATE, config.bitRate)
        format.setInteger(MediaFormat.KEY_AAC_PROFILE, AAC_PROFILE_LC)
        format.setByteBuffer("csd-0", ByteBuffer.wrap(config.audioSpecificConfig))
        format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 64 * 1024)

        val newCodec = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
        newCodec.configure(format, null, null, 0)
        newCodec.start()
        codec = newCodec
        configuredSampleRate = config.sampleRate
        configuredChannelCount = config.channelCount
        hasWrittenAudio = false
        createAudioTrack(config.sampleRate, config.channelCount)
        Log.i(TAG, "AAC 解碼器已設定：${config.sampleRate} Hz, ${config.channelCount} ch")
    }

    private fun createAudioTrack(sampleRate: Int, channelCount: Int) {
        audioTrack?.release()
        val channelMask = if (channelCount == 1) {
            AudioFormat.CHANNEL_OUT_MONO
        } else {
            AudioFormat.CHANNEL_OUT_STEREO
        }
        val minBufferSize = AudioTrack.getMinBufferSize(
            sampleRate,
            channelMask,
            AudioFormat.ENCODING_PCM_16BIT
        )
        val bufferSize = maxOf(minBufferSize * 4, 64 * 1024)
        audioTrack = AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                    .build()
            )
            .setAudioFormat(
                AudioFormat.Builder()
                    .setSampleRate(sampleRate)
                    .setChannelMask(channelMask)
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .build()
            )
            .setBufferSizeInBytes(bufferSize)
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build()
        audioTrack?.play()
    }

    private fun decodeLocked(payload: ByteArray, timestampUs: Long) {
        val activeCodec = codec ?: return
        val inputIndex = activeCodec.dequeueInputBuffer(INPUT_TIMEOUT_US)
        if (inputIndex < 0) {
            drainOutputLocked(activeCodec)
            return
        }
        val inputBuffer = activeCodec.getInputBuffer(inputIndex)
        if (inputBuffer == null || payload.size > inputBuffer.capacity()) {
            activeCodec.queueInputBuffer(inputIndex, 0, 0, timestampUs, 0)
            return
        }
        inputBuffer.clear()
        inputBuffer.put(payload)
        activeCodec.queueInputBuffer(inputIndex, 0, payload.size, timestampUs, 0)
        drainOutputLocked(activeCodec)
    }

    private fun drainOutputLocked(activeCodec: MediaCodec) {
        while (true) {
            val outputIndex = activeCodec.dequeueOutputBuffer(bufferInfo, 0)
            when {
                outputIndex >= 0 -> {
                    val outputBuffer = activeCodec.getOutputBuffer(outputIndex)
                    if (outputBuffer != null && bufferInfo.size > 0) {
                        outputBuffer.position(bufferInfo.offset)
                        outputBuffer.limit(bufferInfo.offset + bufferInfo.size)
                        writePcmLocked(outputBuffer, bufferInfo.presentationTimeUs)
                    }
                    activeCodec.releaseOutputBuffer(outputIndex, false)
                }
                outputIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                    val format = activeCodec.outputFormat
                    val sampleRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                    val channelCount = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                    Log.i(TAG, "AAC 輸出格式改變：$sampleRate Hz, $channelCount ch")
                    if (sampleRate != configuredSampleRate ||
                        channelCount != configuredChannelCount
                    ) {
                        configuredSampleRate = sampleRate
                        configuredChannelCount = channelCount
                        createAudioTrack(sampleRate, channelCount)
                        hasWrittenAudio = false
                    }
                }
                else -> return
            }
        }
    }

    private fun writePcmLocked(pcm: ByteBuffer, timestampUs: Long) {
        val track = audioTrack ?: return
        if (!hasWrittenAudio) {
            val delayMs = clock.delayMsUntil(timestampUs).coerceAtMost(1_000L)
            if (delayMs > 0) {
                try {
                    Thread.sleep(delayMs)
                } catch (_: InterruptedException) {
                    Thread.currentThread().interrupt()
                    return
                }
            }
            hasWrittenAudio = true
        }
        // AudioTrack.write 在 MODE_STREAM 下會依緩衝狀況阻塞，
        // 形成自然的播放節奏；佇列上限避免延遲無限累積。
        track.write(pcm, pcm.remaining(), AudioTrack.WRITE_BLOCKING)
    }

    private fun releaseLocked() {
        try {
            audioTrack?.pause()
            audioTrack?.flush()
        } catch (_: Exception) {
        }
        audioTrack?.release()
        audioTrack = null

        val activeCodec = codec
        codec = null
        configuredSampleRate = 0
        configuredChannelCount = 0
        hasWrittenAudio = false
        if (activeCodec != null) {
            try {
                activeCodec.stop()
            } catch (_: Exception) {
            }
            activeCodec.release()
        }
    }

    private companion object {
        const val TAG = "AacDecoder"
        const val INPUT_TIMEOUT_US = 10_000L
        const val MAX_QUEUED_ITEMS = 64
        const val MAX_AUDIO_LATE_NS = 700_000_000L
        const val AAC_PROFILE_LC = 2
    }
}
