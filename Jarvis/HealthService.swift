import Foundation
import HealthKit
import CoreMotion

/// 健康 + 运动数据
///
/// 注意：HealthKit 需要 entitlements（com.apple.developer.healthkit）。
/// 免费个人签名（Sideloadly）无法添加该能力 → 授权会返回 notDetermined/失败，
/// 这里做**优雅降级**：仍显示步数（CMPedometer 不需要 HealthKit），
/// 续费开发者账号后重新签名，HealthKit 部分自动生效。
final class HealthService: ObservableObject {
    @Published var steps: Int = -1
    @Published var heartRate: Int = -1
    @Published var sleepHours: Double = -1
    @Published var healthAvailable = HKHealthStore.isHealthDataAvailable()
    @Published var healthAuthorized = false
    @Published var note = ""

    private let store = HKHealthStore()
    private let pedometer = CMPedometer()

    func load() async {
        await loadSteps()
        await loadHealth()
    }

    private func loadSteps() async {
        guard CMPedometer.isStepCountingAvailable() else {
            await MainActor.run { self.note = "本机不支持计步" }
            return
        }
        let start = Calendar.current.startOfDay(for: Date())
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            pedometer.queryPedometerData(from: start, to: Date()) { data, _ in
                let n = data?.numberOfSteps.intValue ?? -1
                Task { @MainActor in self.steps = n }
                cont.resume()
            }
        }
    }

    private func loadHealth() async {
        guard healthAvailable else { return }
        let read: Set<HKObjectType> = [
            HKQuantityType(.stepCount),
            HKQuantityType(.heartRate),
            HKCategoryType(.sleepAnalysis),
        ]
        do {
            try await store.requestAuthorization(toShare: [], read: read)
            let ok = await MainActor.run { () -> Bool in
                let s = store.authorizationStatus(for: HKQuantityType(.heartRate))
                return s == .sharingAuthorized
            }
            await MainActor.run { self.healthAuthorized = ok }
            if ok { await fetchLatestHeartRate() }
        } catch {
            await MainActor.run {
                self.note = "健康授权失败（免费签名不支持 HealthKit，续费后可用）"
            }
        }
    }

    private func fetchLatestHeartRate() async {
        let type = HKQuantityType(.heartRate)
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
        let samples: [HKSample] = await withCheckedContinuation { cont in
            let q = HKSampleQuery(sampleType: type, predicate: nil, limit: 1,
                                  sortDescriptors: [sort]) { _, s, _ in
                cont.resume(returning: s ?? [])
            }
            store.execute(q)
        }
        if let s = samples.first as? HKQuantitySample {
            let bpm = Int(s.quantity.doubleValue(for: HKUnit.count().unitDivided(by: .minute())))
            await MainActor.run { self.heartRate = bpm }
        }
    }
}
