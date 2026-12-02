import Foundation
import SwiftData
import Testing
@testable import Core

/// Cardio: exercises done for a time and a distance instead of reps at a weight.
@MainActor struct CardioTests {
    let container = try! Store.makeContainer(inMemory: true)
    var context: ModelContext { container.mainContext }

    /// A plan with the elliptical trainer at 1 × 15 min and 3 km.
    @discardableResult
    func elliptical() -> PlanItem {
        let item = makePlan(context, "elliptical-trainer").sortedItems[0]
        context.setTargets(item, sets: 1, duration: 900, distanceKm: 3)
        return item
    }

    @Test func anExerciseWithADurationOrDistanceIsCardio() {
        let item = makePlan(context, "Bench").sortedItems[0]
        #expect(!item.isCardio)
        context.setTargets(item, distanceKm: 3)
        #expect(item.isCardio)
    }

    @Test func cardioTextLeavesOutWhatIsZero() {
        #expect(cardioText(duration: 900, distanceKm: 3) == "\(minutesText(900)) · \(kmText(3))")
        #expect(cardioText(duration: 0, distanceKm: 3) == kmText(3))
        #expect(minutesText(900).hasPrefix("15") && kmText(2.5).hasPrefix("2"))
    }

    @Test func aCardioSetReadsAsItsTimeAndDistance() {
        let workout = context.startWorkout(elliptical().plan!)
        let set = context.log("elliptical-trainer", reps: 0, weightKg: 0, duration: 900, distanceKm: 3, in: workout)
        #expect(set.text(in: .kg) == cardioText(duration: 900, distanceKm: 3))
        #expect(context.log("Bench", reps: 8, weightKg: 60, in: workout).text(in: .kg) == "8 × \(WeightUnit.kg.format(60))")
    }

    @Test func cardioTargetsReadAsSetsTimesMinutes() {
        #expect(elliptical().targetsText == "1 × \(minutesText(900))")
    }

    @Test func cardioStartsFromThePlan() {
        let item = elliptical()
        #expect(context.nextCardio(for: item, in: nil) == (900, 3))
    }

    @Test func cardioRepeatsTheLastTime() {
        let item = elliptical()
        let workout = context.startWorkout(item.plan!)
        context.log(item.exerciseID, reps: 0, weightKg: 0, duration: 1200, distanceKm: 4, in: workout)
        #expect(context.nextCardio(for: item, in: workout) == (1200, 4))
    }

    @Test func aSetOfRepsFromBeforeDoesNotPrefillCardio() {
        let item = elliptical()
        context.log(item.exerciseID, reps: 10, weightKg: 0, in: context.startWorkout(item.plan!))
        #expect(context.nextCardio(for: item, in: nil) == (900, 3))
    }

    @Test func tickingOffCardioLogsItsTimeAndDistance() throws {
        let item = elliptical()
        let workout = try #require(context.tick(item, in: nil))
        #expect(workout.sets(of: item.exerciseID).map { [$0.duration, $0.distanceKm] } == [[900, 3]])
    }

    @Test func logAllLogsTheRemainingCardio() {
        let item = elliptical()
        context.setTargets(item, sets: 2)
        let workout = context.logRemaining(of: item, in: nil, reps: 0, weightKg: 0, duration: 600, distanceKm: 2)
        #expect(workout?.sets(of: item.exerciseID).map(\.duration) == [600, 600])
    }

    @Test func aCatalogCardioExerciseStartsAtOneSetOfTenMinutes() {
        let item = context.addNew("elliptical-trainer", to: makePlan(context), defaults: (3, 11))
        #expect((item.targetSets, item.targetDuration) == (1, 600))
    }

    @Test func aDuplicateKeepsCardioTargets() {
        let copy = context.duplicate(elliptical().plan!)
        #expect(copy.sortedItems.map { [$0.targetDuration, $0.targetDistanceKm] } == [[900, 3]])
    }

    @Test func mergingAnExerciseKeepsItsCardioSets() {
        let item = elliptical()
        context.log(item.exerciseID, reps: 0, weightKg: 0, duration: 900, distanceKm: 3, in: context.startWorkout(item.plan!))
        context.mergeSets(item.exerciseID, into: "stationary-bike")
        #expect(context.lastSet(of: "stationary-bike").map { [$0.duration, $0.distanceKm] } == [900, 3])
    }

    @Test func aCardioTargetChangeSaysItsTimeAndDistance() throws {
        elliptical()
        let text = String(localized: "Set \(context.exerciseName("elliptical-trainer")) to \(1) × \(cardioText(duration: 900, distanceKm: 3))", bundle: .module)
        #expect(try history(container).first?.text == text)
    }

    /// The elliptical trainer at 1 × 15 min and 3 km, then renamed and changed to 30 min and 6 km: two entries of the history.
    func changedElliptical() -> PlanItem {
        let item = elliptical()
        context.rename(item.plan!, to: "Cardio") // else the second edit joins the first one's entry
        context.setTargets(item, duration: 1800, distanceKm: 6)
        return item
    }

    @Test func undoingACardioTargetChangeBringsBackTheOnesBefore() throws {
        let item = changedElliptical()
        context.undo(try #require(history(container).first))
        #expect((item.targetDuration, item.targetDistanceKm) == (900, 3))
    }

    @Test func restoringAPlanBringsBackItsCardioTargets() throws {
        let item = changedElliptical()
        context.restore(try #require(history(container, of: item.plan!).first { $0.canRestore && $0.text.contains("×") }))
        #expect((item.targetDuration, item.targetDistanceKm) == (900, 3))
    }
}
