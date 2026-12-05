import SwiftUI

@main
struct JarvisWatchApp: App {
    @StateObject private var connectivity = Connectivity()
    @StateObject private var workoutKeeper = WorkoutKeeper()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(connectivity)
                .environmentObject(workoutKeeper)
        }
    }
}
