import Foundation
import Combine
import CoreBluetooth
import os

/// 手表 ⇄ 手机 BLE 接收端（2026-12-04 重写版）
///
/// 设计原则（都是踩坑换来的）：
/// 1. App 生命周期内**只有一个 CBCentralManager**，永不重建（重建会留下无 delegate 的旧中心，
///    表现为"连上 0.8 秒就断、且 App 收不到 didConnect"）。
/// 2. 连接流程是一个**显式状态机**：scanning → connecting → discovering → subscribing → ready。
///    每个阶段都有截止时间，超时就整条重来，不做局部重试。
/// 3. 只有「阶段超时」「用户主动断开」两种情况才 cancel；其它异常一律先等回调。
/// 4. 每次 didConnect 都清空 tx/ctrl 重新发现，绝不复用上一次的特征对象。
/// 5. 前台/页面切换**不触发**重连（链路新鲜就什么都不做）。
final class BleAudioCentral: NSObject, ObservableObject {

    static let shared = BleAudioCentral()

    // MARK: - 对外状态

    @Published var state: String = "未启动"
    @Published var blePhase: String = "idle"
    @Published var eventLog: [String] = []
    @Published var received: Int = 0
    @Published var watchName: String = ""
    @Published var watchBattery: Int = -1
    @Published var watchRecording: Bool = false
    /// 手表服务在跑、但用户暂停了麦克风（录音 false + paused true）
    @Published var watchPaused: Bool = false
    @Published var watchQueue: Int = 0
    /// 手表标记的"问句"时间戳；对应文件转写后走问答而不是归档
    var pendingVoiceTs: Int64 = 0
    @Published var lastStatusAt: Date? = nil

    var api: APIClient?
    var onFile: ((_ name: String, _ data: Data, _ wake: Bool, _ ts: Int64) -> Void)?

    // MARK: - 内部状态

    enum Phase: String { case idle, scanning, connecting, discovering, subscribing, ready }

    private let bleLog = Logger(subsystem: "com.jarvis.ble", category: "central")
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var tx: CBCharacteristic?
    private var ctrl: CBCharacteristic?

    private var phase: Phase = .idle
    private var phaseDeadline = Date.distantFuture
    private var ticker: Timer?
    private var retryStep = 0
    private var lastDataAt = Date(timeIntervalSince1970: 0)
    private var lastConnectAttemptAt = Date(timeIntervalSince1970: 0)
    /// 上一次主动要状态的时刻：避免 ready 后每秒 requestStatus 刷屏。
    private var lastStatusRequestAt = Date(timeIntervalSince1970: 0)
    private var broadScan = false
    private var intentionalCancel: String? = nil

    private var buffer = Data()
    private var collecting = false
    private var lastChunkIndex = -1
    private var fileMeta: [String: Any] = [:]

    static let serviceUUID = CBUUID(string: "6a4f0201-9c3e-4b1a-9f1e-2b7d5c8e0a01")
    static let txUUID      = CBUUID(string: "6a4f0202-9c3e-4b1a-9f1e-2b7d5c8e0a01")
    static let ctrlUUID    = CBUUID(string: "6a4f0203-9c3e-4b1a-9f1e-2b7d5c8e0a01")

    private let lastPeripheralKey = "jarvis.lastPeripheralUUID"

    // MARK: - 生命周期

    override init() {
        super.init()
        // 保留状态恢复：App 被系统杀掉后能后台被拉起。
        // 恢复出来的外设一律先 cancel（它是"系统记得你连过"，GATT 会话已失效）。
        central = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionRestoreIdentifierKey: "jarvis.central"])
        ticker = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    func start() {
        guard central.state == .poweredOn else { return }
        if phase != .idle { return }
        beginScan(broad: false)
    }

    private func tick() {
        guard central.state == .poweredOn else { return }
        let now = Date()

        // 阶段超时 → 整条重来
        if phase != .idle, phase != .ready, now > phaseDeadline {
            failCurrent("timeout in \(phase.rawValue)")
            return
        }

        switch phase {
        case .idle:
            beginScan(broad: false)
        case .ready:
            // 手表每 10 秒推一次状态，正常链路不会静默。
            // 25 秒没数据先补问；45 秒还没数据就当半死链路，整条重连。
            let silent = now.timeIntervalSince(lastDataAt)
            if silent > 45 {
                failCurrent("link silent \(Int(silent))s")
            } else if silent > 25, now.timeIntervalSince(lastStatusRequestAt) > 10 {
                lastStatusRequestAt = now
                requestStatus()
            }
        default:
            break
        }

        // 扫描阶段：12 秒还只扫到服务过滤，就放宽到"扫全部 + 按 UUID/名字匹配"
        if phase == .scanning, !broadScan, now > phaseDeadline.addingTimeInterval(-8) {
            broadScan = true
            logEvent("scan -> broad")
            central.stopScan()
            central.scanForPeripherals(withServices: nil,
                                       options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        }
    }

    private func beginScan(broad: Bool) {
        guard central.state == .poweredOn else { return }
        central.stopScan()
        // 系统自动连上的手表优先接管（锁屏/后台时 iOS 自己连，App 不会收到 didConnect）
        if adoptConnectedPeripheral() { return }
        // 第二次重试时先按上次的 peripheral id 定向连一次：
        // iOS 对已知设备的直连不依赖当前广播包，能绕开"广播能扫到但 connect 超时"。
        if !broad, retryStep == 2, connectKnownPeripheral() { return }
        broadScan = broad
        phase = .scanning
        blePhase = phase.rawValue
        phaseDeadline = Date().addingTimeInterval(20)
        state = "扫描手表…"
        logEvent("scan start broad=\(broad)")
        if broad {
            central.scanForPeripherals(withServices: nil,
                                       options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        } else {
            central.scanForPeripherals(withServices: [Self.serviceUUID],
                                       options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        }
    }

    /// 按上次记录的外设 id 直接连，不依赖当前扫描结果。
    /// 成功进入 connecting 状态返回 true；没记录/不在范围内返回 false 继续扫描。
    private func connectKnownPeripheral() -> Bool {
        guard let idStr = UserDefaults.standard.string(forKey: lastPeripheralKey),
              let id = UUID(uuidString: idStr) else { return false }
        let known = central.retrievePeripherals(withIdentifiers: [id])
        guard let p = known.first, p.state == .disconnected else { return false }

        central.stopScan()
        peripheral = p
        p.delegate = self
        phase = .connecting
        blePhase = phase.rawValue
        phaseDeadline = Date().addingTimeInterval(20)
        state = "重连手表…"
        lastConnectAttemptAt = Date()
        logEvent("direct connect id=\(id.uuidString.prefix(8))")
        central.connect(p, options: nil)
        return true
    }

    /// 接管 iPhone 系统已经连上的手表。锁屏/后台时 iOS 会自己把设备连上，
    /// 但不会给 App 发 didConnect；只靠扫描是永远等不到的，必须主动 retrieve。
    private func adoptConnectedPeripheral() -> Bool {
        let connected = central.retrieveConnectedPeripherals(withServices: [Self.serviceUUID])
        guard let p = connected.first, p.state == .connected else { return false }
        p.delegate = self
        peripheral = p
        tx = nil
        ctrl = nil
        collecting = false
        buffer = Data()
        phase = .discovering
        blePhase = phase.rawValue
        phaseDeadline = Date().addingTimeInterval(20)
        state = "已连接，找服务…"
        lastDataAt = Date()
        logEvent("adopt connected \(p.name ?? "nil") id=\(p.identifier.uuidString.prefix(8))")
        p.discoverServices([Self.serviceUUID])
        return true
    }

    /// 当前阶段失败：断开（如果有连接）→ 退避后重新扫描
    private func failCurrent(_ reason: String) {
        logEvent("fail: \(reason)")
        intentionalCancel = reason
        if let p = peripheral {
            central.cancelPeripheralConnection(p)
        }
        resetLinkState()
        scheduleReconnect()
    }

    private func resetLinkState() {
        peripheral = nil
        tx = nil
        ctrl = nil
        collecting = false
        buffer = Data()
        lastStatusRequestAt = Date(timeIntervalSince1970: 0)
        phase = .idle
        blePhase = phase.rawValue
    }

    private func scheduleReconnect() {
        phase = .idle
        blePhase = phase.rawValue
        state = "已断开"

        retryStep = min(retryStep + 1, 4)
        let delay = min(pow(2.0, Double(retryStep - 1)), 8.0)   // 1,2,4,8 秒
        logEvent("reconnect in \(Int(delay))s")
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            if self.phase == .idle { self.beginScan(broad: false) }
        }
    }

    // MARK: - 对外操作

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
        if let p = peripheral { central.cancelPeripheralConnection(p) }
        resetLinkState()
        state = "已断开"
        logEvent("user disconnect")
    }

    /// 用户点「重置链路」：先让手表重建 GATT/广播，再取消并重扫。
    /// 只做 iPhone 侧 cancel 不够——手表端会保留旧连接、停止广播，手机就扫不到了。
    func resetLink() {
        logEvent("user reset link")
        let sent = resetWatchLink()
        let doReset = { [weak self] in
            guard let self else { return }
            if let p = self.peripheral { self.central.cancelPeripheralConnection(p) }
            self.resetLinkState()
            self.retryStep = 0
            self.beginScan(broad: true)
        }
        if sent {
            // 给手表 0.5 秒处理 reset_ble（stop/start），再断开重扫
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: doReset)
        } else {
            doReset()
        }
    }

    func forceReconnect() {
        logEvent("user reconnect")
        if let p = peripheral { central.cancelPeripheralConnection(p) }
        resetLinkState()
        retryStep = 0
        beginScan(broad: false)
    }

    func requestStatus() {
        guard let p = peripheral, let c = ctrl else { return }
        let obj: [String: Any] = ["t": "status"]
        if let d = try? JSONSerialization.data(withJSONObject: obj),
           let s = String(data: d, encoding: .utf8) {
            p.writeValue(s.data(using: .utf8)!, for: c, type: .withResponse)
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

    /// 让手表端彻底 stop + 重建 GATT/广播（手机端「手表不广播」时用）。
    /// 注意：链路已经半死时这条写不进去，只能作为"还连着但行为异常"的修复入口。
    @discardableResult
    func resetWatchLink() -> Bool {
        guard let p = peripheral, let c = ctrl else {
            logEvent("reset_ble skipped: no link")
            return false
        }
        let json = "{\"t\":\"reset_ble\"}"
        p.writeValue(json.data(using: .utf8)!, for: c, type: .withResponse)
        logEvent("sent reset_ble")
        return true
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
        guard let d = s.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        watchName = (o["name"] as? String) ?? "JARVIS-表"
        watchBattery = (o["battery"] as? Int) ?? -1
        watchRecording = (o["recording"] as? Bool) ?? false
        watchPaused = (o["paused"] as? Bool) ?? false
        watchQueue = (o["queue"] as? Int) ?? 0
        lastStatusAt = Date()
    }

    /// 把手表问句的答复通过控制通道回给手表播报
    func sendSay(_ text: String) {
        guard let p = peripheral, let c = ctrl else { return }
        let safe = text.replacingOccurrences(of: "\"", with: "'")
        let json = "{\"t\":\"say\",\"text\":\"\(safe)\"}"
        p.writeValue(json.data(using: .utf8)!, for: c, type: .withResponse)
        bleLog.notice("say -> watch: \(safe, privacy: .public)")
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
            if s.contains("\"voiceq\"") {
                if let d = s.data(using: .utf8),
                   let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                   let ts = (o["ts"] as? NSNumber)?.int64Value {
                    pendingVoiceTs = ts
                    bleLog.notice("voiceq ts=\(ts)")
                }
                ack()
                return
            }
            if let d = s.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                bleLog.notice("meta start \(obj["name"] as? String ?? "?", privacy: .public) bytes=\(obj["bytes"] as? Int ?? -1)")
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
                let gotBytes = buffer.count
                bleLog.notice("file complete \(name, privacy: .public) bytes=\(gotBytes)")
                let wake = (fileMeta["wake"] as? Bool) ?? false
                let ts = (fileMeta["ts"] as? NSNumber)?.int64Value ?? 0
                onFile?(name, buffer, wake, ts)
                buffer = Data()
            }
        }
    }
}

// MARK: - CBCentralManagerDelegate

extension BleAudioCentral: CBCentralManagerDelegate {

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        guard let list = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral],
              let p = list.first else { return }
        // 恢复出来的外设只是"系统记得连过"，GATT 会话已失效 → 直接断掉重新连
        p.delegate = self
        self.peripheral = p
        tx = nil
        ctrl = nil
        collecting = false
        buffer = Data()
        // 2026-12-06：系统自动重连（锁屏/后台）恢复出来的外设是“已经连着”的，
        // 以前直接 cancel 会把好链路掐掉，然后 App 收不到 didConnect → 永远不订阅。
        // 现在接管它：直接发现服务并订阅。
        if p.state == .connected {
            phase = .discovering
            blePhase = phase.rawValue
            phaseDeadline = Date().addingTimeInterval(20)
            state = "已连接，找服务…"
            logEvent("willRestoreState connected -> discover")
            p.discoverServices([Self.serviceUUID])
        } else {
            phase = .connecting
            blePhase = phase.rawValue
            phaseDeadline = Date().addingTimeInterval(20)
            state = "连接手表…"
            logEvent("willRestoreState \(p.state.rawValue) -> connect")
            central.connect(p, options: nil)
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        logEvent("central state=\(central.state.rawValue)")
        switch central.state {
        case .poweredOn:
            if phase == .idle { beginScan(broad: false) }
        case .unauthorized: state = "蓝牙权限被拒（去设置里打开）"
        case .poweredOff: state = "蓝牙未开启"
        default: state = "蓝牙不可用"
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard phase == .scanning else { return }
        let hasSvc = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?
            .contains(Self.serviceUUID) ?? false
        let name = peripheral.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? ""
        guard hasSvc || name.contains("JARVIS") || name.contains("S58") else { return }
        guard peripheral.state == .disconnected else { return }

        // 明确广播 connectable=false 的设备连了也只会等 20 秒超时，直接跳过。
        let conn = (advertisementData[CBAdvertisementDataIsConnectable] as? Bool) ?? true
        if !conn {
            logEvent("skip non-connectable name=\(name)")
            return
        }

        // 同一设备 3 秒内只发起一次连接，避免重复 connect 把自己踢掉
        if let cur = self.peripheral, cur.identifier == peripheral.identifier,
           Date().timeIntervalSince(lastConnectAttemptAt) < 3 {
            return
        }

        self.peripheral = peripheral
        UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: lastPeripheralKey)
        lastConnectAttemptAt = Date()

        central.stopScan()
        phase = .connecting
        blePhase = phase.rawValue
        phaseDeadline = Date().addingTimeInterval(20)
        state = "连接手表…"
        logEvent("didDiscover name=\(peripheral.name ?? "nil") id=\(peripheral.identifier.uuidString.prefix(8)) connectable=\(conn) -> connect")
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        logEvent("didConnect p.state=\(peripheral.state.rawValue)")
        // 每次连接都当全新连接：清空句柄，重新发现
        tx = nil
        ctrl = nil
        collecting = false
        buffer = Data()
        peripheral.delegate = self

        phase = .discovering
        blePhase = phase.rawValue
        phaseDeadline = Date().addingTimeInterval(20)
        state = "已连接，找服务…"
        peripheral.discoverServices([Self.serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        let code = (error as NSError?)?.code ?? 0
        logEvent("didDisconnect code=\(code)")
        if let why = intentionalCancel {
            intentionalCancel = nil
            logEvent("self cancel: \(why)")
            return
        }
        watchBattery = -1
        watchRecording = false
        watchPaused = false
        watchQueue = 0
        lastStatusAt = nil
        if self.peripheral?.identifier == peripheral.identifier {
            resetLinkState()
        }
        scheduleReconnect()
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        logEvent("didFailToConnect code=\((error as NSError?)?.code ?? 0)")
        resetLinkState()
        scheduleReconnect()
    }
}

// MARK: - CBPeripheralDelegate

extension BleAudioCentral: CBPeripheralDelegate {

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        logEvent("didDiscoverServices err=\((error as NSError?)?.code ?? 0) n=\(peripheral.services?.count ?? 0)")
        guard error == nil,
              let svc = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
            failCurrent("service missing")
            return
        }
        phase = .subscribing
        blePhase = phase.rawValue
        phaseDeadline = Date().addingTimeInterval(20)
        peripheral.discoverCharacteristics([Self.txUUID, Self.ctrlUUID], for: svc)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                    error: Error?) {
        logEvent("didDiscoverChars err=\((error as NSError?)?.code ?? 0) n=\(service.characteristics?.count ?? 0)")
        guard error == nil else { failCurrent("chars error"); return }
        for c in service.characteristics ?? [] {
            if c.uuid == Self.txUUID { tx = c }
            if c.uuid == Self.ctrlUUID { ctrl = c }
        }
        guard let t = tx, let _ = ctrl else { failCurrent("chars missing"); return }
        guard t.properties.contains(.notify) else { failCurrent("tx no notify"); return }

        phase = .subscribing
        blePhase = phase.rawValue
        phaseDeadline = Date().addingTimeInterval(20)
        logEvent("setNotifyValue")
        peripheral.setNotifyValue(true, for: t)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        let code = (error as NSError?)?.code ?? 0
        logEvent("notifyState notifying=\(characteristic.isNotifying) err=\(code)")
        if error != nil || !characteristic.isNotifying {
            // 手机刚被唤醒/系统回收后订阅会丢：直接重连一次，比反复 setNotifyValue 可靠
            logEvent("subscribe failed -> reconnect")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.forceReconnect()
            }
            return
        }
        phase = .ready
        blePhase = phase.rawValue
        phaseDeadline = Date.distantFuture
        retryStep = 0
        lastDataAt = Date()
        state = "已连接"
        logEvent("ready")
        requestStatus()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard characteristic.uuid == Self.txUUID, let data = characteristic.value else { return }
        lastDataAt = Date()
        handle(packet: data)
    }
}
