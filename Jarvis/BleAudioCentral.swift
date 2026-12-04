import Foundation
import Combine
import CoreBluetooth
import os

/// 手表 ⇄ 手机 BLE 音频接收端（iOS 侧）
///
/// 手表当 GATT Server 广播，手机扫到就连上、订阅 TX、收块、回 ack。
/// 协议见 docs/BLE_AUDIO_PROTOCOL.md
///
/// 为什么用 ack 流控：BLE notify 会丢包，音频块丢了就是一段录音静音/变调；
/// 每块回 1 字节 ack 虽然慢一点（10~30KB/s），但 AAC 32kbps 只有 4KB/s，够用。
final class BleAudioCentral: NSObject, ObservableObject {

    private let bleLog = Logger(subsystem: "com.jarvis.ble", category: "central")

    static let serviceUUID = CBUUID(string: "6a4f0101-9c3e-4b1a-9f1e-2b7d5c8e0a01")
    static let txUUID = CBUUID(string: "6a4f0102-9c3e-4b1a-9f1e-2b7d5c8e0a01")
    static let ctrlUUID = CBUUID(string: "6a4f0103-9c3e-4b1a-9f1e-2b7d5c8e0a01")

    @Published var state: String = "未启动"
    /// 显式阶段：idle/scanning/connecting/discovering/subscribing/ready
    @Published var blePhase: String = "idle"
    /// 最近 20 条 BLE 事件（诊断用，App 内可见）
    @Published var eventLog: [String] = []
    private var stepDeadline: Date?
    private var subscribeRetry = 0
    @Published var received: Int = 0
    @Published var watchName: String = ""
    @Published var watchBattery: Int = -1
    @Published var watchRecording: Bool = false
    @Published var watchQueue: Int = 0
    @Published var lastStatusAt: Date? = nil

    /// 收到一个完整文件时回调：文件名、数据、是否唤醒段、时间戳
    var api: APIClient?
    var onFile: ((_ name: String, _ data: Data, _ wake: Bool, _ ts: Int64) -> Void)?

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var tx: CBCharacteristic?
    private var ctrl: CBCharacteristic?

    // 状态看门狗：订阅着但 20 秒没状态包 → 断掉重连（重新订阅 CCCD）
    private var watchdog: Timer?
    private var lastFreshAt = Date()
    private var lastDataAt = Date(timeIntervalSince1970: 0)
    private var lastForceAt = Date(timeIntervalSince1970: 0)
    /// 连续失败次数 → 退避 1/2/4/8 秒（豆包建议：不要死循环轰炸 iOS 连接限制）
    private var retryStep = 0
    private var discoveryTimer: Timer?
    /// setNotifyValue 之后 3 秒内必须收到 didUpdateNotificationStateFor，否则判定订阅卡死
    private var subscribeDeadline: Date?
    private var pollsSinceReply = 0
    private var missedPolls = 0

    private var buffer = Data()
    private var collecting = false
    private var lastChunkIndex = -1
    private var fileMeta: [String: Any] = [:]

    static let shared = BleAudioCentral()

    override init() {
        super.init()
        // 关键：带 RestoreIdentifier，App 被系统回收后重建时能恢复外设连接（iOS 不再要求用户手动连）
        // 2026-12-04：去掉 RestoreIdentifier 后实测"完全连不上"，先恢复；
        // 僵尸链路改用「回前台后延迟检查 + 一次性重建」来兜底（不再无条件重建）。
        central = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionRestoreIdentifierKey: "jarvis.central"])
    }

    private var scanFallback: DispatchWorkItem?
    private var retryTimer: Timer?
    private let lastPeripheralKey = "jarvis.lastPeripheralUUID"

    func start() {
        guard central.state == .poweredOn else { return }
        // 2026-12-04：App 被系统重建后，CoreBluetooth 可能复用一个"看着已连接"的旧链路，
        // 但 GATT 句柄已失效，导致永远不触发订阅 → 手机显示"已连接·状态超时"。
        // 这里主动断开，让下面重新扫描 → 全新连接 → 完整发现 + 订阅。
        if let p = peripheral, p.state == .connected {
            logEvent("stale connected link -> cancel")
            print("[ble] stale connected link, cancel first")
            tx = nil
            ctrl = nil
            central.cancelPeripheralConnection(p)
            peripheral = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.start()
            }
            return
        }
        blePhase = "scanning"
        logEvent("start scan")
        state = "扫描手表…"
        central.scanForPeripherals(withServices: [Self.serviceUUID],
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        // 8 秒扫不到 → 换成不过滤扫描，按名字匹配（防止广播被截断）
        scanFallback?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard self.peripheral == nil else { return }
            self.state = "扫描手表（广泛）…"
            self.central.stopScan()
            self.central.scanForPeripherals(withServices: nil,
                                            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        }
        scanFallback = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: w)
        startRetryLoop()
    }

    /// 每 10 秒检查：没连上就重试（先定向，再扫描）。
    ///
    /// 2026-12-01 实测：用户走出去再回来，iOS 不会自己重连——必须在 App 里
    /// 持续重试，否则永远是"连接手表…"。这是 CoreBluetooth 的行为，不是 bug。
    private func startRetryLoop() {
        retryTimer?.invalidate()
        retryTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            guard let self else { return }
            // 2026-12-04：状态可能停留在"已连接"但订阅已失效（数据不再来）。
            // 只要 15 秒收不到任何数据包，就当作断线处理，强制重连。
            if self.peripheral != nil, Date().timeIntervalSince(self.lastDataAt) > 30 {
                self.forceReconnect()
                return
            }
            if self.state.contains("已连接") || self.state.contains("订阅") { return }
            // 优先定向重连上次的设备
            if let idStr = UserDefaults.standard.string(forKey: self.lastPeripheralKey),
               let id = UUID(uuidString: idStr) {
                let known = self.central.retrievePeripherals(withIdentifiers: [id])
                if let p = known.first {
                    self.state = "重连手表…"
                    self.peripheral = p
                    self.central.connect(p, options: nil)
                    return
                }
            }
            // 没记录或找不到 → 重新扫描
            self.central.stopScan()
            self.start()
        }
    }

    /// 把手机通知推给手表（手表念出来 + 震一下）
    func pushNotificationToWatch(title: String, body: String) {
        guard let p = peripheral, let c = ctrl else { return }
        let obj: [String: Any] = ["t": "notify", "title": title, "body": body]
        // 控制帧用 JSON 字符串，手表按字节收
        if let d = try? JSONSerialization.data(withJSONObject: obj),
           let s = String(data: d, encoding: .utf8) {
            p.writeValue(s.data(using: .utf8)!, for: c, type: .withResponse)
        }
    }

    /// 用户点「重新连接」：断开旧链路，重新扫描+订阅。
    /// 为什么需要：iOS 会缓存 BLE 句柄，手表换 GATT 实例后旧句柄还在，
    /// 表现就是"显示已连接但收不到任何数据"。
    /// 用户主动断开：取消连接并停止重试，避免立刻又被连回去
    func forceDisconnect() {
        if let p = peripheral {
            central.cancelPeripheralConnection(p)
        }
        retryTimer?.invalidate()
        retryTimer = nil
        state = "已断开"
    }

    /// 重建整个 CBCentralManager：清掉 iOS 内部的连接/GATT 缓存（僵尸链路唯一可靠解法）
    private var lastRecreateAt = Date(timeIntervalSince1970: 0)

    /// 从后台回到前台后调用：6 秒内没有数据就重建一次蓝牙栈（60 秒节流）
    func recoverIfStale() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            guard let self else { return }
            if !self.isFresh {
                self.logEvent("stale after background -> recreate")
                self.recreateCentralOnce()
            }
        }
    }

    /// 带节流的重建：60 秒内最多一次，避免"重建→连不上→再重建"的死循环
    func recreateCentralOnce() {
        if Date().timeIntervalSince(lastRecreateAt) < 60 { return }
        lastRecreateAt = Date()
        recreateCentral()
    }

    func recreateCentral() {
        logEvent("recreateCentral")
        if let p = peripheral {
            central.cancelPeripheralConnection(p)
        }
        let old = central
        central = nil
        old?.delegate = nil
        tx = nil
        ctrl = nil
        peripheral = nil
        subscribeDeadline = nil
        stepDeadline = nil
        discoveryTimer?.invalidate()
        retryTimer?.invalidate()
        watchdog?.invalidate()
        blePhase = "idle"
        state = "重建蓝牙栈…"
        // 等 2 秒让旧链路真正断开，再新建（立刻新建会导致"旧链路占着设备，新中心永远扫不到"）
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self else { return }
            self.central = CBCentralManager(delegate: self, queue: .main,
                                            options: [CBCentralManagerOptionRestoreIdentifierKey: "jarvis.central"])
        }
    }

    /// App 内重置链路（替代"去系统设置忽略设备"）：
    /// 断连 → 通知手表清 GATT 会话 → 清本地缓存 → 重新扫描
    func resetLink() {
        if let p = peripheral, let c = ctrl {
            let obj: [String: Any] = ["t": "reset_ble"]
            if let d = try? JSONSerialization.data(withJSONObject: obj),
               let s = String(data: d, encoding: .utf8) {
                p.writeValue(s.data(using: .utf8)!, for: c, type: .withResponse)
            }
        }
        retryStep = 0
        lastDataAt = Date(timeIntervalSince1970: 0)
        recreateCentral()
    }

    func forceReconnect() {
        // 节流：8 秒内只重连一次，避免"断开-连接-超时"抖动
        if Date().timeIntervalSince(lastForceAt) < 8 { return }
        lastForceAt = Date()
        state = "重新连接…"
        watchdog?.invalidate()
        watchdog = nil
        pollsSinceReply = 0
        if let p = peripheral {
            central.cancelPeripheralConnection(p)
        }
        peripheral = nil
        tx = nil
        ctrl = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.start()
        }
    }

    /// 主动问手表要状态（电量/录音/队列）
    func requestStatus() {
        guard let p = peripheral, let c = ctrl else { return }
        let json = "{\"t\":\"status\"}"
        p.writeValue(json.data(using: .utf8)!, for: c, type: .withResponse)
    }

    /// 订阅成功后启动内置轮询 + 看门狗。
    ///
    /// 2026-12-01 修：之前只在「手表」页可见时才请求状态（界面 timer 驱动），
    /// 用户切到别的页 → 没请求 → 看门狗以为断了 → 反复断连重连，
    /// 界面上就一直显示「已连接（状态超时）」。现在轮询放这儿，与界面无关。
    private func startWatchdog() {
        watchdog?.invalidate()
        pollsSinceReply = 0
        watchdog = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let self else { return }
            guard self.state.contains("订阅") else { return }
            // 手表每 10 秒主动推一次状态，这里只需"隔一段补问一次"避免漏包
            if let sd = self.stepDeadline, Date() > sd, self.blePhase != "ready" {
                self.stepDeadline = nil
                self.logEvent("step timeout in \(self.blePhase)")
                if let p = self.peripheral { self.central.cancelPeripheralConnection(p) }
                return
            }
            if let dl = self.subscribeDeadline, Date() > dl {
                self.subscribeDeadline = nil
                print("[ble] subscribe timeout, reset link")
                self.retryStep = min(self.retryStep + 1, 4)
                if let p = self.peripheral { self.central.cancelPeripheralConnection(p) }
                return
            }
            self.pollsSinceReply += 1
            if self.pollsSinceReply % 4 == 0 {
                self.requestStatus()
            }
            // 40 秒内收到过任何数据（状态帧或音频块）就算活着；
            // 2026-12-04：5 分钟大段在传输时状态帧会被跳过，只按状态帧判断会误杀连接
            if Date().timeIntervalSince(self.lastDataAt) < 40 {
                return
            }
            self.lastFreshAt = Date()
            self.forceReconnect()
        }
    }

    private func logEvent(_ s: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        let line = f.string(from: Date()) + "  " + s
        eventLog.append(line)
        if eventLog.count > 20 { eventLog.removeFirst(eventLog.count - 20) }
        bleLog.notice("EVT \(s, privacy: .public)")   // 进 syslog，USB 可抓
        print("[ble] " + s)
    }

    /// 链路是否新鲜：30 秒内收到过任何数据（状态帧或音频块都算）。
    /// 2026-12-04 修：原来只看状态帧，音频一直传但状态帧被跳过 → 手机显示"状态超时"。
    var isFresh: Bool {
        return Date().timeIntervalSince(lastDataAt) < 30
    }

    /// 让手表立刻把当前这段切出来上传（用户想马上回看）
    func requestFlushNow() {
        guard let p = peripheral, let c = ctrl else { return }
        let obj: [String: Any] = ["t": "flush"]
        if let d = try? JSONSerialization.data(withJSONObject: obj),
           let s = String(data: d, encoding: .utf8) {
            p.writeValue(s.data(using: .utf8)!, for: c, type: .withResponse)
        }
    }

    /// 远程改手表设置：立即切片上传
    func setWatchImmediate(_ on: Bool) {
        guard let p = peripheral, let c = ctrl else { return }
        let obj: [String: Any] = ["t": "set", "upload_immediate": on]
        if let d = try? JSONSerialization.data(withJSONObject: obj),
           let s = String(data: d, encoding: .utf8) {
            p.writeValue(s.data(using: .utf8)!, for: c, type: .withResponse)
        }
    }

    /// 手表通过 BLE 请求联网：手机代为访问服务器，再把结果写回 CTRL
    private func handleNetReq(_ json: String) {
        guard let d = json.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let id = o["id"] as? Int, let path = o["path"] as? String,
              let p = peripheral, let c = ctrl else { return }
        let method = (o["method"] as? String) ?? "GET"
        var bodyObj: [String: Any]? = nil
        if let b = o["body"] as? String, let bd = b.data(using: .utf8) {
            bodyObj = (try? JSONSerialization.jsonObject(with: bd)) as? [String: Any]
        }
        var reply: [String: Any] = ["t": "netres", "id": id]
        if let api = api {
            Task {
                do {
                    let url = URL(string: api.server.trimmedTrailingSlash + path)!
                    var req = URLRequest(url: url)
                    req.httpMethod = method
                    req.setValue("Bearer \(api.token)", forHTTPHeaderField: "Authorization")
                    if let bo = bodyObj {
                        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                        req.httpBody = try? JSONSerialization.data(withJSONObject: bo)
                    }
                    let (data, resp) = try await URLSession.shared.data(for: req)
                    let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    reply["status"] = status
                    reply["body"] = String(data: data.prefix(2000), encoding: .utf8) ?? ""
                } catch {
                    reply["status"] = 0
                    reply["body"] = "\(error.localizedDescription)"
                }
                if let out = try? JSONSerialization.data(withJSONObject: reply),
                   let s = String(data: out, encoding: .utf8) {
                    p.writeValue(s.data(using: .utf8)!, for: c, type: .withResponse)
                }
            }
        }
    }

    private func applyStatus(_ s: String) {
        pollsSinceReply = 0
        guard let d = s.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        watchName = (o["name"] as? String) ?? "JARVIS-表"
        watchBattery = (o["battery"] as? Int) ?? -1
        watchRecording = (o["recording"] as? Bool) ?? false
        watchQueue = (o["queue"] as? Int) ?? 0
        lastStatusAt = Date()
    }

    private func ack() {
        guard let p = peripheral, let c = ctrl else { return }
        p.writeValue(Data([0x01]), for: c, type: .withoutResponse)
    }

    private func handle(packet: Data) {
        guard packet.count > 4 else { return }
        let idx = Int(packet[2]) << 8 | Int(packet[3])
        let payload = packet.subdata(in: 4..<packet.count)

        // 控制帧：以 { 开头且 idx==0
        if idx == 0, let s = String(data: payload, encoding: .utf8), s.hasPrefix("{") {
            if s.contains("\"netreq\"") {
                handleNetReq(s)
                ack()
                return
            }
            if s.contains("\"status\"") {
                applyStatus(s)
                ack()
                return
            }
            if let d = s.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                fileMeta = obj
                buffer = Data()
                collecting = true
                lastChunkIndex = 0
                ack()
                return
            }
        }
        if collecting {
            buffer.append(payload)
            lastChunkIndex = idx
            ack()
            let want = (fileMeta["bytes"] as? Int) ?? -1
            if want >= 0 && buffer.count >= want {
                collecting = false
                received += 1
                let name = (fileMeta["name"] as? String) ?? "seg.wav"
                let wake = (fileMeta["wake"] as? Bool) ?? false
                let ts = (fileMeta["ts"] as? Int64) ?? 0
                onFile?(name, buffer, wake, ts)
                buffer = Data()
            }
        }
    }
}

extension BleAudioCentral: CBCentralManagerDelegate {
    /// 系统在后台把 App 拉起时，恢复上次的外设（不再依赖用户手动连）
    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        if let list = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral],
           let p = list.first {
            // 2026-12-04（外部诊断确认）：恢复出来的 peripheral 是「僵尸对象」，
            // state 显示 connected 但 GATT 会话已失效，discoverServices 只会返回旧缓存，
            // setNotifyValue 也不会真的发 ATT 写。必须先 cancel，等 disconnect 后重新连。
            p.delegate = self
            self.peripheral = p
            self.state = "重建连接…"
            central.cancelPeripheralConnection(p)
        }
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        logEvent("central state=\(central.state.rawValue)")
        switch central.state {
        case .poweredOn: start()
        case .unauthorized: state = "蓝牙权限被拒（去设置里打开）"
        case .poweredOff: state = "蓝牙未开启"
        default: state = "蓝牙不可用"
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let nm = peripheral.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? ""
        let hasSvc = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?.contains(Self.serviceUUID) ?? false
        if !hasSvc && !nm.contains("JARVIS") && !nm.contains("S58") {
            return
        }
        // 2026-12-04：广播带 AllowDuplicates，同一个表每秒回调多次。
        // 之前每次都重新 connect → iOS 取消上一次连接 → 手表侧看到「连上 1 秒又断」的死循环。
        if peripheral.state == .connected || peripheral.state == .connecting { return }
        if let cur = self.peripheral, cur.identifier == peripheral.identifier,
           state.contains("已连接") || state.contains("订阅") { return }
        self.peripheral = peripheral
        UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: lastPeripheralKey)
        state = "连接手表…"
        central.stopScan()
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        blePhase = "discovering"
        stepDeadline = Date().addingTimeInterval(6)
        logEvent("didConnect p.state=\(peripheral.state.rawValue)")
        state = "已连接，找服务…"
        // 关键：新连接必须清掉旧句柄，否则 setNotifyValue 打到上次的特征上，
        // 手表端永远收不到订阅 → 手机显示"已连接·状态超时"（2026-12-04 实测）
        tx = nil
        ctrl = nil
        peripheral.delegate = self
        peripheral.discoverServices([Self.serviceUUID])
        // 3 秒还没拿到特征 → 说明这次连接是"半死"的，断开重来
        discoveryTimer?.invalidate()
        discoveryTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in
            guard let self else { return }
            if self.ctrl == nil || self.tx == nil {
                print("[ble] discovery timeout, reconnect")
                self.retryStep = min(self.retryStep + 1, 4)
                self.central.cancelPeripheralConnection(peripheral)
            }
        }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        self.peripheral = nil
        tx = nil
        ctrl = nil
        // 连接一断，状态立刻变成「已断开」，并且清掉手表快照，
        // 避免界面上还挂着上一次的电量/录音状态（2026-12-01 用户要求）
        blePhase = "idle"
        stepDeadline = nil
        logEvent("didDisconnect code=\((error as NSError?)?.code ?? 0)")
        state = "已断开"
        if let err = error as NSError? {
            print("[ble] disconnect code=\(err.code) \(err.localizedDescription)")
        }
        watchBattery = -1
        watchRecording = false
        watchQueue = 0
        lastStatusAt = nil
        // 更快恢复：有历史 UUID 就直接定向连（省掉 8 秒扫描），连不上再退回扫描
        retryStep = min(retryStep + 1, 4)
        let delay = min(pow(2.0, Double(retryStep - 1)), 8.0)   // 1,2,4,8 秒
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            if let idStr = UserDefaults.standard.string(forKey: self.lastPeripheralKey),
               let id = UUID(uuidString: idStr),
               let p = self.central.retrievePeripherals(withIdentifiers: [id]).first {
                self.state = "重连手表…"
                self.peripheral = p
                p.delegate = self
                self.central.connect(p, options: nil)
                // 3 秒还没连上就退回扫描
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                    guard let self else { return }
                    if self.peripheral?.state != .connected {
                        self.peripheral = nil
                        self.start()
                    }
                }
            } else {
                self.start()
            }
        }
    }
}

extension BleAudioCentral: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        for s in peripheral.services ?? [] where s.uuid == Self.serviceUUID {
            peripheral.discoverCharacteristics([Self.txUUID, Self.ctrlUUID], for: s)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                    error: Error?) {
        for c in service.characteristics ?? [] {
            if c.uuid == Self.txUUID {
                logEvent("found TX notify=\(c.properties.contains(.notify))")
                guard c.properties.contains(.notify) else {
                    print("[ble] tx has no notify property -> reconnect")
                    retryStep = min(retryStep + 1, 4)
                    central.cancelPeripheralConnection(peripheral)
                    return
                }
                tx = c
                peripheral.setNotifyValue(true, for: c)
                subscribeDeadline = Date().addingTimeInterval(3)
            } else if c.uuid == Self.ctrlUUID {
                ctrl = c
            }
        }
        state = "已订阅"
        requestStatus()
        startWatchdog()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        logEvent("notifyState notifying=\(characteristic.isNotifying) err=\((error as NSError?)?.code ?? 0)")
        if let error {
            print("[ble] subscribe failed: \(error.localizedDescription)")
            // 先重试一次订阅（很多情况是瞬时错误）
            if subscribeRetry < 2 {
                subscribeRetry += 1
                peripheral.setNotifyValue(true, for: characteristic)
                return
            }
            retryStep = min(retryStep + 1, 4)
            central.cancelPeripheralConnection(peripheral)
            return
        }
        subscribeRetry = 0
        if characteristic.isNotifying {
            blePhase = "ready"
            stepDeadline = nil
            logEvent("subscribed ok")
            subscribeDeadline = nil          // ← 关键：订阅成功就取消看门狗
            discoveryTimer?.invalidate()
            state = "已订阅"
        } else {
            // 明明连上却没订上 → 立刻重来
            retryStep = min(retryStep + 1, 4)
            central.cancelPeripheralConnection(peripheral)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        lastDataAt = Date()
        if characteristic.uuid == Self.txUUID, let data = characteristic.value {
            handle(packet: data)
        }
    }
}
