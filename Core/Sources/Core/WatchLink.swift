import Foundation
import SwiftData

// The iPhone and the watch hand each other their training changes over Bluetooth, before iCloud carries them, and the
// iPhone hands the watch the user's descriptions and photos of the planned exercises, which go no other way
// (PLAN.md, How a device stays current). `WatchLinkSession` is the thin wrapper that sends and receives them.

/// A training change as the iPhone and the watch hand it to each other, with the id and date of the action that recorded it.
public struct LinkedChange: Codable, Equatable, Sendable {
    public var id: UUID
    public var date: Date
    public var change: Change
}

extension Change {
    /// A workout's changes and its sets': what the iPhone and the watch hand each other. Plans go through the `Watch` zone.
    var isTraining: Bool {
        switch self {
        case .startWorkout, .logSet, .deleteSet, .finishWorkout, .savedToHealth, .deleteWorkout: true
        default: false
        }
    }
}

public extension ModelContext {
    /// The training changes recorded here after `after`, oldest first, for the other device.
    func linkOutgoing(after: Date) throws -> [LinkedChange] {
        try fetch(FetchDescriptor<Action>(predicate: #Predicate { $0.date > after }, sortBy: [SortDescriptor(\.date)])).compactMap { action in
            guard let change = action.change, change.isTraining else { return nil }
            return LinkedChange(id: action.id, date: action.date, change: change)
        }
    }

    /// Applies the other device's training changes, oldest first, through `record` with their id and date, and saves.
    /// One that's here already, through the link or the `Watch` zone, is left out, so neither doubles a set.
    func receiveLinked(_ changes: [LinkedChange]) throws {
        for incoming in changes.sorted(by: { $0.date < $1.date }) where !hasAction(incoming.id) {
            record(incoming.change, id: incoming.id, date: incoming.date)
        }
        if hasChanges { try save() }
    }

    /// The user's own descriptions of the exercises in `plans`, by catalog id: for the watch, over Bluetooth only.
    func watchDetails(_ plans: WatchPlans) -> [String: String] {
        plans.exercises.reduce(into: [:]) { details, id in
            if let text = catalogEntry(id)?.details, !text.isEmpty { details[id] = text }
        }
    }

    /// The user's own photos of the exercises in `plans`, by catalog id: for the watch, over Bluetooth only.
    func watchPhotos(_ plans: WatchPlans) -> [String: Data] {
        plans.exercises.reduce(into: [:]) { photos, id in
            if let photo = catalogEntry(id)?.photo { photos[id] = photo }
        }
    }

    /// On the watch: the iPhone's descriptions, which replace the ones it had. Recorded nowhere, like the plans.
    func receiveDetails(_ details: [String: String]) throws {
        for entry in try fetch(FetchDescriptor<CatalogEntry>()) where details[entry.id] == nil && !entry.details.isEmpty {
            entry.details = ""
        }
        for (id, text) in details {
            apply(.editExercise(id: id, name: catalogEntry(id)?.name ?? "", details: text, videoURL: ""))
        }
        if hasChanges { try save() }
    }

    /// On the watch: a photo of `exerciseID` from the iPhone, shrunk there.
    func receivePhoto(_ photo: Data, of exerciseID: String) throws {
        apply(.setPhoto(id: exerciseID, photo: photo))
        try save()
    }

    private func hasAction(_ id: UUID) -> Bool {
        ((try? fetchCount(FetchDescriptor<Action>(predicate: #Predicate { $0.id == id }))) ?? 0) > 0
    }
}
