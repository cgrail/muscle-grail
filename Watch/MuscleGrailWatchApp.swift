import Core
import SwiftData
import SwiftUI
import WidgetKit

@main
struct MuscleGrailWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase
    @State private var store: OpenStore
    @State private var path = NavigationPath()
    @State private var showingActivity = false

    init() {
        _ = SyncMonitor.shared // counts what waits to go up
        try? Store.deleteLocalCopy() // the store the watch mirrored from iCloud before it kept its own
        let store = OpenStore {
            do {
                return try Store.makeContainer(local: true)
            } catch {
                // A model it can't read: the plans come again; a workout not up yet would go, as with Download again.
                try Store.deleteLocalCopy(local: true)
                return try Store.makeContainer(local: true)
            }
        }
        _store = State(initialValue: store)
        if let container = store.container {
            WatchLinkSession.start(container)
            WatchSync.start(container)
        }
        #if targetEnvironment(simulator)
        if let container = store.container { SampleData.addIfAsked(to: container.mainContext) }
        #endif
        Self.observeSteps()
    }

    static func observeSteps() {
        Health.observeSteps {
            WidgetCenter.shared.reloadAllTimelines() // new steps for the complication
            await WatchSync.current?.sync()
        }
    }

    var body: some Scene {
        WindowGroup {
            if let container = store.container {
                NavigationStack(path: $path) {
                    WorkoutPicker { path = NavigationPath([$0]) } onStart: { path = NavigationPath([$0]) }
                        .navigationDestination(for: Workout.self) { WatchWorkoutView(plan: $0.plan, workout: $0) }
                        .navigationDestination(for: Plan.self) { WatchWorkoutView(plan: $0, workout: nil) }
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                NavigationLink { InfoView() } label: { Label("Info", systemImage: "info.circle") }
                            }
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Activity", systemImage: "figure.walk") { showingActivity = true }
                            }
                        }
                }
                // New plans wait while one is open: a view can't lose its plan.
                .onChange(of: path.isEmpty) { _, isEmpty in WatchSync.planOpen = !isEmpty }
                .onChange(of: phase, initial: true) { _, phase in
                    if phase == .active { Task { await WatchSync.current?.sync() } }
                }
                // A sheet, so the complication opens it over a running workout too.
                .sheet(isPresented: $showingActivity) { NavigationStack { ActivityView() } }
                .onOpenURL { _ in showingActivity = true } // the complication's link, the only one
                .task {
                    await Health.requestAuthorization()
                    Self.observeSteps()
                }
                .modelContainer(container)
            } else {
                UnreadableStore(store)
            }
        }
        // The iPhone's sets and finishes, over Bluetooth: the wake lasts until they are in the store.
        .backgroundTask(.watchConnectivity) { await WatchLinkSession.current?.settle() }
    }
}
