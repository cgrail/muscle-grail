import Foundation
import SwiftData

// Training: works on every app version and never asks for an update (see `Change`).
public extension ModelContext {
    /// Whether a workout is running. Only one may run at a time, so the apps start no plan until it's finished.
    /// `startWorkout` itself doesn't refuse: two offline devices can each start one, and both must apply.
    var isTraining: Bool { ((try? fetchCount(Workout.unfinished)) ?? 0) > 0 }

    /// Starts a workout of `plan` now. The apps start one with its first set (`started`), not when a plan is picked.
    func startWorkout(_ plan: Plan) -> Workout {
        let id = UUID()
        record(.startWorkout(id: id, plan: plan.id, start: .now))
        try? save()
        return workout(id)!
    }

    /// Logs a set: reps at a weight, or for cardio a duration (seconds) and a distance.
    @discardableResult
    func log(_ exerciseID: String, reps: Int, weightKg: Double, duration: TimeInterval = 0, distanceKm: Double = 0, in workout: Workout) -> LoggedSet {
        let id = UUID()
        record(.logSet(id: id, workout: workout.id, exerciseID: exerciseID, reps: reps, weightKg: weightKg, date: .now,
                       duration: duration, distanceKm: distanceKm))
        try? save() // save right away: the watch app can be killed between sets
        return loggedSet(id)!
    }

    /// The workout to log `item` in: `workout`, or, at the first set, a new one of the item's plan. Picking a plan records
    /// nothing, so until a set is logged no device shows the workout running and History has none.
    func started(_ workout: Workout?, for item: PlanItem) -> Workout? {
        workout ?? item.plan.map { startWorkout($0) }
    }

    /// Ticks off the next set as prefilled (`nextSet`), from the workout list. An exercise with all its sets done stays as it is.
    /// Returns the workout, which the first set starts (`started`).
    @discardableResult
    func tick(_ item: PlanItem, in workout: Workout?) -> Workout? {
        guard (workout?.sets(of: item.exerciseID).count ?? 0) < item.targetSets, let workout = started(workout, for: item) else { return workout }
        let (reps, weightKg) = nextSet(for: item, in: workout)
        let cardio = nextCardio(for: item, in: workout)
        log(item.exerciseID, reps: reps, weightKg: weightKg, duration: cardio.duration, distanceKm: cardio.distanceKm, in: workout)
        return workout
    }

    /// Ticks off an exercise in one go: logs its remaining sets with the same reps and weight, or duration and distance.
    /// Returns the workout, which the first set starts (`started`).
    @discardableResult
    func logRemaining(of item: PlanItem, in workout: Workout?, reps: Int, weightKg: Double,
                      duration: TimeInterval = 0, distanceKm: Double = 0) -> Workout? {
        let remaining = item.targetSets - (workout?.sets(of: item.exerciseID).count ?? 0)
        guard remaining > 0, let workout = started(workout, for: item) else { return workout }
        for _ in 0..<remaining {
            log(item.exerciseID, reps: reps, weightKg: weightKg, duration: duration, distanceKm: distanceKm, in: workout)
        }
        return workout
    }

    /// The undo for `log`: logged sets are never edited, only deleted.
    func undo(_ set: LoggedSet) {
        record(.deleteSet(id: set.id))
        try? save()
    }

    /// A workout finishes once: finished on the other device already, it keeps that end.
    func finish(_ workout: Workout) {
        guard workout.end == nil else { return }
        record(.finishWorkout(id: workout.id, end: .now))
        try? save()
    }

    /// Only the device that ran the workout saves it to Health, then stores its id here.
    func savedToHealth(_ workout: Workout, as healthKitID: UUID) {
        record(.savedToHealth(workout: workout.id, healthKitID: healthKitID))
        try? save()
    }

    func deleteWorkout(_ workout: Workout) {
        record(.deleteWorkout(id: workout.id))
    }

    /// Sets of the most recent earlier workout that included `exerciseID`, in the order they were done.
    func lastSets(of exerciseID: String, excluding current: Workout?) -> [LoggedSet] {
        let descriptor = FetchDescriptor<LoggedSet>(
            predicate: #Predicate { $0.exerciseID == exerciseID },
            sortBy: [SortDescriptor(\.date, order: .reverse)]
        )
        let earlier = ((try? fetch(descriptor)) ?? []).filter { $0.workout != nil && $0.workout != current }
        guard let last = earlier.first?.workout else { return [] }
        return earlier.filter { $0.workout == last }.reversed()
    }

    /// Prefill for the next set: repeat the set just done, else the first set of last time, else the plan.
    func nextSet(for item: PlanItem, in workout: Workout?) -> (reps: Int, weightKg: Double) {
        guard let set = prefill(for: item, in: workout) else { return (item.targetReps, item.targetWeightKg) }
        return (set.reps, set.weightKg)
    }

    /// `nextSet` for cardio: the duration (seconds) and distance of the set just done, else of the first set of last time,
    /// else the plan's. A set of reps from before the exercise was cardio doesn't count.
    func nextCardio(for item: PlanItem, in workout: Workout?) -> (duration: TimeInterval, distanceKm: Double) {
        guard item.isCardio, let set = prefill(for: item, in: workout), set.isCardio else { return (item.targetDuration, item.targetDistanceKm) }
        return (set.duration, set.distanceKm)
    }

    private func prefill(for item: PlanItem, in workout: Workout?) -> LoggedSet? {
        workout?.sets(of: item.exerciseID).last ?? lastSets(of: item.exerciseID, excluding: workout).first
    }
}
