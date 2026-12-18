package com.example.iphonecasttv

import java.io.EOFException
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * ICTV 串流協定（與 iOS 端 CastConfig.swift 必須一致，詳見 docs/PROTOCOL.md）。
 *
 * 每個封包 = 32 bytes header（big-endian）+ payload：
 *   magic      UInt32  0x49435456 ("ICTV")
 *   version    UInt8   2（接收端同時接受 v1 畫面封包）
 *   type       UInt8   1 = video config, 2 = video, 3 = audio config, 4 = audio
 *   flags      UInt16  bit0 = keyframe, bit1 = has SPS/PPS
 *   payloadLen UInt32
 *   timestamp  UInt64  微秒
 *   width      UInt32  video: 畫面寬；audio: sample rate
 *   height     UInt32  video: 畫面高；audio: channel count
 *   sequence   UInt32
 */
object Protocol {
    const val MAGIC: Int = 0x49435456
    const val VERSION: Int = 2
    const val MIN_SUPPORTED_VERSION: Int = 1
    const val HEADER_SIZE: Int = 32
    const val MAX_PAYLOAD_SIZE: Int = 8 * 1024 * 1024
    const val TCP_PORT: Int = 8765

    const val TYPE_CONFIG: Int = 1
    const val TYPE_VIDEO: Int = 2
    const val TYPE_AUDIO_CONFIG: Int = 3
    const val TYPE_AUDIO: Int = 4

    const val BONJOUR_SERVICE_TYPE: String = "_iphonecast._tcp"
    const val AUDIO_SAMPLE_RATE: Int = 48000
    const val AUDIO_CHANNEL_COUNT: Int = 2
    const val AUDIO_BIT_RATE: Int = 128000

    const val FLAG_KEYFRAME: Int = 1 shl 0
    const val FLAG_HAS_PARAMETER_SETS: Int = 1 shl 1

    class Packet(
        val type: Int,
        val flags: Int,
        val timestampUs: Long,
        val width: Int,
        val height: Int,
        val sequence: Long,
        val payload: ByteArray
    ) {
        val isKeyframe: Boolean get() = flags and FLAG_KEYFRAME != 0
    }

    class Config(
        val sps: ByteArray,
        val pps: ByteArray
    )

    class AudioConfig(
        val sampleRate: Int,
        val channelCount: Int,
        val bitRate: Int,
        val audioSpecificConfig: ByteArray
    )

    /**
     * 從 TCP 串流讀取一個完整封包，處理 TCP 分段與部分讀取。
     * 連線正常結束時回傳 null；協定錯誤時丟出例外。
     */
    fun readPacket(input: InputStream): Packet? {
        val header = ByteArray(HEADER_SIZE)
        val headerBytesRead = readFully(input, header)
        if (headerBytesRead == 0) return null
        if (headerBytesRead < HEADER_SIZE) {
            throw EOFException("封包 header 不完整：$headerBytesRead/$HEADER_SIZE")
        }

        val buffer = ByteBuffer.wrap(header).order(ByteOrder.BIG_ENDIAN)
        val magic = buffer.int
        if (magic != MAGIC) {
            throw IllegalStateException("magic 不符：0x${magic.toString(16)}")
        }
        val version = buffer.get().toInt() and 0xFF
        if (version < MIN_SUPPORTED_VERSION || version > VERSION) {
            throw IllegalStateException("不支援的協定版本：$version")
        }
        val type = buffer.get().toInt() and 0xFF
        val flags = buffer.short.toInt() and 0xFFFF
        val payloadLength = buffer.int
        if (payloadLength < 0 || payloadLength > MAX_PAYLOAD_SIZE) {
            throw IllegalStateException("payload 長度不合理：$payloadLength")
        }
        val timestampUs = buffer.long
        val width = buffer.int
        val height = buffer.int
        val sequence = buffer.int.toLong() and 0xFFFFFFFFL

        val payload = ByteArray(payloadLength)
        val payloadBytesRead = readFully(input, payload)
        if (payloadBytesRead < payloadLength) {
            throw EOFException("封包 payload 不完整：$payloadBytesRead/$payloadLength")
        }

        return Packet(type, flags, timestampUs, width, height, sequence, payload)
    }

    /** Config payload：spsLen UInt16 + ppsLen UInt16 + SPS + PPS（raw NAL）。 */
    fun parseConfig(payload: ByteArray): Config {
        require(payload.size >= 4) { "config payload 太短" }
        val buffer = ByteBuffer.wrap(payload).order(ByteOrder.BIG_ENDIAN)
        val spsLength = buffer.short.toInt() and 0xFFFF
        val ppsLength = buffer.short.toInt() and 0xFFFF
        require(4 + spsLength + ppsLength <= payload.size) { "config payload 長度不符" }
        val sps = ByteArray(spsLength)
        buffer.get(sps)
        val pps = ByteArray(ppsLength)
        buffer.get(pps)
        return Config(sps, pps)
    }

    /**
     * Audio config payload：
     * sampleRate UInt32 + channelCount UInt16 + bitRate UInt32 +
     * audioSpecificConfigLen UInt16 + AudioSpecificConfig bytes。
     */
    fun parseAudioConfig(payload: ByteArray): AudioConfig {
        require(payload.size >= 12) { "audio config payload 太短" }
        val buffer = ByteBuffer.wrap(payload).order(ByteOrder.BIG_ENDIAN)
        val sampleRate = buffer.int
        val channelCount = buffer.short.toInt() and 0xFFFF
        val bitRate = buffer.int
        val configLength = buffer.short.toInt() and 0xFFFF
        require(sampleRate in 8000..192000) { "audio sample rate 不合理：$sampleRate" }
        require(channelCount in 1..2) { "audio channel count 不合理：$channelCount" }
        require(12 + configLength <= payload.size) { "audio config payload 長度不符" }
        val audioSpecificConfig = ByteArray(configLength)
        buffer.get(audioSpecificConfig)
        return AudioConfig(sampleRate, channelCount, bitRate, audioSpecificConfig)
    }

    private fun readFully(input: InputStream, target: ByteArray): Int {
        var offset = 0
        while (offset < target.size) {
            val read = input.read(target, offset, target.size - offset)
            if (read < 0) break
            offset += read
        }
        return offset
    }
}
