# ICTV 串流協定

iPhone（傳送端）以 TCP 連到 Android TV（接收端）的 `8765` 連接埠，
之後連續傳送畫面與聲音封包。TCP 是位元組串流，接收端必須依 header
的長度欄位完整讀取每個封包，不能假設一次 `read()` 就是一個封包。

## 裝置探索

- Android TV 接收端以 Android NSD（mDNS/DNS-SD）廣播服務
  `_iphonecast._tcp`，連接埠 `8765`，TXT 記錄包含協定版本與 `audio=aac`。
- iPhone Broadcast Extension 以 Bonjour（`NWBrowser`）搜尋同一服務，
  找到後直接用 service endpoint 連線，不需要知道電視 IP。
- 手動 IP 備援：Broadcast Setup UI Extension 在開始廣播前讓使用者輸入
  電視 IP，透過 ReplayKit `setupInfo` 傳給 Upload Extension。
- 全程不使用 App Group，避免 Sideloadly 免費 Apple ID 重簽時
  entitlement 被移除而失效。

## 封包格式（v2）

每個封包 = 32 bytes header（big-endian）+ payload。

| 欄位 | 型別 | 說明 |
| --- | --- | --- |
| magic | UInt32 | 固定 `0x49435456`（ASCII `ICTV`） |
| version | UInt8 | 目前傳送端固定 `2`；接收端接受 `1`–`2` |
| type | UInt8 | `1` = video config，`2` = video，`3` = audio config，`4` = audio |
| flags | UInt16 | bit0 = keyframe，bit1 = payload 含 SPS/PPS |
| payloadLen | UInt32 | payload 長度，上限 8 MiB |
| timestamp | UInt64 | 微秒，ReplayKit presentation timestamp（影音共用時間軸） |
| width | UInt32 | video：編碼畫面寬；audio：sample rate |
| height | UInt32 | video：編碼畫面高；audio：channel count |
| sequence | UInt32 | 遞增序號，溢位後回到 0 |

### 版本相容性

- v1 只有 type 1/2（畫面）；v2 新增 type 3/4（AAC 聲音），header 佈局不變。
- 新版 Android 接收端接受 v1 與 v2；收到 v1 時只有畫面、沒有聲音。
- 舊版接收端會因版本不符拒絕 v2 連線，升級時請 iPhone 與電視兩端一起更新。

## Video config 封包（type = 1）

Payload：

| 欄位 | 型別 | 說明 |
| --- | --- | --- |
| spsLen | UInt16 | SPS 長度 |
| ppsLen | UInt16 | PPS 長度 |
| SPS | bytes | raw NAL，不含 start code |
| PPS | bytes | raw NAL，不含 start code |

傳送時機：TCP 連線建立後、第一個關鍵幀之前；編碼尺寸改變時也會重送。
接收端以 SPS/PPS（加 Annex B start code 作為 MediaCodec `csd-0`/`csd-1`）
設定解碼器。

## Video 封包（type = 2）

Payload 是一個 H.264 access unit，Annex B 格式。關鍵幀前面另外附上
SPS/PPS NAL，方便丟幀後重新同步。

編碼參數（iOS VideoToolbox）：H.264 Main Profile、即時模式、
不允許 frame reordering、最高 60 fps、平均 12 Mbps、長邊最高 1920、
每 2 秒一個關鍵幀；丟幀、重新連線、尺寸改變時強制關鍵幀。

## Audio config 封包（type = 3）

Payload：

| 欄位 | 型別 | 說明 |
| --- | --- | --- |
| sampleRate | UInt32 | 目前固定 `48000` |
| channelCount | UInt16 | 目前固定 `2` |
| bitRate | UInt32 | 目前固定 `128000` |
| audioSpecificConfigLen | UInt16 | AudioSpecificConfig 長度 |
| audioSpecificConfig | bytes | AAC-LC 48 kHz 立體聲為 `11 90` |

傳送時機：連線後第一包音訊之前；音訊格式改變或廣播恢復時重送。
接收端以此設定 AAC MediaCodec（`csd-0` = AudioSpecificConfig）與 AudioTrack。
格式改變時接收端會重建解碼器與 AudioTrack。

## Audio 封包（type = 4）

Payload 是一個 raw AAC-LC frame（不含 ADTS header），
48 kHz、立體聲、約 128 kbps，每包約 1024 samples（21.3 ms）。
來源是 ReplayKit `.audioApp`（App 聲音）；麥克風 `.audioMic` 不傳送。

## 影音同步

- 影格與 AAC 封包都帶 ReplayKit presentation timestamp（微秒），共用時間軸。
- 接收端以第一個封包建立播放時鐘並預留約 350 ms 緩衝：
  畫面用 `releaseOutputBuffer` 的 render timestamp 排程顯示，
  聲音在第一次寫入 AudioTrack 前等到對應時間，之後由 AudioTrack
  緩衝形成播放節奏。
- 太舊的音訊封包（落後約 700 ms 以上）直接丟棄，避免影音越差越多；
  時間軸跳動超過 5 秒時重置播放時鐘。

## 背壓與丟幀

- 傳送端使用優先佇列：config、audio config、AAC 音訊、關鍵幀優先於
  一般影格。佇列超過 2 MiB 時丟棄非關鍵影格並強制下一幀為關鍵幀；
  聲音封包小且可獨立解碼，正常情況下不丟棄。
- 接收端拿不到 MediaCodec input buffer 時丟棄該影格；
  若丟棄的是參考幀，之後只接受關鍵幀，直到重新同步。
- 音訊佇列有界（64 包），滿時丟棄最舊封包，優先保持低延遲。

## 安全

協定沒有加密與配對驗證，只適合可信家庭區網。
不要把 `8765` 連接埠透過路由器 port forwarding 暴露到網際網路。
