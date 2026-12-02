import Foundation
import SwiftData
import SwiftUI

/// Plans and their exercises keep their position in `order`, since CloudKit has no ordered relationships.
public protocol Ordered: AnyObject {
    var id: UUID { get }
    var order: Int { get set }
}

extension Plan: Ordered {}
extension PlanItem: Ordered {}

// Plan editing: every function records a `Change`, so nothing edits a model directly.
// Changing a plan's exercises renames it funnily for what it trains, unless you typed its name (`nameFunnily`).
public extension ModelContext {
    /// A new plan at the end of the list.
    @discardableResult
    func addPlan(id: UUID = UUID()) -> Plan {
        let last = ((try? fetch(FetchDescriptor<Plan>())) ?? []).map(\.order).max() ?? -1
        record(.addPlan(id: id, name: String(localized: "New plan", bundle: .module), order: last + 1))
        return plan(id)!
    }

    func rename(_ plan: Plan, to name: String) {
        record(.renamePlan(id: plan.id, name: name))
    }

    func deletePlan(_ plan: Plan) {
        record(.deletePlan(id: plan.id))
    }

    /// A copy of `plan` at the end of the list, with its picture and the exercises you train in it at their targets.
    /// It isn't shared, so the training partner's own stay out.
    @discardableResult
    func duplicate(_ plan: Plan) -> Plan {
        let copy = addPlan()
        rename(copy, to: String(localized: "\(plan.title) copy", bundle: .module))
        if !plan.picture.isEmpty { record(.setPicture(id: copy.id, picture: plan.picture)) }
        for item in plan.trainedItems { copyTargets(of: item, to: add(item.exerciseID, to: copy)) }
        return copy
    }

    /// Appends the catalog exercise `exerciseID` to the end of `plan`: for both, or in a shared plan one person's own.
    @discardableResult
    func add(_ exerciseID: String, to plan: Plan, own: Own? = nil) -> PlanItem {
        let id = UUID()
        record(.addExercise(id: id, plan: plan.id, exerciseID: exerciseID, order: (plan.sortedItems.last?.order ?? -1) + 1, own: own))
        return item(id)!
    }

    /// Appends `exerciseID` like `add`, at the sets and reps every new exercise starts with (`targetDefaults`), or for one
    /// the catalog calls cardio, one set of 10 minutes.
    @discardableResult
    func addNew(_ exerciseID: String, to plan: Plan, own: Own? = nil, defaults: (sets: Int, reps: Int) = targetDefaults()) -> PlanItem {
        let item = add(exerciseID, to: plan, own: own)
        if CatalogExercise.byID[exerciseID]?.category == "cardio" {
            setTargets(item, sets: 1, reps: defaults.reps, duration: 10 * 60)
        } else {
            setTargets(item, sets: defaults.sets, reps: defaults.reps)
        }
        nameFunnily(plan)
        return item
    }

    /// Makes an exercise of a shared plan for both, or your own; the training partner then has it as theirs.
    func setForBoth(_ item: PlanItem, _ forBoth: Bool) {
        record(.setOwner(id: item.id, own: forBoth ? nil : .mine))
    }

    /// Adds described exercises to `plan`, each by its catalog name or as a new exercise of the user's own.
    func add(_ exercises: [PlannedExercise], to plan: Plan, own: Own? = nil) {
        for exercise in exercises {
            let item = add(catalogID(named: exercise.name) ?? createExercise(named: exercise.name), to: plan, own: own)
            setTargets(item, sets: exercise.sets, reps: exercise.reps, weightKg: exercise.weightKg,
                       duration: exercise.duration, distanceKm: exercise.distanceKm)
        }
        nameFunnily(plan)
    }

    /// Changes the targets given and keeps the others. A duration (seconds) or distance above 0 makes it cardio.
    func setTargets(_ item: PlanItem, sets: Int? = nil, reps: Int? = nil, weightKg: Double? = nil,
                    duration: TimeInterval? = nil, distanceKm: Double? = nil) {
        record(.setTargets(id: item.id, sets: sets ?? item.targetSets, reps: reps ?? item.targetReps, weightKg: weightKg ?? item.targetWeightKg,
                           duration: duration ?? item.targetDuration, distanceKm: distanceKm ?? item.targetDistanceKm))
    }

    /// Gives `item` the targets of `source`, at `weightKg` if given.
    private func copyTargets(of source: PlanItem, to item: PlanItem, weightKg: Double? = nil) {
        setTargets(item, sets: source.targetSets, reps: source.targetReps, weightKg: weightKg ?? source.targetWeightKg,
                   duration: source.targetDuration, distanceKm: source.targetDistanceKm)
    }

    /// Moves `item` to the end of `plan`, with its sets, reps and weight. Only for you, an exercise for both stays where it was
    /// as the training partner's own, and goes into `plan` as yours.
    func move(_ item: PlanItem, to plan: Plan, forBoth: Bool = true) {
        let from = item.plan
        defer { nameFunnily(from); nameFunnily(plan) }
        guard !forBoth, item.ownedBy == .both else {
            return record(.moveExercise(id: item.id, plan: plan.id, order: (plan.sortedItems.last?.order ?? -1) + 1))
        }
        record(.setOwner(id: item.id, own: .theirs))
        copyTargets(of: item, to: add(item.exerciseID, to: plan, own: .mine))
    }

    /// Swaps `item`'s exercise for `exerciseID` in its place. Sets and reps stay; the weight is your last set's of it, else 0 kg.
    /// Only for you, an exercise for both stays as the training partner's own, and yours goes right after it.
    func replace(_ item: PlanItem, with exerciseID: String, forBoth: Bool = true) {
        let weightKg = lastWeight(of: exerciseID) ?? 0
        defer { nameFunnily(item.plan) }
        guard !forBoth, item.ownedBy == .both, let plan = item.plan else {
            return record(.replaceExercise(id: item.id, exerciseID: exerciseID, weightKg: weightKg))
        }
        record(.setOwner(id: item.id, own: .theirs))
        let yours = add(exerciseID, to: plan, own: .mine)
        copyTargets(of: item, to: yours, weightKg: weightKg)
        var ids = plan.sortedItems.map(\.id).filter { $0 != yours.id }
        ids.insert(yours.id, at: (ids.firstIndex(of: item.id) ?? ids.count - 1) + 1)
        record(.reorder(ids: ids))
    }

    /// Removes `item`. Only for you, an exercise for both stays in the plan as the training partner's own.
    func deleteExercise(_ item: PlanItem, forBoth: Bool = true) {
        let plan = item.plan
        record(!forBoth && item.ownedBy == .both ? .setOwner(id: item.id, own: .theirs) : .deleteExercise(id: item.id))
        processPendingChanges() // else the plan's exercises still hold the deleted one
        nameFunnily(plan)
    }

    /// Your last set of `exerciseID`, if you ever did it.
    func lastSet(of exerciseID: String) -> LoggedSet? {
        var last = FetchDescriptor<LoggedSet>(predicate: #Predicate { $0.exerciseID == exerciseID }, sortBy: [SortDescriptor(\.date, order: .reverse)])
        last.fetchLimit = 1
        return (try? fetch(last))?.first
    }

    /// Your weight in your last set of `exerciseID`, if you ever did it.
    func lastWeight(of exerciseID: String) -> Double? {
        lastSet(of: exerciseID)?.weightKg
    }

    /// Applies a `List.onMove` to plans or to the exercises of one plan.
    func reorder(_ rows: [some Ordered], fromOffsets source: IndexSet, toOffset destination: Int) {
        var ids = rows.map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        record(.reorder(ids: ids))
    }
}

/// The iCloud key-value keys of the sets and reps a new exercise starts with, set on the Mac.
public let defaultSetsKey = "defaultSets", defaultRepsKey = "defaultReps"

/// The sets and reps a new exercise starts with, from iCloud's key-value store, so every device adds alike: 3 × 11 unless set.
public func targetDefaults(in store: NSUbiquitousKeyValueStore = .default) -> (sets: Int, reps: Int) {
    (store.object(forKey: defaultSetsKey) as? Int ?? 3, store.object(forKey: defaultRepsKey) as? Int ?? 11)
}

/// An exercise someone described for a plan, by name, as the plan assistant hands it over.
public struct PlannedExercise: Equatable, Sendable {
    public var name: String
    public var sets: Int
    public var reps: Int
    public var weightKg: Double
    /// For cardio, in seconds, and its distance.
    public var duration: TimeInterval
    public var distanceKm: Double

    public init(name: String, sets: Int, reps: Int, weightKg: Double, duration: TimeInterval = 0, distanceKm: Double = 0) {
        (self.name, self.sets, self.reps, self.weightKg, self.duration, self.distanceKm) = (name, sets, reps, weightKg, duration, distanceKm)
    }
}
