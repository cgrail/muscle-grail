import Foundation
import SwiftData
import Testing
@testable import Core

/// The iPhone and the watch, each with its own store: what they hand each other over Bluetooth. `WCSession` itself is
/// checked by acceptance test M.
@MainActor struct WatchLinkTests {
    let phoneStore = try! Store.makeContainer(inMemory: true)
    let watchStore = try! Store.makeContainer(inMemory: true)
    var phone: ModelContext { phoneStore.mainContext }
    var watch: ModelContext { watchStore.mainContext }

    /// A Bench plan made on the phone, which the watch has from the `Watch` zone. Returns the watch's.
    func plan() throws -> Plan {
        makePlan(phone, "Bench")
        try watch.applyWatchPlans(phone.watchPlans())
        return try #require(watch.fetch(FetchDescriptor<Plan>()).first)
    }

    /// A workout on the watch, with a set of Bench at 60 kg for each of `reps`.
    @discardableResult
    func train(_ reps: Int...) throws -> Workout {
        let workout = try watch.startWorkout(plan())
        for rep in reps { watch.log("Bench", reps: rep, weightKg: 60, in: workout) }
        return workout
    }

    /// Hands the watch's training to the phone, as the link does.
    func link() throws {
        try phone.receiveLinked(watch.linkOutgoing(after: .distantPast))
    }

    /// The phone's history: each workout's reps of Bench, newest first.
    func phoneHistory() throws -> [[Int]] {
        try phone.fetch(Workout.history).map { $0.sets(of: "Bench").map(\.reps) }
    }

    /// The descriptions the phone hands over, received on the watch.
    func handDetails() throws {
        try watch.receiveDetails(phone.watchDetails(phone.watchPlans()))
    }

    @Test func onlyTrainingGoesOver() throws {
        let plan = makePlan(phone, "Bench")
        phone.log("Bench", reps: 10, weightKg: 60, in: phone.startWorkout(plan))
        #expect(try phone.linkOutgoing(after: .distantPast).map { "\($0.change)".prefix { $0 != "(" } } == ["startWorkout", "logSet"])
    }

    @Test func onlyWhatCameAfterTheLastSendGoesOver() throws {
        let workout = try train(10)
        let sent = try #require(watch.linkOutgoing(after: .distantPast).last).date
        watch.log("Bench", reps: 8, weightKg: 60, in: workout)
        #expect(try watch.linkOutgoing(after: sent).count == 1)
    }

    @Test func aWatchSetShowsOnThePhoneRightAway() throws {
        try train(8)
        try link()
        #expect(try phoneHistory() == [[8]])
    }

    @Test func aChangeThatIsHereAlreadyIsLeftOut() throws {
        try train(8)
        try link()
        try link()
        #expect(try phone.fetchCount(FetchDescriptor<LoggedSet>()) == 1)
    }

    @Test func theUsersDescriptionReachesTheWatch() throws {
        makePlan(phone, "Bench")
        phone.editExercise("Bench", details: "Elbows in")
        try handDetails()
        #expect(watch.catalogEntry("Bench")?.details == "Elbows in")
    }

    @Test func onlyThePlannedExercisesDescriptionsGo() throws {
        makePlan(phone, "Bench")
        phone.editExercise("Squat", details: "Knees out")
        #expect(try phone.watchDetails(phone.watchPlans()).isEmpty)
    }

    @Test func aDescriptionTheUserRemovedGoes() throws {
        makePlan(phone, "Bench")
        phone.editExercise("Bench", details: "Elbows in")
        try handDetails()
        phone.editExercise("Bench", details: "")
        try handDetails()
        #expect(watch.catalogEntry("Bench")?.details == "")
    }

    @Test func theUsersPhotoReachesTheWatch() throws {
        makePlan(phone, "Bench")
        phone.setPhoto("Bench", to: testPhoto())
        let photo = try #require(phone.watchPhotos(phone.watchPlans())["Bench"])
        try watch.receivePhoto(photo, of: "Bench")
        #expect(watch.catalogEntry("Bench")?.photo == photo)
    }
}
