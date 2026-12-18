package com.example.iphonecasttv

import android.app.Activity
import android.graphics.Color
import android.os.Bundle
import android.view.Gravity
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.TextView
import java.net.Inet4Address
import java.net.NetworkInterface

class MainActivity : Activity(), SurfaceHolder.Callback {
    private lateinit var surfaceView: SurfaceView
    private lateinit var statusText: TextView
    private var receiver: StreamReceiver? = null
    private var advertiser: ServiceAdvertiser? = null
    private var discoveryStatus: String = "自動搜尋啟用中…"

    @Volatile
    private var currentSurface: Surface? = null
    private var videoWidth = 0
    private var videoHeight = 0

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        hideSystemUi()

        val root = FrameLayout(this).apply {
            setBackgroundColor(Color.BLACK)
        }
        surfaceView = SurfaceView(this)
        surfaceView.holder.addCallback(this)
        root.addView(
            surfaceView,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
                Gravity.CENTER
            )
        )

        statusText = TextView(this).apply {
            setTextColor(Color.WHITE)
            textSize = 28f
            gravity = Gravity.CENTER
            setPadding(48, 48, 48, 48)
            setBackgroundColor(0x66000000)
            text = waitingMessage("等待 iPhone 連線…")
        }
        root.addView(
            statusText,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.WRAP_CONTENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.CENTER
            )
        )
        setContentView(root)

        receiver = StreamReceiver(
            surfaceProvider = { currentSurface },
            onStatusChanged = { status ->
                runOnUiThread {
                    statusText.text = waitingMessage(status)
                    statusText.visibility =
                        if (status == "投放中") View.GONE else View.VISIBLE
                }
            },
            onVideoSizeChanged = { width, height ->
                runOnUiThread {
                    videoWidth = width
                    videoHeight = height
                    adjustSurfaceSize()
                }
            }
        )
        receiver?.start()

        advertiser = ServiceAdvertiser(this).apply {
            onStatusChanged = { status ->
                runOnUiThread {
                    discoveryStatus = status
                    if (statusText.visibility == View.VISIBLE) {
                        statusText.text = waitingMessage("等待 iPhone 連線…")
                    }
                }
            }
            start()
        }
    }

    override fun onDestroy() {
        advertiser?.stop()
        advertiser = null
        receiver?.stop()
        receiver = null
        super.onDestroy()
    }

    override fun surfaceCreated(holder: SurfaceHolder) {
        currentSurface = holder.surface
        adjustSurfaceSize()
    }

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
        currentSurface = holder.surface
    }

    override fun surfaceDestroyed(holder: SurfaceHolder) {
        currentSurface = null
    }

    /** 依影片比例調整 SurfaceView 大小，避免畫面被拉伸。 */
    private fun adjustSurfaceSize() {
        if (videoWidth <= 0 || videoHeight <= 0) return
        val rootWidth = (surfaceView.parent as? View)?.width ?: return
        val rootHeight = (surfaceView.parent as? View)?.height ?: return
        if (rootWidth <= 0 || rootHeight <= 0) return

        val videoAspect = videoWidth.toFloat() / videoHeight.toFloat()
        val rootAspect = rootWidth.toFloat() / rootHeight.toFloat()
        val params = surfaceView.layoutParams as FrameLayout.LayoutParams
        if (videoAspect > rootAspect) {
            params.width = rootWidth
            params.height = (rootWidth / videoAspect).toInt()
        } else {
            params.height = rootHeight
            params.width = (rootHeight * videoAspect).toInt()
        }
        params.gravity = Gravity.CENTER
        surfaceView.layoutParams = params
    }

    private fun waitingMessage(status: String): String {
        val ip = localIPv4Address() ?: "找不到區網 IP，請確認電視已連上 Wi-Fi"
        return """
            iPhone 投放接收

            電視 IP：$ip
            連接埠：${Protocol.TCP_PORT}

            $status

            $discoveryStatus

            在 iPhone 開啟 iPhoneCast，點廣播按鈕後
            選擇自動搜尋即可開始投放（畫面 + 聲音）。
            若找不到電視，可在設定畫面改用手動 IP。
        """.trimIndent()
    }

    private fun localIPv4Address(): String? {
        return try {
            val interfaces = NetworkInterface.getNetworkInterfaces() ?: return null
            var fallback: String? = null
            for (networkInterface in interfaces) {
                if (!networkInterface.isUp || networkInterface.isLoopback) continue
                for (address in networkInterface.inetAddresses) {
                    if (address is Inet4Address && !address.isLoopbackAddress) {
                        val host = address.hostAddress ?: continue
                        if (address.isSiteLocalAddress) return host
                        if (fallback == null) fallback = host
                    }
                }
            }
            fallback
        } catch (_: Exception) {
            null
        }
    }

    private fun hideSystemUi() {
        @Suppress("DEPRECATION")
        window.decorView.systemUiVisibility =
            View.SYSTEM_UI_FLAG_FULLSCREEN or
                View.SYSTEM_UI_FLAG_HIDE_NAVIGATION or
                View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY or
                View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or
                View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION or
                View.SYSTEM_UI_FLAG_LAYOUT_STABLE
    }
}
