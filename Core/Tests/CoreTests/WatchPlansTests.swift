import Foundation
import SwiftData
import Testing
@testable import Core

/// The `Watch` zone's plans: what the iPhone or the Mac puts in, and how the watch's store follows. CloudKit itself is
/// checked by acceptance tests A, B, N and O.
@MainActor struct WatchPlansTests {
    let phoneStore = try! Store.makeContainer(inMemory: true)
    let watchStore = try! Store.makeContainer(inMemory: true)
    var phone: ModelContext { phoneStore.mainContext }
    var watch: ModelContext { watchStore.mainContext }

    /// The phone's plans reach the watch, packed as they travel. Returns the workouts the watch let go of.
    @discardableResult
    func sync() throws -> [UUID] {
        try watch.applyWatchPlans(#require(WatchPlans(packed: phone.watchPlans().packed)))
    }

    /// A finished workout on the phone, with a set at 60 kg for each of `reps`.
    func phoneTrains(_ plan: Plan, _ exercise: String, reps: Int...) {
        let workout = phone.startWorkout(plan)
        for rep in reps { phone.log(exercise, reps: rep, weightKg: 60, in: workout) }
        phone.finish(workout)
    }

    /// A finished workout on the watch, with a set of Bench at 60 kg. Returns its id: the model may go.
    func watchTrains() throws -> UUID {
        let workout = watch.startWorkout(try #require(watch.fetch(FetchDescriptor<Plan>()).first))
        watch.log("Bench", reps: 8, weightKg: 60, in: workout)
        watch.finish(workout)
        return workout.id
    }

    /// The plans and their exercises, as `snapshot` has them.
    func plans(_ context: ModelContext) throws -> [String] {
        try snapshot(context).filter { $0.hasPrefix("plan ") || $0.hasPrefix("item ") }
    }

    func item(_ exerciseID: String) throws -> PlanItem {
        try #require(watch.fetch(FetchDescriptor<PlanItem>()).first { $0.exerciseID == exerciseID })
    }

    @Test func plansReachTheWatch() throws {
        let plan = makePlan(phone, "Bench", "Curl")
        phone.setTargets(plan.sortedItems[0], sets: 4, reps: 8, weightKg: 60)
        phone.record(.setPicture(id: plan.id, picture: "squatzilla"))
        try sync()
        #expect(try plans(watch) == plans(phone))
    }

    @Test func cardioTargetsAndTheLastCardioSetReachTheWatch() throws {
        let plan = makePlan(phone, "elliptical-trainer")
        phone.setTargets(plan.sortedItems[0], sets: 1, duration: 900, distanceKm: 3)
        let workout = phone.startWorkout(plan)
        phone.log("elliptical-trainer", reps: 0, weightKg: 0, duration: 1200, distanceKm: 4, in: workout)
        phone.finish(workout)
        try sync()
        let item = try item("elliptical-trainer")
        #expect((item.targetDuration, item.targetDistanceKm) == (900, 3))
        #expect(watch.nextCardio(for: item, in: nil) == (1200, 4))
    }

    @Test func aRenamedPlanChangesInPlace() throws {
        let plan = makePlan(phone, "Bench")
        try sync()
        let mine = try #require(watch.fetch(FetchDescriptor<Plan>()).first)
        phone.rename(plan, to: "Push")
        try sync()
        #expect(mine.name == "Push")
    }

    @Test func aPlanGoneFromThePhoneGoesFromTheWatch() throws {
        let plan = makePlan(phone, "Bench")
        makePlan(phone, "Squat")
        try sync()
        phone.record(.deletePlan(id: plan.id))
        try sync()
        #expect(try plans(watch) == plans(phone))
    }

    @Test func anExerciseGoneFromThePhoneGoesFromTheWatch() throws {
        let plan = makePlan(phone, "Bench", "Curl")
        try sync()
        phone.deleteExercise(plan.sortedItems[0])
        try sync()
        #expect(try watch.fetch(FetchDescriptor<PlanItem>()).map(\.exerciseID) == ["Curl"])
    }

    @Test func thePartnersOwnExerciseStaysTheirs() throws {
        let plan = makePlan(phone, "Bench")
        phone.record(.setOwner(id: plan.sortedItems[0].id, own: .theirs))
        try sync()
        #expect(try item("Bench").ownedBy == .partner)
    }

    @Test func thePlanDueNextComesFirst() throws {
        let bench = makePlan(phone, "Bench"), squat = makePlan(phone, "Squat")
        phoneTrains(squat, "Squat", reps: 5)
        phoneTrains(bench, "Bench", reps: 8)
        try sync()
        #expect(try trainingOrder(watch.fetch(FetchDescriptor<Plan>())).map(\.id) == [squat.id, bench.id])
    }

    @Test func anExercisePrefillsTheFirstSetOfItsLastTime() throws {
        let plan = makePlan(phone, "Bench", "Curl")
        phoneTrains(plan, "Bench", reps: 8, 6)
        phoneTrains(plan, "Curl", reps: 12) // the plan's last workout skipped Bench
        try sync()
        #expect(try watch.nextSet(for: item("Bench"), in: nil) == (8, 60))
    }

    @Test func theWatchKeepsNoHistory() throws {
        let plan = makePlan(phone, "Bench")
        for reps in [10, 9, 8] { phoneTrains(plan, "Bench", reps: reps, reps) }
        try sync()
        #expect(try watch.fetchCount(FetchDescriptor<LoggedSet>()) == 1)
    }

    @Test func aWorkoutRunningOnThePhoneStaysThere() throws {
        let plan = makePlan(phone, "Bench")
        phone.log("Bench", reps: 8, weightKg: 60, in: phone.startWorkout(plan))
        try sync()
        #expect(!watch.isTraining)
    }

    @Test func theUsersExerciseComesWithItsNameAndUnit() throws {
        let id = phone.createExercise(named: "Cable fly")
        phone.add(id, to: makePlan(phone))
        phone.setUnit(id, to: .lb)
        try sync()
        #expect(watch.exerciseName(id) == "Cable fly")
        #expect(watch.weightUnit(of: id) == .lb)
    }

    @Test func anExerciseLeavingThePlansTakesItsNameAndUnit() throws {
        let plan = makePlan(phone, "Bench")
        phone.editExercise("Bench", name: "Bankdrücken")
        phone.setUnit("Bench", to: .lb)
        try sync()
        phone.deleteExercise(plan.sortedItems[0])
        try sync()
        #expect(watch.catalogEntry("Bench").map { [$0.name, $0.unit] } == ["", ""])
    }

    @Test func theWatchLetsGoOfAWorkoutThePhoneHasFinished() throws {
        makePlan(phone, "Bench")
        try sync()
        let workout = try watchTrains()
        try phone.receiveLinked(watch.workoutChanges()[workout] ?? [])
        #expect(try sync() == [workout])
        #expect(try watch.workoutChanges().isEmpty)
    }

    @Test func aWorkoutThePhoneLacksStays() throws {
        makePlan(phone, "Bench")
        try sync()
        let workout = try watchTrains()
        try sync()
        #expect(try watch.workoutChanges().keys.contains(workout))
    }

    @Test func aWorkoutLetGoOfStillPrefills() throws {
        makePlan(phone, "Bench")
        try sync()
        let workout = try watchTrains()
        try phone.receiveLinked(watch.workoutChanges()[workout] ?? [])
        try sync()
        #expect(try watch.nextSet(for: item("Bench"), in: nil) == (8, 60))
    }

    @Test func aRunningWorkoutKeepsItsPlan() throws {
        let plan = makePlan(phone, "Bench")
        try sync()
        let workout = watch.startWorkout(try #require(watch.fetch(FetchDescriptor<Plan>()).first))
        phone.rename(plan, to: "Push")
        try sync()
        #expect(workout.plan?.name == "Push")
    }

    @Test func aWorkoutsChangesGoTogether() throws {
        let workout = watch.startWorkout(makePlan(watch, "Bench"))
        watch.undo(watch.log("Bench", reps: 8, weightKg: 60, in: workout))
        watch.finish(workout)
        #expect(try watch.workoutChanges()[workout.id]?.count == 4)
    }

    @Test func theSameStoreBuildsTheSamePlans() throws {
        makePlan(phone, "Bench", "Curl")
        #expect(try phone.watchPlans(now: .now).content == phone.watchPlans(now: .distantFuture).content)
    }

    @Test func dataThatIsNoPlansReadsAsNone() {
        #expect(WatchPlans(packed: Data("plans".utf8)) == nil)
    }

    /// 15 plans of 10 exercises each, none in another plan, each trained: more than anyone keeps.
    @Test func plansStayUnder10KB() throws {
        for number in 0..<15 {
            let plan = makePlan(phone)
            for exercise in 0..<10 { phone.add("exercise-\(number)-\(exercise)", to: plan) }
            let workout = phone.startWorkout(plan)
            for item in plan.sortedItems { phone.log(item.exerciseID, reps: 10, weightKg: 42.5, in: workout) }
            phone.finish(workout)
        }
        #expect(try phone.watchPlans().packed.count < 10_240)
    }
}

struct WatchRecordsTests {
    @Test func thePlansTravelInTheirRecord() {
        var plans = WatchPlans()
        plans.names = ["Bench": "Bankdrücken"]
        #expect(WatchRecords.plans(from: WatchRecords.plans(plans)) == plans)
    }

    @Test func aWorkoutsChangesTravelInItsRecord() {
        let changes = [LinkedChange(id: UUID(), date: .now, change: .finishWorkout(id: UUID(), end: .now))]
        #expect(WatchRecords.changes(from: WatchRecords.workout(UUID(), changes: changes)) == changes)
    }

    @Test func eachRecordTypeKeepsItsDataInAFieldOfItsOwn() {
        let fields = [WatchRecords.plans(WatchPlans()), WatchRecords.workout(UUID(), changes: [])].map { $0.allKeys() }
        #expect(fields == [["plans"], ["changes"]])
    }

    @Test func theZonesPushesWakeSilently() {
        #expect(WatchRecords.subscription.notificationInfo?.shouldSendContentAvailable == true)
    }

    @Test func anotherPushIsNotTheZones() {
        #expect(!WatchRecords.isZonePush([:]))
    }
}
