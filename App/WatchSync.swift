import CloudKit
import Core
import CoreData
import SwiftData

/// Puts the watch's plans into the `Watch` zone (WATCH-SYNC.md) after every save and every iCloud import here, and on
/// the iPhone hands them to the watch over Bluetooth too and brings in the workouts the watch ran. The rules are in Core
/// (`WatchPlans`); this is the thin CloudKit wrapper, checked by the acceptance tests. Plain CloudKit calls, not
/// `CKSyncEngine`: the partner sync has the private database's one engine, and the two stay apart.
actor WatchSync {
    /// The running sync, once the store opened.
    @MainActor static var current: WatchSync?

    private let container: ModelContainer
    private var waiting: Task<Void, Never>?
    private var database: CKDatabase { CKContainer(identifier: Store.cloudKitContainer).privateCloudDatabase }

    init(container: ModelContainer) {
        self.container = container
    }

    @MainActor static func start(_ container: ModelContainer) {
        let sync = WatchSync(container: container)
        current = sync
        _ = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: nil, queue: nil) { _ in
            Task { await sync.changed() }
        }
        _ = NotificationCenter.default.addObserver(forName: NSPersistentCloudKitContainer.eventChangedNotification, object: nil, queue: nil) { note in
            let event = note.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey] as? NSPersistentCloudKitContainer.Event
            guard event?.type == .import, event?.endDate != nil else { return }
            Task { await sync.changed() }
        }
        Task { await sync.sync() }
    }

    /// A save or an import changed the store: the plans go out once it settles.
    func changed() {
        waiting?.cancel()
        waiting = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { await sendPlans() }
        }
    }

    /// A push from the zone, or a background wake: on the iPhone the watch's workouts come in first, then the plans go out.
    func sync() async {
        #if os(iOS)
        await receiveWorkouts()
        #endif
        await sendPlans()
    }

    private func sendPlans() async {
        guard let plans = try? ModelContext(container).watchPlans() else { return }
        #if os(iOS)
        let link = await WatchLinkSession.current
        link?.send(plans)
        #endif
        let content = plans.content
        guard content != UserDefaults.standard.data(forKey: "watchPlansSent") else { return }
        do {
            try await prepare()
            let record = WatchRecords.plans(plans)
            // Every writer overwrites: the iPhone and the Mac build the same plans once SwiftData carried everything between them.
            _ = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .allKeys).saveResults[record.recordID]?.get()
            UserDefaults.standard.set(content, forKey: "watchPlansSent")
        } catch {
            forget(error)
        }
    }

    /// The zone and its subscription, once for this device, and again after the zone went (Start from scratch).
    private func prepare() async throws {
        guard !UserDefaults.standard.bool(forKey: "watchZone") else { return }
        let zone = CKRecordZone(zoneID: WatchRecords.zone)
        _ = try await database.modifyRecordZones(saving: [zone], deleting: []).saveResults[zone.zoneID]?.get()
        let subscription = WatchRecords.subscription
        _ = try await database.modifySubscriptions(saving: [subscription], deleting: []).saveResults[subscription.subscriptionID]?.get()
        UserDefaults.standard.set(true, forKey: "watchZone")
    }

    /// A zone that went is made again at the next send.
    private func forget(_ error: any Error) {
        guard let code = (error as? CKError)?.code, code == .zoneNotFound || code == .userDeletedZone else { return }
        UserDefaults.standard.set(false, forKey: "watchZone")
    }

    #if os(iOS)
    /// The workouts the watch ran, recorded here with the watch's ids and dates, which leaves out what the Bluetooth link
    /// brought already. It asks only for `changes`, so the plans' record comes without its plans.
    private func receiveWorkouts() async {
        let defaults = UserDefaults.standard
        var token = defaults.data(forKey: "watchToken").flatMap { try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0) }
        var changes: [LinkedChange] = []
        do {
            var more = true
            while more {
                let page = try await database.recordZoneChanges(inZoneWith: WatchRecords.zone, since: token, desiredKeys: ["changes"])
                for result in page.modificationResultsByID.values {
                    guard let record = try? result.get().record, record.recordType == WatchRecords.workoutType else { continue }
                    changes += WatchRecords.changes(from: record)
                }
                (token, more) = (page.changeToken, page.moreComing)
            }
            try ModelContext(container).receiveLinked(changes)
        } catch {
            if (error as? CKError)?.code == .changeTokenExpired { defaults.removeObject(forKey: "watchToken") }
            return forget(error)
        }
        if let token, let data = try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true) {
            defaults.set(data, forKey: "watchToken")
        }
    }
    #endif
}
