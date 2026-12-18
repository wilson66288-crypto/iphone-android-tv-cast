# iPhone 畫面 + 聲音投放到 Android TV / Google TV（不用 Mac）

把 iPhone 的**整個畫面與 App 聲音**鏡像投放到 Android TV / Google TV。
不使用任何第三方 SDK，只用 Apple 與 Android 系統框架；麥克風不傳送。

> 目前狀態：原始碼已完成並通過協定測試與靜態檢查，但撰寫環境沒有
> Xcode / Android SDK，**尚未實際編譯與實機驗證**。
> 第一次跑 GitHub Actions 時若編譯失敗，請把 Actions 的錯誤訊息貼回來修正。

## 不用 Mac 的原理

```
GitHub Actions（雲端 macOS）        Windows 電腦                 iPhone
┌────────────────────────┐  下載 IPA  ┌──────────────┐  Sideloadly  ┌────────┐
│ XcodeGen + xcodebuild  │ ─────────▶ │ Sideloadly   │ ───────────▶ │ 傳送端  │
│ 編譯未簽名 .ipa         │            │ 免費 Apple ID │   簽名安裝    │ App    │
└────────────────────────┘            └──────────────┘              └────────┘
GitHub Actions（雲端 Ubuntu）                                        │ Wi-Fi
┌────────────────────────┐  下載 APK  ┌──────────────┐  adb 安裝    ▼
│ Gradle 編譯 debug APK   │ ─────────▶ │ adb          │ ─────▶ Android TV 接收端
└────────────────────────┘            └──────────────┘        （畫面 + 聲音）
```

- iOS 傳送端：`ios/`（主 App + Broadcast Upload Extension + Broadcast Setup UI Extension）
- Android TV 接收端：`android/`（Kotlin，Gradle 專案）
- 雲端編譯：`.github/workflows/build.yml`
- 串流協定：`docs/PROTOCOL.md`
- 協定測試：`tools/test_protocol.py`

電視自動搜尋：接收端以 mDNS 廣播 `_iphonecast._tcp`，iPhone 擴充功能
自動找到電視，不需要輸入 IP，也**不使用 App Group**
（Sideloadly 免費簽名可能移除 App Group entitlement）。
找不到時可在開始投放的設定畫面改用手動 IP。

畫面規格：H.264、最高 60 fps、平均 12 Mbps（上限約 16 Mbps）、長邊最高 1920（1080p 等級；直向約 886×1920，橫向約 1920×886）。
聲音規格：AAC-LC、48 kHz、立體聲、約 128 kbps（App 聲音，不含麥克風）。

## 第一步：把專案上傳到 GitHub

你不需要先授權任何 GitHub App，自己建立 repo 上傳即可：

1. 登入 GitHub，右上角 `+` → **New repository**。
2. Repository name 隨意（例如 `iphone-android-tv-cast`）。
   - **Private**：程式碼只有你看得到；Actions 免費額度較少，
     但本專案偶爾編譯一次通常足夠。
   - **Public**：Actions 免費額度較多，但程式碼公開；
     本專案不含密碼或個人資料，公開也安全。
     **不要**把 Apple ID 密碼或任何憑證放進 repo。
3. 建立後，在 repo 頁面點 **uploading an existing file**，
   把本專案解壓縮後的所有檔案與資料夾拖進去上傳並 Commit。
   注意：`.github/workflows/build.yml` 是隱藏資料夾，
   上傳時要確認它有一起上傳（在檔案總管開啟「顯示隱藏項目」，
   或直接把整個資料夾拖進 GitHub 上傳區）。
4. 上傳完成後，repo 根目錄應該看得到 `ios/`、`android/`、`.github/`、
   `README.md` 等項目。

## 第二步：在 GitHub Actions 編譯 IPA 與 APK

1. 打開 repo 的 **Actions** 分頁；若出現提示，點
   **I understand my workflows, enable them** 啟用。
2. 左邊選擇 **Build iPhoneCast (IPA + APK)**，
   右邊點 **Run workflow** → **Run workflow**。
   （之後每次 push 到 `main`/`master` 也會自動編譯。）
3. 等兩個 job 都變成綠色勾勾（macOS job 通常需要數分鐘）。
4. 點進該次執行紀錄，捲到最下方 **Artifacts**，下載：
   - `iPhoneCast-unsigned-ipa`（解壓後得到 `iPhoneCast-unsigned.ipa`）
   - `iPhoneCastTV-debug-apk`（解壓後得到 `app-debug.apk`）
5. 若 job 失敗，點進失敗的 job 看紅色錯誤訊息，
   把錯誤貼回來給我修正；不要把 Apple ID 密碼貼到任何地方。

GitHub Actions 只負責編譯，**不需要**你的 Apple ID 或密碼；
簽名在你自己的 Windows 電腦上由 Sideloadly 完成。

## 第三步：用 Sideloadly 把 IPA 安裝到 iPhone（Windows）

1. Windows 安裝 Sideloadly（https://sideloadly.io），
   並依其說明安裝 Apple 官方版 iTunes 與 iCloud
   （Sideloadly 需要它們的驅動；Microsoft Store 版可能不相容）。
2. iPhone 用傳輸線連接 Windows 電腦，解鎖 iPhone，
   若跳出「信任這台電腦」請點信任。
3. 開啟 Sideloadly，確認上方選到你的 iPhone，
   把 `iPhoneCast-unsigned.ipa` 拖進 Sideloadly。
4. 輸入你的 Apple ID（免費帳號即可），按 **Start**。
   若要求輸入密碼或雙重驗證碼，只在 Sideloadly 視窗內輸入，
   不要把密碼給任何人或放進 GitHub。
5. 安裝完成後，iPhone 若要求信任開發者：
   設定 → 一般 → VPN 與裝置管理 → 信任你的 Apple ID。
6. iOS 16 以上若提示需要開發者模式：
   設定 → 隱私權與安全性 → 開發者模式 → 開啟並重新啟動 iPhone。
7. 免費 Apple ID 簽名約 **7 天到期**，到期後 App 打不開，
   用 Sideloadly 重新安裝同一支 IPA 即可（不用重新編譯）。
   免費帳號同時能簽名的 App 數量有限（約 3 個），
   本專案含主 App 與兩個擴充功能，可能占用較多名額。

若 Sideloadly 提示 Bundle ID 已被使用，在 Sideloadly 的進階選項
勾選更換 Bundle ID（Change bundle ID）再安裝；
擴充功能的 Bundle ID 必須維持在主 App Bundle ID 之下。

## 第四步：把 APK 安裝到 Android TV（Windows + adb）

1. 電視開啟開發人員選項：設定 → 系統 → 關於 → 連按「版本」數次；
   再到開發人員選項開啟「USB 偵錯」或「網路偵錯」。
2. Windows 安裝 Android Platform Tools（adb），在命令提示字元執行：
   ```bat
   adb connect <電視IP>:5555
   adb install -r app-debug.apk
   ```
   部分電視需先在電視畫面上確認配對/允許偵錯。
   電視 IP 可在電視設定 → 網路與網際網路查看。
3. 在電視上開啟「iPhone 投放接收」，畫面會顯示電視 IP、
   自動搜尋狀態與等待連線訊息。

## 第五步：開始投放（畫面 + 聲音）

1. iPhone 與電視連到**同一個 Wi-Fi**。
2. 電視開啟「iPhone 投放接收」，保持在前景。
3. iPhone 開啟 iPhoneCast App，確認顯示已找到電視
   （第一次會跳出「區域網路」權限詢問，請允許）。
4. 點廣播按鈕，選擇「iPhoneCast」。
5. 出現設定畫面：保持「自動搜尋」按「開始投放」；
   若找不到電視，切換到「手動 IP」輸入電視畫面上的 IP 再開始。
6. 電視應在數秒內顯示 iPhone 畫面並播放 App 聲音。
   旋轉 iPhone 時畫面會自動調整比例。
7. 停止：下拉控制中心，點紅色廣播圖示 → 停止；
   或回到 App 點廣播按鈕停止。

## 已知限制

- 延遲約數百毫秒，適合看照片、簡報、影片，不適合玩需要即時反應的遊戲。
- 受保護內容（部分串流影音 App 的 DRM 影片）在投放時可能黑畫面或無聲，
  這是 iOS 系統限制。
- Broadcast Extension 記憶體上限很低，1080p 60 fps 對手機效能、Wi-Fi 與電視解碼器要求較高；
  若電視解碼器或 Wi-Fi 不支援，仍可能掉幀、卡頓或自動降低實際流暢度。
- 一次只接受一台 iPhone 連線。
- 免費 Apple ID 簽名約 7 天到期，需用 Sideloadly 重新安裝。
- 尚未實機驗證：第一次使用若有問題，請提供 GitHub Actions 錯誤、
  Sideloadly 訊息或電視/iPhone 畫面截圖，方便修正。

## 疑難排解

| 症狀 | 可能原因與處理 |
| --- | --- |
| GitHub Actions 找不到 workflow | `.github/workflows/build.yml` 沒上傳成功；確認隱藏資料夾有一起上傳，並啟用 Actions。 |
| Actions iOS job 編譯失敗 | 把紅色錯誤訊息貼回來；常見原因是 XcodeGen/Xcode 版本差異。 |
| Sideloadly 找不到 iPhone | 換傳輸線/USB 埠、解鎖 iPhone 並信任電腦、確認 iTunes/iCloud 為 Apple 官方版。 |
| 安裝後 App 打不開 | 信任開發者、開啟開發者模式；或免費簽名已超過 7 天，重新安裝。 |
| 廣播選單看不到 iPhoneCast | 擴充功能未正確嵌入或簽名失敗；重新用 Sideloadly 安裝最新 IPA。 |
| 自動搜尋找不到電視 | 確認同一 Wi-Fi、電視 App 在前景、已允許區域網路權限；路由器若開啟 AP 隔離需關閉；或改用手動 IP。 |
| 有畫面沒聲音 | 確認 iPhone 沒有靜音、App 本身有聲音、電視音量正常；DRM 內容可能無聲；停止後重新投放。 |
| 聲音與畫面不同步 | 靠近路由器、改用 5 GHz Wi-Fi；停止後重新投放讓時鐘重置。 |
| 連上但黑畫面 | 可能是 DRM 內容，或解碼器未收到關鍵幀；停止投放後重新開始。 |
| adb 連不到電視 | 確認電視已開啟網路偵錯、IP 正確；部分電視需在電視畫面確認配對。 |

## 安全提醒

- 協定沒有加密與配對驗證，**只在可信的家庭區網使用**。
- 不要在路由器設定 port forwarding 把 `8765` 暴露到網際網路。
- 不要把 Apple ID 密碼放進 GitHub repo、Actions secrets 或任何檔案；
  本流程不需要。Sideloadly 只在你自己的 Windows 電腦上簽名。
- 在公共 Wi-Fi 使用時，同網段的其他裝置可能連入接收端或攔截畫面與聲音。

## 驗證（開發者）

```bash
python3 tools/test_protocol.py
```

驗證封包 header、video/audio config 與 audio 封包解析、TCP 分段重組、
Swift/Kotlin 常數一致、Bonjour 服務類型、無 App Group 依賴，
以及 GitHub Actions workflow 必要步驟。
