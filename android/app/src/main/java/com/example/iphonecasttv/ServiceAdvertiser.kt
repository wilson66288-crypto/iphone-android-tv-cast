package com.example.iphonecasttv

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.util.Log

/**
 * 以 Android NSD（mDNS/DNS-SD）廣播接收端服務，
 * 讓 iPhone Broadcast Extension 能自動搜尋電視，不需要手動輸入 IP。
 *
 * 生命週期跟著 MainActivity：App 在前景等待投放時廣播，
 * App 銷毀時取消註冊並釋放 MulticastLock。
 */
class ServiceAdvertiser(context: Context) {
    private val appContext = context.applicationContext
    private val nsdManager =
        appContext.getSystemService(Context.NSD_SERVICE) as? NsdManager
    private var registrationListener: NsdManager.RegistrationListener? = null
    private var multicastLock: WifiManager.MulticastLock? = null

    @Volatile
    var registeredServiceName: String? = null
        private set

    var onStatusChanged: ((String) -> Unit)? = null

    fun start() {
        val manager = nsdManager
        if (manager == null) {
            onStatusChanged?.invoke("此電視不支援自動搜尋，請改用手動 IP")
            return
        }
        if (registrationListener != null) return

        acquireMulticastLock()

        val serviceInfo = NsdServiceInfo().apply {
            serviceName = "iPhoneCastTV-${Build.MODEL ?: "AndroidTV"}"
                .replace(Regex("[^A-Za-z0-9\\- ]"), "")
                .take(48)
                .ifBlank { "iPhoneCastTV" }
            serviceType = Protocol.BONJOUR_SERVICE_TYPE
            port = Protocol.TCP_PORT
            setAttribute("protocol", Protocol.VERSION.toString())
            setAttribute("audio", "aac")
        }

        val listener = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(info: NsdServiceInfo) {
                registeredServiceName = info.serviceName
                Log.i(TAG, "NSD 已註冊：${info.serviceName} ${info.serviceType}:${info.port}")
                onStatusChanged?.invoke("自動搜尋已啟用：${info.serviceName}")
            }

            override fun onRegistrationFailed(info: NsdServiceInfo, errorCode: Int) {
                Log.e(TAG, "NSD 註冊失敗：$errorCode")
                registrationListener = null
                releaseMulticastLock()
                onStatusChanged?.invoke("自動搜尋啟用失敗，請改用手動 IP")
            }

            override fun onServiceUnregistered(info: NsdServiceInfo) {
                registeredServiceName = null
                Log.i(TAG, "NSD 已取消註冊：${info.serviceName}")
            }

            override fun onUnregistrationFailed(info: NsdServiceInfo, errorCode: Int) {
                Log.w(TAG, "NSD 取消註冊失敗：$errorCode")
            }
        }
        registrationListener = listener
        try {
            manager.registerService(serviceInfo, NsdManager.PROTOCOL_DNS_SD, listener)
        } catch (e: Exception) {
            Log.e(TAG, "NSD 註冊例外", e)
            registrationListener = null
            releaseMulticastLock()
            onStatusChanged?.invoke("自動搜尋啟用失敗，請改用手動 IP")
        }
    }

    fun stop() {
        val listener = registrationListener
        registrationListener = null
        registeredServiceName = null
        if (listener != null) {
            try {
                nsdManager?.unregisterService(listener)
            } catch (e: Exception) {
                Log.w(TAG, "NSD 取消註冊例外", e)
            }
        }
        releaseMulticastLock()
    }

    private fun acquireMulticastLock() {
        try {
            val wifiManager =
                appContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            val lock = wifiManager?.createMulticastLock("iphonecast-mdns")
            lock?.setReferenceCounted(false)
            if (lock != null && !lock.isHeld) {
                lock.acquire()
                multicastLock = lock
            }
        } catch (e: Exception) {
            // 部分電視不需要或不允許 MulticastLock；NSD 系統服務仍可能運作。
            Log.w(TAG, "無法取得 MulticastLock，繼續嘗試 NSD", e)
        }
    }

    private fun releaseMulticastLock() {
        try {
            if (multicastLock?.isHeld == true) {
                multicastLock?.release()
            }
        } catch (_: Exception) {
        }
        multicastLock = null
    }

    private companion object {
        const val TAG = "ServiceAdvertiser"
    }
}
