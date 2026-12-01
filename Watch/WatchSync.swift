import CloudKit
import Core
import SwiftData
import WatchKit

/// The watch's side of the `Watch` zone (WATCH-SYNC.md). It takes the newest plans, from iCloud or from the iPhone over
/// Bluetooth (`WatchLinkSession`), and puts up each workout it ran until the iPhone has it. Plans come first: they are
/// what the watch trains with. The rules are in Core (`WatchPlans`); this is the thin CloudKit wrapper, checked by the
/// acceptance tests. Nothing waits for it: without network the next push, wake or launch tries again.
actor WatchSync {
    /// The running sync, once the store opened.
    @MainActor static var current: WatchSync?
    /// Whether the watch shows a plan: new plans wait until it's closed, since a view can't lose its plan.
    @MainActor static var planOpen = false {
        didSet { if !planOpen { Task { await current?.applyWaiting() } } }
    }

    private let container: ModelContainer
    private var waiting: WatchPlans?
    private var sending: Task<Void, Never>?
    private var database: CKDatabase { CKContainer(identifier: Store.cloudKitContainer).privateCloudDatabase }

    init(container: ModelContainer) {
        self.container = container
    }

    @MainActor static func start(_ container: ModelContainer) {
        let sync = WatchSync(container: container)
        current = sync
        WatchLinkSession.plansArrived = { packed in Task { await sync.offer(packed) } }
        _ = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: nil, queue: nil) { _ in
            Task { await sync.changed() }
        }
    }

    /// A push from the zone, a background wake or the app coming to the front: the plans, then the workouts.
    func sync() async {
        await fetchPlans()
        await sendWorkouts()
    }

    /// Something was logged here: it goes up once things settle.
    func changed() {
        sending?.cancel()
        sending = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { await sendWorkouts() }
        }
    }

    /// Plans from the iPhone, over Bluetooth.
    func offer(_ packed: Data) async {
        if let plans = WatchPlans(packed: packed) { await offer(plans) }
    }

    /// Asks for the record's change tag first, so plans that didn't change aren't downloaded again.
    private func fetchPlans() async {
        let id = WatchRecords.plansID()
        do {
            let tag = try await database.records(for: [id], desiredKeys: [])[id]?.get().recordChangeTag
            if tag != UserDefaults.standard.string(forKey: "watchPlansTag") {
                let record = try await database.record(for: id)
                if let plans = WatchRecords.plans(from: record) { await offer(plans) }
                UserDefaults.standard.set(record.recordChangeTag, forKey: "watchPlansTag")
            }
            await SyncMonitor.shared.report(error: nil)
        } catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound {
            await SyncMonitor.shared.report(error: nil) // the iPhone and the Mac haven't put any plans up yet
        } catch {
            await SyncMonitor.shared.report(error: error)
        }
    }

    /// The newest plans win, whichever device built them and whichever way they came.
    private func offer(_ plans: WatchPlans) async {
        let defaults = UserDefaults.standard
        guard plans.date.timeIntervalSinceReferenceDate > defaults.double(forKey: "watchPlansDate") else { return }
        defaults.set(plans.date.timeIntervalSinceReferenceDate, forKey: "watchPlansDate")
        guard plans.content != defaults.data(forKey: "watchPlansApplied") else { return }
        waiting = plans
        await applyWaiting()
    }

    /// Applies the plans that came, once no plan is open.
    func applyWaiting() async {
        let open = await Self.planOpen
        guard !open, let plans = waiting else { return }
        waiting = nil
        guard let dropped = try? ModelContext(container).applyWatchPlans(plans) else { return }
        UserDefaults.standard.set(plans.content, forKey: "watchPlansApplied")
        guard !dropped.isEmpty else { return }
        // The iPhone has these: their records go at the next send.
        let gone = Set(UserDefaults.standard.stringArray(forKey: "watchDropped") ?? []).union(dropped.map(\.uuidString))
        UserDefaults.standard.set(Array(gone), forKey: "watchDropped")
        changed()
    }

    /// Puts up each workout logged here that changed since it last went up, and takes down those the iPhone has.
    private func sendWorkouts() async {
        let start = Date.now
        let defaults = UserDefaults.standard
        let uploaded = defaults.dictionary(forKey: "watchUploaded") as? [String: Int] ?? [:]
        let changes = (try? ModelContext(container).workoutChanges()) ?? [:]
        let records = changes.filter { uploaded[$0.key.uuidString] != $0.value.count }.map { WatchRecords.workout($0.key, changes: $0.value) }
        let gone = (defaults.stringArray(forKey: "watchDropped") ?? []).map { CKRecord.ID(recordName: $0, zoneID: WatchRecords.zone) }
        guard !records.isEmpty || !gone.isEmpty else { return await SyncMonitor.shared.report(error: nil, exportStart: start) }
        do {
            let result = try await database.modifyRecords(saving: records, deleting: gone, savePolicy: .allKeys, atomically: false)
            var sent = defaults.dictionary(forKey: "watchUploaded") as? [String: Int] ?? [:]
            var dropped = Set(defaults.stringArray(forKey: "watchDropped") ?? [])
            var failure: (any Error)?
            for (id, saved) in result.saveResults {
                switch saved {
                case .success: sent[id.recordName] = UUID(uuidString: id.recordName).flatMap { changes[$0]?.count }
                case .failure(let error): failure = error
                }
            }
            for (id, deleted) in result.deleteResults {
                if case .failure(let error) = deleted, (error as? CKError)?.code != .unknownItem {
                    failure = error
                    continue
                }
                dropped.remove(id.recordName)
                sent[id.recordName] = nil
            }
            defaults.set(sent, forKey: "watchUploaded")
            defaults.set(Array(dropped), forKey: "watchDropped")
            await SyncMonitor.shared.report(error: failure, exportStart: start)
        } catch {
            await SyncMonitor.shared.report(error: error, exportStart: start)
        }
    }
}

/// Registers for the zone's pushes, which wake the app to sync it.
final class WatchDelegate: NSObject, WKApplicationDelegate {
    func applicationDidFinishLaunching() {
        WKApplication.shared().registerForRemoteNotifications()
    }

    /// Nonisolated, so `userInfo`, which isn't Sendable, stays where the system hands it over.
    nonisolated func didReceiveRemoteNotification(_ userInfo: [AnyHashable: Any]) async -> WKBackgroundFetchResult {
        guard WatchRecords.isZonePush(userInfo) else { return .noData }
        await WatchSync.current?.sync()
        return .newData
    }
}
