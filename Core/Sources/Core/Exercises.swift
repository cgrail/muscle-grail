import Foundation
import ImageIO
import SwiftData
import UniformTypeIdentifiers

// The catalog as the apps show it: the bundled exercises, with the user's own entries (`CatalogEntry`) on top.
// Plans and sets refer to an exercise only by its catalog id.

public extension CatalogExercise {
    static let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
}

public extension CatalogEntry {
    /// An exercise the user made: named, and not bundled. An entry without a name only adds to a bundled exercise,
    /// or to one the old catalog had, so it lists nowhere.
    var isOwnExercise: Bool { !name.isEmpty && CatalogExercise.byID[id] == nil }

    var weightUnit: WeightUnit { WeightUnit(rawValue: unit) ?? .kg }
}

/// The name to show for `id`: the user's own, else the bundled one in the user's language, or in English (`localized: false`)
/// where a machine reads it: Claude and the video search. A custom exercise whose entry hasn't synced yet gets a placeholder.
public func exerciseName(_ id: String, entry: CatalogEntry?, localized: Bool = true) -> String {
    if let name = entry?.name, !name.isEmpty { return name }
    guard let bundled = CatalogExercise.byID[id] else { return String(localized: "Custom exercise", bundle: .module) }
    return localized ? bundled.label : bundled.name
}

/// How to do `id`, a paragraph per step: the user's own description, else RepDB's steps in the user's language.
public func instructions(_ id: String, entry: CatalogEntry?) -> [String] {
    if let details = entry?.details, !details.isEmpty { return [details] }
    return CatalogExercise.byID[id]?.steps ?? []
}

/// A video of `id`: the user's own link, else a YouTube search for its name.
public func videoURL(_ id: String, entry: CatalogEntry?) -> URL? {
    if let url = URL(string: entry?.videoURL ?? ""), url.scheme?.hasPrefix("http") == true { return url }
    var search = URLComponents(string: "https://www.youtube.com/results")!
    search.queryItems = [URLQueryItem(name: "search_query", value: exerciseName(id, entry: entry, localized: false) + " form")]
    return search.url
}

/// The exercise a merge of `ids` keeps: a bundled one, since only yours can leave the library, so they end up one. Among
/// equals, the first by id, so it never depends on the order they were picked in.
public func mergeTarget(_ ids: Set<String>) -> String? {
    let sorted = ids.sorted()
    return sorted.first { CatalogExercise.byID[$0] != nil } ?? sorted.first
}

/// Up to `limit` catalog names matching `query`, the user's own (`custom`) first: what the plan assistant searches.
public func catalogNames(matching query: String, custom: [String], limit: Int = 8) -> [String] {
    let names = custom.filter { matchesEveryWord(of: query, in: [$0]) } + CatalogExercise.search(query).map(\.name)
    return Array(names.prefix(limit))
}

public extension ModelContext {
    /// The name to show for `exerciseID` once, where a view can't keep it current (`ExerciseName` does).
    func exerciseName(_ exerciseID: String, localized: Bool = true) -> String {
        Core.exerciseName(exerciseID, entry: catalogEntry(exerciseID), localized: localized)
    }

    /// The catalog id of the exercise called `name`, ignoring case: the user's own first, then the bundled ones by their
    /// English name, then by their German one, as GymBook in German names them.
    func catalogID(named name: String) -> String? {
        let custom = (try? fetch(FetchDescriptor<CatalogEntry>())) ?? []
        return custom.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.id
            ?? CatalogExercise.all.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.id
            ?? CatalogExercise.all.first { $0.germanName.caseInsensitiveCompare(name) == .orderedSame }?.id
    }

    /// A new exercise of the user's own. Its id is a UUID, so devices can make exercises offline without clashing.
    func createExercise(named name: String) -> String {
        let id = UUID().uuidString
        record(.editExercise(id: id, name: name, details: "", videoURL: ""))
        return id
    }

    /// Changes the fields given and keeps the others. A bundled exercise keeps its name unless one is given.
    func editExercise(_ id: String, name: String? = nil, details: String? = nil, videoURL: String? = nil) {
        let entry = catalogEntry(id)
        record(.editExercise(
            id: id, name: name ?? entry?.name ?? "", details: details ?? entry?.details ?? "", videoURL: videoURL ?? entry?.videoURL ?? ""
        ))
    }

    /// Shows, types and steps the weights of `id` in `unit`. They stay stored in kg.
    func setUnit(_ id: String, to unit: WeightUnit) {
        record(.setUnit(id: id, unit: unit.rawValue))
    }

    /// The unit `exerciseID`'s weights show in once, where a view can't keep it current (`WeightStepper` does).
    func weightUnit(of exerciseID: String) -> WeightUnit { catalogEntry(exerciseID)?.weightUnit ?? .kg }

    /// Makes `id` one with `target` in plans and the catalog: its plan exercises become `target` (as one batch in the plans'
    /// history), which takes its photo and unit where it has none, and one of your own leaves the library. `mergeSets` moves
    /// its sets. Call it on the main context: it changes records the views hold, and another context's updates don't reach them.
    func merge(_ id: String, into target: String) {
        guard id != target else { return }
        let batch = UUID()
        for item in (try? fetch(FetchDescriptor<PlanItem>(predicate: #Predicate { $0.exerciseID == id }))) ?? [] {
            record(.replaceExercise(id: item.id, exerciseID: target, weightKg: item.targetWeightKg), batch: batch)
        }
        let (from, to) = (catalogEntry(id), catalogEntry(target))
        if let photo = from?.photo, to?.photo == nil { record(.setPhoto(id: target, photo: photo)) }
        if let unit = from?.unit, !unit.isEmpty, to?.unit.isEmpty ?? true { record(.setUnit(id: target, unit: unit)) }
        if from?.isOwnExercise == true { editExercise(id, name: "") } // a nameless entry lists nowhere
    }

    /// Makes `id`'s sets `target`'s. A set is never edited, so each is logged anew under `target` and the old one deleted:
    /// only inserts and deletes, which reach the main context from another one. 500 sets take a second, so call it off the main actor.
    // shortcut: a set of `id` that syncs in after the merge, logged offline, stays `id`'s; keep a merged-into field if that shows up
    func mergeSets(_ id: String, into target: String) {
        guard id != target else { return }
        for set in (try? fetch(FetchDescriptor<LoggedSet>(predicate: #Predicate { $0.exerciseID == id }))) ?? [] {
            guard let workout = set.workout else { continue }
            record(.logSet(id: UUID(), workout: workout.id, exerciseID: target, reps: set.reps, weightKg: set.weightKg, date: set.date,
                           duration: set.duration, distanceKm: set.distanceKm))
            record(.deleteSet(id: set.id))
        }
    }

    /// Stores `image` shrunk to sync, or removes the photo for nil. Data that isn't an image changes nothing.
    func setPhoto(_ id: String, to image: Data?) {
        let photo = image.flatMap { Photo.jpeg($0) }
        guard photo != nil || image == nil else { return }
        record(.setPhoto(id: id, photo: photo))
    }
}

public enum Photo {
    /// A JPEG at most `maxPixels` on its longer side, from whatever the photo library hands over.
    public static func jpeg(_ data: Data, maxPixels: Int = 1024) -> Data? {
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    public static func image(_ data: Data) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }
}

/// Bundled exercise photos, downloaded while there is network and kept on the device: training in a gym without
/// internet shows the ones it has and leaves the rest out.
public struct PhotoCache: Sendable {
    public static let shared = PhotoCache(folder: URL.cachesDirectory.appending(path: "ExercisePhotos"))
    let folder: URL

    /// The photo for `exerciseID` if it's on the device: the user's own, else the downloaded bundled one.
    public func image(for exerciseID: String, entry: CatalogEntry?) -> CGImage? {
        if let photo = entry?.photo { return Photo.image(photo) }
        return (try? Data(contentsOf: file(for: exerciseID))).flatMap(Photo.image)
    }

    /// Downloads the bundled photos of `exerciseIDs` that aren't on the device yet. Without network, the next call tries again.
    public func download(_ exerciseIDs: [String], fetch: @Sendable (URL) async throws -> Data = { try await URLSession.shared.data(from: $0).0 }) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for id in Set(exerciseIDs) where !FileManager.default.fileExists(atPath: file(for: id).path) {
            guard let url = CatalogExercise.byID[id]?.imageURL, let data = try? await fetch(url), let photo = Photo.jpeg(data, maxPixels: 512) else { continue }
            try? photo.write(to: file(for: id))
        }
    }

    private func file(for exerciseID: String) -> URL { folder.appending(path: exerciseID + ".jpg") }
}
