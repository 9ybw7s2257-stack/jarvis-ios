import SwiftUI

/// 「我的」页：抄饭耳的白卡分组 + 品牌蓝点缀
struct SettingsView: View {
    @EnvironmentObject var session: Session
    @EnvironmentObject var inbox: AudioInbox
    @State private var me: MePayload?
    @StateObject private var notify = NotifyCenter()

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                hero
                cardGroup("账号") {
                    row("名字", me?.displayName ?? session.userName)
                    Divider()
                    row("空间", me?.spaceName ?? session.spaceName)
                }
                cardGroup("服务器") {
                    Button { serverDraft = session.server; editServer = true } label: {
                        row("地址", session.server.isEmpty ? "未设置" : session.server)
                    }
                    .buttonStyle(.plain)
                    Divider()
                    Button { backupDraft = session.backupServer; editBackup = true } label: {
                        row("备用地址", session.backupServer.isEmpty ? "未设置" : session.backupServer)
                    }
                    .buttonStyle(.plain)
                }
                .alert("主服务器地址", isPresented: $editServer) {
                    TextField("http://192.168.1.49:8000", text: $serverDraft)
                    Button("保存") {
                        session.server = serverDraft.trimmedTrailingSlash
                        APIClient.lastGood = nil
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("家里 WiFi 用局域网地址；出门用备用地址")
                }
                .alert("备用地址（内网穿透）", isPresented: $editBackup) {
                    TextField("http://xxxx.natappfree.cc", text: $backupDraft)
                    Button("保存") {
                        session.backupServer = backupDraft.trimmedTrailingSlash
                        APIClient.lastGood = nil
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("局域网连不上时自动切换到这个地址")
                }
                systemGroup
                cardGroup("常驻") {
                    Toggle("强常驻（静音音频保活，耗电）", isOn: $keepAlive)
                        .onChange(of: keepAlive) { _, v in
                            if v { KeepAlive.shared.start() } else { KeepAlive.shared.stop() }
                        }
                    Text("iOS 不允许 App 常驻；打开后用静音音频让进程一直活着，蓝牙和上传更稳。")
                        .font(.system(size: 10)).foregroundStyle(DS.sub)
                }
                cardGroup("原始音频") {
                    Toggle("音频存服务器（专业版，最长 7 天）", isOn: $uploadAudioServer)
                }
                audioGroup
                notifyGroup
                cardGroup("关于") {
                    row("版本", appVersionText)
                    Divider()
                    row("数据", "文字默认存服务器，音频存手机")
                }
                Button {
                    session.signOut()
                } label: {
                    Text("退出登录")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.red)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
                }
                .buttonStyle(.plain)

                Text("免费开发者账号构建的 App 每 7 天需要重新签名一次。")
                    .font(.system(size: 11))
                    .foregroundStyle(DS.sub)
                    .padding(.top, 4)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 100)
        }
        .background(DS.canvas)
        .task {
            me = try? await session.api().get("/v1/me", as: MePayload.self)
        }
    }

    @AppStorage("keep_audio_days") private var keepAudioDays: Int = 7
    @AppStorage("upload_audio_server") private var uploadAudioServer: Bool = false
    @AppStorage("keepalive_audio") private var keepAlive: Bool = true
    @State private var editServer = false
    @State private var editBackup = false
    @State private var serverDraft = ""
    @State private var backupDraft = ""
    @AppStorage("upload_immediate_phone") private var immediateUpload = false
    @ObservedObject private var bleForSettings = BleAudioCentral.shared

    private var systemGroup: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("系统与链路")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(DS.sub)
                .padding(.leading, 4)
            VStack(spacing: 12) {
                HStack {
                    Text("后台 App 刷新").font(.system(size: 14)).foregroundStyle(DS.ink)
                    Spacer()
                    Text(BackgroundRefresh.statusText)
                        .font(.system(size: 13))
                        .foregroundStyle(BackgroundRefresh.isAvailable ? .green : .orange)
                }
                DSSecondaryButton(title: "打开系统设置", icon: "gear") {
                    BackgroundRefresh.openSettings()
                }
                DSSecondaryButton(title: "立即提交后台刷新请求", icon: "arrow.clockwise") {
                    BackgroundRefresh.schedule()
                }
                Text("包内后台模式：" + bundleModes)
                    .font(.system(size: 10))
                    .foregroundStyle(DS.sub)
                Text("补传状态：\(inbox.pending == 0 ? "已同步" : "待传 \(inbox.pending) 段")")
                    .font(.system(size: 10))
                    .foregroundStyle(DS.sub)
                if inbox.lastUploadError.isEmpty == false {
                    Text("补传失败：" + inbox.lastUploadError)
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                }
                if BackgroundRefresh.lastError.isEmpty == false {
                    Text("提交失败：" + BackgroundRefresh.lastError)
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                }
                Divider()
                Toggle(isOn: Binding(
                    get: { immediateUpload },
                    set: { v in
                        immediateUpload = v
                        bleForSettings.setWatchImmediate(v)
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("立即切片上传").font(.system(size: 14)).foregroundStyle(DS.ink)
                        Text("每段录完立刻传到手机，不等批量")
                            .font(.system(size: 11)).foregroundStyle(DS.sub)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
        }
    }

    /// 读打包进 App 的 Info.plist，确认 UIBackgroundModes 真的进去了
    private var bundleModes: String {
        let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String] ?? []
        let ids = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
        return (modes.isEmpty ? "无" : modes.joined(separator: ",")) + " ｜ BGTask:" + (ids.isEmpty ? "无" : "\(ids.count)个")
    }

    private var audioGroup: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("原始录音")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(DS.sub)
                .padding(.leading, 4)
            VStack(spacing: 10) {
                HStack {
                    Text("保留时长").font(.system(size: 14)).foregroundStyle(DS.ink)
                    Spacer()
                    Picker("", selection: $keepAudioDays) {
                        Text("关闭").tag(0)
                        Text("3 天").tag(3)
                        Text("7 天").tag(7)
                        Text("30 天").tag(30)
                    }
                    .pickerStyle(.menu)
                }
                Text("原始录音存在手机本地（Documents/audio），转写可点开播放。")
                    .font(.system(size: 11))
                    .foregroundStyle(DS.sub)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
            .shadow(color: Color.black.opacity(0.04), radius: 8, y: 3)
        }
    }

    private var notifyGroup: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("通知与权限")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(DS.sub)
                .padding(.leading, 4)
            VStack(spacing: 12) {
                HStack {
                    Text("通知权限").font(.system(size: 14)).foregroundStyle(DS.ink)
                    Spacer()
                    Text(notify.authorized ? "已允许" : "未允许")
                        .font(.system(size: 14)).foregroundStyle(notify.authorized ? .green : .red)
                }
                DSPrimaryButton(title: "请求通知权限", icon: "bell") {
                    Task { await notify.requestAuth() }
                }
                DSSecondaryButton(title: "30 秒后测试提醒", icon: "timer") {
                    notify.schedule(after: 30, title: "JARVIS 提醒", body: "这是一条测试提醒")
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
            .shadow(color: Color.black.opacity(0.04), radius: 8, y: 3)
        }
    }

    private var appVersionText: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let commit = Bundle.main.object(forInfoDictionaryKey: "BuildCommit") as? String ?? "dev"
        return v + " (" + b + ") · " + commit
    }

    private var hero: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(Color.white.opacity(0.2)).frame(width: 56, height: 56)
                Text(initial)
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(me?.displayName ?? session.userName)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.white)
                Text(me?.spaceName ?? session.spaceName)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.75))
            }
            Spacer()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.heroGradient)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    private var initial: String {
        let n = me?.displayName ?? session.userName
        if let first = n.first { return "\(first)" }
        return "J"
    }

    private func cardGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(DS.sub)
                .padding(.leading, 4)
            VStack(spacing: 10) { content() }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
                .shadow(color: Color.black.opacity(0.04), radius: 8, y: 3)
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).font(.system(size: 14)).foregroundStyle(DS.ink)
            Spacer()
            Text(v).font(.system(size: 14)).foregroundStyle(DS.sub).lineLimit(1)
        }
    }
}
