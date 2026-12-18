package com.example.iphonecasttv

/**
 * 影音共用播放時鐘。
 *
 * iOS 端影格與 AAC 封包都帶 ReplayKit presentation timestamp（微秒）。
 * 第一個封包建立「PTS -> 電視單調時鐘」的對應關係並預留緩衝時間，
 * 之後畫面以 releaseOutputBuffer 的 render timestamp 排程，
 * 聲音則在第一次寫入 AudioTrack 前等到對應時間，藉此基本對齊影音。
 */
class PlaybackClock {
    @Volatile
    private var basePtsUs: Long = UNSET

    @Volatile
    private var baseRenderTimeNs: Long = 0L

    @Synchronized
    fun renderTimeNs(ptsUs: Long): Long {
        if (basePtsUs == UNSET || kotlin.math.abs(ptsUs - basePtsUs) > RESET_THRESHOLD_US) {
            basePtsUs = ptsUs
            baseRenderTimeNs = System.nanoTime() + BUFFER_NS
        }
        return baseRenderTimeNs + (ptsUs - basePtsUs) * 1_000L
    }

    fun delayMsUntil(ptsUs: Long): Long {
        val delayNs = renderTimeNs(ptsUs) - System.nanoTime()
        return if (delayNs <= 0) 0 else delayNs / 1_000_000L
    }

    @Synchronized
    fun reset() {
        basePtsUs = UNSET
        baseRenderTimeNs = 0L
    }

    private companion object {
        const val UNSET = Long.MIN_VALUE
        const val BUFFER_NS = 350_000_000L
        const val RESET_THRESHOLD_US = 5_000_000L
    }
}
