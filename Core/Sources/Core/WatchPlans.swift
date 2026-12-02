import CloudKit
import Foundation
import SwiftData

// The watch keeps a store of its own and syncs a small zone instead of SwiftData's whole store (WATCH-SYNC.md). The
// iPhone and the Mac put the plans into it as one record; the watch puts each workout it ran there until the iPhone has
// it. The iPhone also hands the plans over Bluetooth. What goes in, how the watch applies it and when it lets go of a
// workout are here, with tests; `WatchSync` in the apps is the thin CloudKit wrapper.

/// What the watch trains with, built by the iPhone or the Mac from their store: the plans; the last finished workout of
/// each plan and of each of their exercises, with only each exercise's first set, which `nextSet` prefills; the names
/// and units of the user's exercises; and the workouts finished lately, so the watch knows which of its own are safe.
/// The format only grows: never rename a field, and give a new one an optional type.
public struct WatchPlans: Codable, Equatable, Sendable {
    /// When it was built: the newest wins on the watch, whichever device built it and whichever way it came.
    public var date = Date.now
    var plans: [PlanCopy] = []
    var workouts: [WorkoutCopy] = []
    /// Workouts finished in the last 30 days: the watch lets go of its own once they are here.
    var finished: [UUID] = []
    /// The user's names of the exercises in plans, by catalog id.
    var names: [String: String] = [:]
    /// The units of the exercises in plans that don't show kg, by catalog id.
    var units: [String: String] = [:]

    public init() {}

    struct PlanCopy: Codable, Equatable, Sendable {
        var id: UUID
        var name: String
        var order: Int
        var picture: String
        var items: [ItemCopy]
    }

    struct ItemCopy: Codable, Equatable, Sendable {
        var id: UUID
        var exercise: String
        var order: Int
        var sets: Int
        var reps: Int
        var kg: Double
        var own: Own?
        /// Cardio's targets, nil for an exercise of reps.
        var duration: TimeInterval?
        var km: Double?
    }

    /// A finished workout, with the first set of each planned exercise done in it.
    struct WorkoutCopy: Codable, Equatable, Sendable {
        var id: UUID
        var plan: UUID?
        var start: Date
        var end: Date
        var sets: [SetCopy]
    }

    struct SetCopy: Codable, Equatable, Sendable {
        var exercise: String
        var reps: Int
        var kg: Double
        /// A cardio set's, nil for a set of reps.
        var duration: TimeInterval?
        var km: Double?
    }

    /// The catalog ids of the planned exercises.
    var exercises: Set<String> { Set(plans.flatMap { $0.items.map(\.exercise) }) }
}

public extension WatchPlans {
    /// Packed to travel, through iCloud or Bluetooth.
    var packed: Data { Packed.pack(self) }

    /// What `packed` held, nil for data that isn't plans.
    init?(packed: Data) {
        guard let plans = Packed.unpack(Self.self, from: packed) else { return nil }
        self = plans
    }

    /// Everything but the date: two builds of the same store are the same plans.
    var content: Data {
        var copy = self
        copy.date = .distantPast
        return Packed.json(copy)
    }
}

/// JSON with sorted keys, packed with zlib: how the watch's data travels.
enum Packed {
    static func json(_ value: some Encodable) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(value)) ?? Data()
    }

    static func pack(_ value: some Encodable) -> Data {
        (try? (json(value) as NSData).compressed(using: .zlib) as Data) ?? Data()
    }

    static func unpack<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        (try? (data as NSData).decompressed(using: .zlib) as Data).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
}

public extension ModelContext {
    /// What the watch needs from this store (`WatchPlans`), on the iPhone or the Mac.
    func watchPlans(now: Date = .now) throws -> WatchPlans {
        var plans = WatchPlans()
        plans.date = now
        let stored = try fetch(FetchDescriptor<Plan>(sortBy: [SortDescriptor(\.order)]))
        plans.plans = stored.map { plan in
            WatchPlans.PlanCopy(id: plan.id, name: plan.name, order: plan.order, picture: plan.picture, items: plan.sortedItems.map {
                WatchPlans.ItemCopy(id: $0.id, exercise: $0.exerciseID, order: $0.order, sets: $0.targetSets, reps: $0.targetReps,
                                    kg: $0.targetWeightKg, own: $0.ownedBy.own, duration: $0.isCardio ? $0.targetDuration : nil,
                                    km: $0.isCardio ? $0.targetDistanceKm : nil)
            })
        }
        let exercises = plans.exercises
        var past: [PersistentIdentifier: Workout] = [:]
        for plan in stored {
            let done = plan.workouts?.filter { $0.end != nil && $0.sets?.isEmpty == false } ?? []
            if let last = done.max(by: { $0.start < $1.start }) { past[last.persistentModelID] = last }
        }
        for id in exercises {
            if let last = lastFinishedSet(of: id)?.workout { past[last.persistentModelID] = last }
        }
        plans.workouts = past.values.sorted { $0.start < $1.start }.map { workout in
            var firsts: [WatchPlans.SetCopy] = []
            for set in (workout.sets ?? []).sorted(by: { $0.date < $1.date })
            where exercises.contains(set.exerciseID) && !firsts.contains(where: { $0.exercise == set.exerciseID }) {
                firsts.append(WatchPlans.SetCopy(exercise: set.exerciseID, reps: set.reps, kg: set.weightKg,
                                                 duration: set.isCardio ? set.duration : nil, km: set.isCardio ? set.distanceKm : nil))
            }
            return WatchPlans.WorkoutCopy(id: workout.id, plan: workout.plan?.id, start: workout.start, end: workout.end ?? workout.start, sets: firsts)
        }
        let since = now.addingTimeInterval(-30 * 24 * 3600)
        plans.finished = try fetch(FetchDescriptor<Workout>(predicate: #Predicate { $0.end != nil && $0.start > since }))
            .map(\.id).sorted { $0.uuidString < $1.uuidString }
        for id in exercises {
            guard let entry = catalogEntry(id) else { continue }
            if !entry.name.isEmpty { plans.names[id] = entry.name }
            if !entry.unit.isEmpty { plans.units[id] = entry.unit }
        }
        return plans
    }

    /// Makes the watch's store what `plans` says, and saves. Its own workouts that the iPhone has finished go, with their
    /// log: their ids come back, for their records in the zone to go too. Workouts without a log here only stand in for
    /// the iPhone's history: the ones `plans` names stay or come, the others go. Plans and their exercises change in
    /// place, by id, so a running workout keeps its plan.
    @discardableResult
    func applyWatchPlans(_ plans: WatchPlans) throws -> [UUID] {
        let own = try workoutChanges()
        let finished = Set(plans.finished)
        let dropped = own.keys.filter { finished.contains($0) }.sorted { $0.uuidString < $1.uuidString }
        let actions = dropped.flatMap { own[$0]?.map(\.id) ?? [] }
        for action in try fetch(FetchDescriptor<Action>(predicate: #Predicate { actions.contains($0.id) })) { delete(action) }
        let logged = Set(own.keys).subtracting(dropped)
        let wanted = Set(plans.workouts.map(\.id))
        for workout in try fetch(FetchDescriptor<Workout>()) where !logged.contains(workout.id) && (dropped.contains(workout.id) || !wanted.contains(workout.id)) {
            delete(workout)
        }

        let (planIDs, itemIDs) = (Set(plans.plans.map(\.id)), Set(plans.plans.flatMap { $0.items.map(\.id) }))
        for plan in try fetch(FetchDescriptor<Plan>()) where !planIDs.contains(plan.id) { delete(plan) }
        for item in try fetch(FetchDescriptor<PlanItem>()) where !itemIDs.contains(item.id) { delete(item) }
        for copy in plans.plans {
            apply(.addPlan(id: copy.id, name: copy.name, order: copy.order))
            apply(.setPicture(id: copy.id, picture: copy.picture))
            for item in copy.items {
                apply(.addExercise(id: item.id, plan: copy.id, exerciseID: item.exercise, order: item.order, own: item.own))
                apply(.setTargets(id: item.id, sets: item.sets, reps: item.reps, weightKg: item.kg, duration: item.duration ?? 0, distanceKm: item.km ?? 0))
            }
        }

        for copy in plans.workouts where workout(copy.id) == nil {
            let workout = Workout()
            (workout.id, workout.start, workout.end) = (copy.id, copy.start, copy.end)
            insert(workout)
            workout.plan = copy.plan.flatMap { self.plan($0) }
            for first in copy.sets {
                let set = LoggedSet(exerciseID: first.exercise, reps: first.reps, weightKg: first.kg)
                (set.date, set.duration, set.distanceKm) = (copy.start, first.duration ?? 0, first.km ?? 0)
                insert(set)
                set.workout = workout
            }
        }

        for entry in try fetch(FetchDescriptor<CatalogEntry>()) {
            if plans.names[entry.id] == nil, !entry.name.isEmpty { entry.name = "" }
            if plans.units[entry.id] == nil, !entry.unit.isEmpty { entry.unit = "" }
        }
        for (id, name) in plans.names { apply(.editExercise(id: id, name: name, details: catalogEntry(id)?.details ?? "", videoURL: "")) }
        for (id, unit) in plans.units { apply(.setUnit(id: id, unit: unit)) }
        try save()
        return dropped
    }

    /// The training changes logged here, by workout, oldest first: on the watch, what each workout's record carries.
    func workoutChanges() throws -> [UUID: [LinkedChange]] {
        var sets: [UUID: UUID] = [:]
        var changes: [UUID: [LinkedChange]] = [:]
        for action in try fetch(FetchDescriptor<Action>(sortBy: [SortDescriptor(\.date)])) {
            guard let change = action.change, let workout = change.workout(sets: &sets) else { continue }
            changes[workout, default: []].append(LinkedChange(id: action.id, date: action.date, change: change))
        }
        return changes
    }

    /// The last set of `exerciseID` in a finished workout: a running one isn't the watch's to know.
    private func lastFinishedSet(of exerciseID: String) -> LoggedSet? {
        var last = FetchDescriptor<LoggedSet>(predicate: #Predicate { $0.exerciseID == exerciseID }, sortBy: [SortDescriptor(\.date, order: .reverse)])
        last.fetchLimit = 50 // past the running workout's sets of it
        return (try? fetch(last))?.first { $0.workout?.end != nil }
    }
}

extension Change {
    /// The workout a training change is about. `sets` learns each logged set's workout, for a later `deleteSet` of it.
    func workout(sets: inout [UUID: UUID]) -> UUID? {
        switch self {
        case .startWorkout(let id, _, _), .finishWorkout(let id, _), .deleteWorkout(let id), .savedToHealth(let id, _):
            return id
        case let .logSet(id, workout, _, _, _, _, _, _):
            sets[id] = workout
            return workout
        case let .deleteSet(id):
            return sets[id]
        default:
            return nil
        }
    }
}

/// The `Watch` zone's records. Each record type keeps its data in a field of its own name, so the iPhone can fetch the
/// zone asking only for `changes`, and the plans' record comes without its plans.
public enum WatchRecords {
    public static let zoneName = "Watch", plansType = "WatchPlans", workoutType = "WatchWorkout"
    /// The zone's subscription, saved once for the account: a push for it wakes the apps to sync the zone.
    public static let subscriptionID = "watch"

    public static var zone: CKRecordZone.ID { CKRecordZone.ID(zoneName: zoneName) }

    public static func plansID(in zone: CKRecordZone.ID = WatchRecords.zone) -> CKRecord.ID { CKRecord.ID(recordName: "plans", zoneID: zone) }

    /// The plans' one record, written by the iPhone and the Mac.
    public static func plans(_ plans: WatchPlans, in zone: CKRecordZone.ID = WatchRecords.zone) -> CKRecord {
        let record = CKRecord(recordType: plansType, recordID: plansID(in: zone))
        record["plans"] = plans.packed
        return record
    }

    public static func plans(from record: CKRecord) -> WatchPlans? {
        (record["plans"] as? Data).flatMap { WatchPlans(packed: $0) }
    }

    /// A workout the watch ran, named by its id: every training change logged for it on the watch.
    public static func workout(_ id: UUID, changes: [LinkedChange], in zone: CKRecordZone.ID = WatchRecords.zone) -> CKRecord {
        let record = CKRecord(recordType: workoutType, recordID: CKRecord.ID(recordName: id.uuidString, zoneID: zone))
        record["changes"] = Packed.pack(changes)
        return record
    }

    public static func changes(from record: CKRecord) -> [LinkedChange] {
        (record["changes"] as? Data).flatMap { Packed.unpack([LinkedChange].self, from: $0) } ?? []
    }

    /// Wakes every device of the account with a silent push when the zone changes.
    public static var subscription: CKRecordZoneSubscription {
        let subscription = CKRecordZoneSubscription(zoneID: zone, subscriptionID: subscriptionID)
        let info = CKSubscription.NotificationInfo()
        info.shouldSendContentAvailable = true
        subscription.notificationInfo = info
        return subscription
    }

    /// Whether a push is the zone's. SwiftData's and the partner sync's wake the apps too, and need no fetch of it.
    public static func isZonePush(_ userInfo: [AnyHashable: Any]) -> Bool {
        CKNotification(fromRemoteNotificationDictionary: userInfo)?.subscriptionID == subscriptionID
    }
}
