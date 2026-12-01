import Foundation
import SwiftData
import Testing
@testable import Core

/// CloudKit and Bluetooth don't run under `swift test`. The Mac and the iPhone share one store file, which stands in for
/// SwiftData syncing them; the watch has a store of its own and gets only what the `Watch` zone carries, packed as in its
/// records: the plans as the iPhone builds them, and the workouts the watch ran. Real sync is acceptance tests A–C and M–O
/// in PLAN.md.
@MainActor struct SyncTests {
    @Test func watchWorkoutLoggedOfflineReachesThePhone() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func device() throws -> ModelContainer { try Store.makeContainer(url: folder.appending(path: "store")) }

        let mac = try device()
        makePlan(mac.mainContext, "Bench")
        try mac.mainContext.save() // the Mac autosaves

        let phoneStore = try device()
        let phone = phoneStore.mainContext
        let phonePlan = try #require(phone.fetch(FetchDescriptor<Plan>()).first)
        let lastWeek = phone.startWorkout(phonePlan)
        phone.log("Bench", reps: 10, weightKg: 55, in: lastWeek)
        phone.finish(lastWeek)

        let watchStore = try Store.makeContainer(inMemory: true)
        let watch = watchStore.mainContext
        func plansFromTheZone() throws {
            try watch.applyWatchPlans(#require(WatchRecords.plans(from: WatchRecords.plans(phone.watchPlans()))))
        }
        try plansFromTheZone()
        let watchItem = try #require(watch.fetch(FetchDescriptor<Plan>()).first?.sortedItems.first)
        #expect(watch.nextSet(for: watchItem, in: nil) == (10, 55))

        let today = try watch.startWorkout(#require(watchItem.plan))
        watch.log("Bench", reps: 8, weightKg: 60, in: today)
        watch.log("Bench", reps: 6, weightKg: 60, in: today)
        watch.finish(today)
        for (id, changes) in try watch.workoutChanges() {
            try phone.receiveLinked(WatchRecords.changes(from: WatchRecords.workout(id, changes: changes)))
        }

        let history = try phone.fetch(Workout.history)
        #expect(history.map { $0.sets(of: "Bench").map(\.reps) } == [[8, 6], [10]])
        let next = phone.startWorkout(phonePlan)
        #expect(phone.nextSet(for: phonePlan.sortedItems[0], in: next) == (8, 60))

        try plansFromTheZone()
        #expect(try watch.workoutChanges().isEmpty) // the iPhone has it: the watch let go
        #expect(watch.nextSet(for: watchItem, in: nil) == (8, 60))
    }
}
