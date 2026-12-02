#if DEBUG
import CloudKit
import Core
import CoreData
import SwiftData
import SwiftUI

/// Launched with `-initializeCloudKitSchema` (an argument to tick in the MuscleGrail scheme), or from Settings → Upload iCloud schema,
/// a debug build creates every record type and field of the model and of the `Partner` and `Watch` zones in CloudKit's Development
/// schema; launched, it then quits. Syncing creates only the fields it uploads a value for, and Production refuses records with a type
/// or field its schema lacks, so deploy the schema to Production after this run.
enum CloudKitSchema {
    static func initializeIfAsked() {
        guard CommandLine.arguments.contains("-initializeCloudKitSchema") else { return }
        do {
            try initialize()
            print("CloudKit schema of the model initialized in Development.")
        } catch {
            print("CloudKit schema of the model not initialized: \(error)")
        }
        // Detached and waited for here: the main actor is blocked until it's done.
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                try await initializePartner()
                print("CloudKit schema of the Partner and Watch zones initialized in Development.")
            } catch {
                print("CloudKit schema of the Partner and Watch zones not initialized: \(error)")
            }
            done.signal()
        }
        done.wait()
        print("Deploy the schema to Production in the CloudKit Console.")
        exit(0)
    }

    /// Both parts while the app runs, for Settings, off the main actor: the model's run blocks until CloudKit answers.
    nonisolated static func upload() async throws {
        try await Task.detached {
            try initialize()
            try await initializePartner()
        }.value
    }

    /// Through a throwaway store, so the app's own stores and their sync status stay out of it. Record types belong to the
    /// container, not to a store, so one store with every model covers both of the app's.
    private nonisolated static func initialize() throws {
        guard let model = NSManagedObjectModel.makeManagedObjectModel(for: CurrentSchema.models) else { throw CocoaError(.featureUnsupported) }
        let store = NSPersistentStoreDescription(url: .temporaryDirectory.appending(path: "\(UUID().uuidString).store"))
        store.cloudKitContainerOptions = NSPersistentCloudKitContainerOptions(containerIdentifier: Store.cloudKitContainer)
        store.shouldAddStoreAsynchronously = false
        let container = NSPersistentCloudKitContainer(name: "CloudKitSchema", managedObjectModel: model)
        container.persistentStoreDescriptions = [store]
        container.loadPersistentStores { _, error in if let error { print("CloudKit schema store didn't load: \(error)") } }
        // Unloaded after, so the throwaway store doesn't go on mirroring the zone while the app runs.
        let coordinator = container.persistentStoreCoordinator
        defer { for store in coordinator.persistentStores { try? coordinator.remove(store) } }
        try container.initializeCloudKitSchema()
    }

    /// The `Partner` and `Watch` zones' types come from their records, not the model: one of each with every field set, and a
    /// zone share, saved in a throwaway zone that is deleted after.
    private nonisolated static func initializePartner() async throws {
        let database = CKContainer(identifier: Store.cloudKitContainer).privateCloudDatabase
        let zone = CKRecordZone.ID(zoneName: "Schema")
        _ = try await retrying { try await database.save(CKRecordZone(zoneID: zone)) }
        let change = PartnerChange(id: UUID(), date: .now, change: .renamePlan(id: UUID(), name: "Schema"), batch: UUID(), sets: 1, reps: 1,
                                   duration: 1, distanceKm: 1, name: "Schema")
        let records = [PartnerRecords.plan(UUID(), in: zone), PartnerRecords.settings(allPlans: true, in: zone), change.record(in: zone), CKShare(recordZoneID: zone),
                       WatchRecords.plans(WatchPlans(), in: zone), WatchRecords.workout(UUID(), changes: [], in: zone)]
        let saved = try await retrying { try await database.modifyRecords(saving: records, deleting: []) }
        _ = try await retrying { try await database.deleteRecordZone(withID: zone) }
        for result in saved.saveResults.values { _ = try result.get() }
    }

    /// The model's run just before uploads a burst, and CloudKit throttles what follows ("Request Rate Limited", HTTP 429).
    /// A throttled call waits as long as CloudKit asks, then tries again, up to five times.
    private nonisolated static func retrying<T>(_ call: () async throws -> T) async throws -> T {
        for _ in 1..<5 {
            do {
                return try await call()
            } catch let error as CKError {
                guard let wait = error.retryAfterSeconds else { throw error }
                print("CloudKit throttles the Partner zone's schema run: trying again in \(Int(wait.rounded(.up))) s.")
                try await Task.sleep(for: .seconds(wait))
            }
        }
        return try await call()
    }
}

/// Settings' button for the same run while the app runs, so a model change reaches the Development schema without the scheme's argument.
struct SchemaUpload: View {
    /// Nil before the upload, false while it runs, true when it's done.
    @State private var uploaded: Bool?
    @State private var error: String?

    var body: some View {
        Section {
            Button("Upload iCloud schema", systemImage: "icloud.and.arrow.up") {
                (uploaded, error) = (false, nil)
                Task {
                    do {
                        try await CloudKitSchema.upload()
                        uploaded = true
                    } catch {
                        (uploaded, self.error) = (nil, error.localizedDescription)
                    }
                }
            }
            .disabled(uploaded == false)
        } footer: {
            if let error {
                Text(verbatim: error)
            } else if uploaded == true {
                Text("Uploaded. Deploy the schema to Production in the CloudKit Console.")
            } else {
                Text("Debug builds only. Sends every record type and field to the Development schema in iCloud.")
            }
        }
    }
}
#endif
