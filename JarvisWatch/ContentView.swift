import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var connectivity: Connectivity
    @EnvironmentObject private var workoutKeeper: WorkoutKeeper

    @State private var recording = false
    @State private var isHoldingToTalk = false

    private var workoutBinding: Binding<Bool> {
        Binding(
            get: { workoutKeeper.isActive },
            set: { newValue in
                if newValue {
                    workoutKeeper.start()
                } else {
                    workoutKeeper.stop()
                }
            }
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                todoSection

                Divider()

                Toggle("录音", isOn: $recording)
                Toggle("运动常驻", isOn: workoutBinding)

                if workoutKeeper.isActive {
                    Text("心率 \(Int(workoutKeeper.heartRate)) bpm")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if let error = workoutKeeper.errorMessage {
                    Text(error)
                        .font(.caption2)
                        .foregroundStyle(.red)
                }

                Text("上次同步：\(lastSyncText)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 2)
        }
        .safeAreaInset(edge: .bottom) {
            talkButton
        }
        .onAppear {
            connectivity.requestTodos()
        }
    }

    // MARK: - 今日待办

    private var todoSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("今日待办")
                .font(.headline)

            if connectivity.todos.isEmpty {
                Text("等手机同步")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(connectivity.todos, id: \.self) { todo in
                    Text("• \(todo)")
                        .font(.body)
                }
            }
        }
    }

    // MARK: - 按住说话（占位）

    private var talkButton: some View {
        Button {
            // 占位：真实实现应在按住时开始录音，松开后调用 connectivity.sendAudio(url:)
        } label: {
            Label(isHoldingToTalk ? "松开发送（占位）" : "按住说话", systemImage: "mic.fill")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    isHoldingToTalk = true
                }
                .onEnded { _ in
                    isHoldingToTalk = false
                }
        )
    }

    // MARK: - 文案

    private var lastSyncText: String {
        guard let last = connectivity.lastSync else { return "尚未同步" }
        return last.formatted(date: .omitted, time: .shortened)
    }
}

#Preview {
    ContentView()
        .environmentObject(Connectivity())
        .environmentObject(WorkoutKeeper())
}
