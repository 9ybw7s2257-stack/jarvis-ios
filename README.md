# JARVIS iOS App（v0.1）

## 这份东西是什么

iOS 客户端源码：**不含 Xcode 工程文件**（工程文件是二进制 plist，手写易坏）。
按下面步骤 3 分钟能在 Xcode 里建出可跑的 App。

功能：
- 今天（/v1/today）：问候、待办列表、下拉刷新
- 对话（/v1/chat）：文字聊天，记住 conversation_id（不会每轮失忆）
- 我的（/v1/me）：名字、空间、退出登录、改服务器

## 需要什么

| 项 | 说明 |
|---|---|
| macOS + Xcode 15+ | 必须有（免费账号也一样）|
| Apple ID | 免费即可，Personal Team 能真机调试 7 天 |
| iPhone | iOS 16+ |

> 没有 Mac 的话：用云 Mac（MacStadium / AWS EC2 mac / MacinCloud），
> 或用 GitHub Actions 的 macOS runner 编译出 .ipa，再用 AltStore/Sideloadly 侧载。

## 建工程（3 分钟）

1. Xcode → File → New → Project → **iOS / App** → Interface 选 **SwiftUI**，语言 Swift
2. 产品名填 `Jarvis`，Bundle Identifier 填 `com.你的名字.jarvis`
3. 删掉模板生成的 `ContentView.swift`
4. 把本目录 `Jarvis/` 下的 **8 个 .swift 文件**全部拖进工程（勾 Copy items if needed）
5. 打开 `Info.plist`（或在 Target → Info 里加）：
   - `NSAppTransportSecurity` → `NSAllowsArbitraryLoads` = YES
     （你的服务器是 http，不加这条会被系统拦掉）
6. Target → Signing & Capabilities → Team 选你的 Apple ID（Personal Team）
7. 连上 iPhone → 选设备 → Run

## 首次使用

App 打开会让你填**服务器地址 + token**：

- 地址示例：`http://192.168.1.49:8000`（家里局域网）或隧道地址
- token：在电脑浏览器登录控制台后，F12 → Application → Local Storage → `jarvis_token`

## 已知限制（v0.1）

- 只有文字对话，**没有按住说话**（麦克风 + 上传在 v0.2）
- 免费账号 7 天过期，需要重新 Run 一次或 AltStore 自动续签
- 服务器必须是 http 可达；出门用隧道时地址要改成隧道 URL

## 下一步

- v0.2：按住说话（AVAudioRecorder → /v1/voice/chat，复用 Android 那套后端）
- v0.3：本地通知（提醒到点）
- v0.4：Apple Watch 端「查看 + 一问一答」（watchOS 不允许后台连续录音，全天录音仍只能靠 Android 表）
