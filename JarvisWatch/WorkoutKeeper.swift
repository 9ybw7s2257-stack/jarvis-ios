#if os(watchOS)
import Foundation
import HealthKit

/// 用 HKWorkoutSession + HKLiveWorkoutBuilder 让手表 App 在运动期间保持常驻。
/// 骨架实现：跑步（室外），start()/stop()，deinit 兜底结束 session。
final class WorkoutKeeper: NSObject, ObservableObject {
    private let store = HKHealthStore()

    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?

    @Published var isActive = false
    @Published var heartRate: Double = 0
    @Published var errorMessage: String?

    // MARK: - 授权

    func requestAuthorization() async {
        guard HKHealthStore.isHealthDataAvailable() else { return }

        let readTypes: Set<HKObjectType> = [
            HKQuantityType(.heartRate),
            HKQuantityType(.activeEnergyBurned),
            HKQuantityType(.distanceWalkingRunning),
            HKObjectType.workoutType(),
        ]
        let shareTypes: Set<HKSampleType> = [HKObjectType.workoutType()]

        do {
            try await store.requestAuthorization(toShare: shareTypes, read: readTypes)
        } catch {
            await MainActor.run {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - 控制

    func start() {
        guard session == nil else { return }

        let configuration = HKWorkoutConfiguration()
        configuration.activityType = .running
        configuration.locationType = .outdoor

        do {
            let session = try HKWorkoutSession(healthStore: store, configuration: configuration)
            let builder = session.associatedWorkoutBuilder()
            builder.dataSource = HKLiveWorkoutDataSource(
                healthStore: store,
                workoutConfiguration: configuration
            )

            session.delegate = self
            builder.delegate = self

            let startDate = Date()
            session.startActivity(with: startDate)
            builder.beginCollection(withStart: startDate) { [weak self] success, error in
                guard !success else { return }
                DispatchQueue.main.async {
                    self?.errorMessage = error?.localizedDescription ?? "开始记录失败"
                }
            }

            self.session = session
            self.builder = builder

            DispatchQueue.main.async {
                self.isActive = true
                self.heartRate = 0
                self.errorMessage = nil
            }
        } catch {
            DispatchQueue.main.async {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func stop() {
        session?.end()
    }

    /// 崩溃安全兜底：对象释放时结束 session。
    /// （真正崩溃时进程被杀，系统也会回收 workout session。）
    deinit {
        session?.end()
    }
}

// MARK: - HKWorkoutSessionDelegate

extension WorkoutKeeper: HKWorkoutSessionDelegate {
    func workoutSession(
        _ workoutSession: HKWorkoutSession,
        didChangeTo toState: HKWorkoutSessionState,
        from fromState: HKWorkoutSessionState,
        date: Date
    ) {
        guard toState == .ended else { return }

        builder?.endCollection(withEnd: date) { [weak self] _, _ in
            self?.builder?.finishWorkout { [weak self] _, _ in
                DispatchQueue.main.async {
                    self?.session = nil
                    self?.builder = nil
                    self?.isActive = false
                    self?.heartRate = 0
                }
            }
        }
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        DispatchQueue.main.async {
            self.errorMessage = error.localizedDescription
            self.isActive = false
            self.session = nil
            self.builder = nil
        }
    }
}

// MARK: - HKLiveWorkoutBuilderDelegate

extension WorkoutKeeper: HKLiveWorkoutBuilderDelegate {
    func workoutBuilder(
        _ workoutBuilder: HKLiveWorkoutBuilder,
        didCollectDataOf collectedTypes: Set<HKSampleType>
    ) {
        guard let heartRateType = HKObjectType.quantityType(forIdentifier: .heartRate),
              collectedTypes.contains(heartRateType),
              let statistics = workoutBuilder.statistics(for: heartRateType),
              let mostRecent = statistics.mostRecentQuantity() else { return }

        let bpm = mostRecent.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
        DispatchQueue.main.async {
            self.heartRate = bpm
        }
    }

    func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {
        // 占位：可在此处理暂停/恢复等事件
    }
}

#endif
