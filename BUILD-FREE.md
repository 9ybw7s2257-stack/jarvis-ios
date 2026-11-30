# 免费账号 + 无 Mac：三步装到 iPhone

> 目标：不付费、不买 Mac，把原生 App 装到自己 iPhone 上测试（7 天有效，重装续期）。

## 第 1 步：云端编译（10 分钟，一次性）

1. 在 GitHub 建一个**私有仓库**，把 `ios-app/` 目录整个推上去
2. 仓库 → Actions → 选 `ios-unsigned` → Run workflow
3. 等 5-8 分钟，下载 artifact：`Jarvis-unsigned-ipa`

> 用的是 GitHub 免费 macOS runner，不花钱。
> 如果 Actions 用不了，替代方案：Codemagic 免费额度（500 分钟/月），配置同一套命令。

## 第 2 步：Windows 上签名安装（5 分钟）

1. 下载 **Sideloadly**（sideloadly.io，免费）
2. iPhone 用数据线连 Windows
3. Sideloadly 里：
   - IPA 选 `Jarvis-unsigned.ipa`
   - Apple ID 填你的（免费账号即可）
   - 点 Start → 输密码 → 可能要求 App 专用密码（appleid.apple.com 生成）
4. 手机上：设置 → 通用 → VPN与设备管理 → 信任你的开发者证书
5. 打开 JARVIS

## 第 3 步：7 天后过期怎么办

免费签名 7 天到期，App 会打不开。两条路：

| 做法 | 说明 |
|---|---|
| 重跑一次 Sideloadly | 数据保留（覆盖安装）|
| 用 AltStore | 自动后台续签（Windows 上装 AltServer）|

## 已知限制

- 同时最多 3 个自签 App
- 不能用 TestFlight / 上架
- **后台 BLE 需要 `bluetooth-central` 后台模式**（已写进 Info.plist），但免费签名的 App 后台保活不如正式版稳定

## 续费之后

把 `project.yml` 里 `DEVELOPMENT_TEAM` 填上团队 ID，
用 Xcode/EAS 直接出正式签名包，TestFlight 分发。
