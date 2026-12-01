#if os(iOS) || os(watchOS)
import CryptoKit
import Foundation
import SwiftData
import WatchConnectivity

/// Hands training changes between the iPhone and the watch through `WCSession`, over Bluetooth or the Wi-Fi between
/// them, with no internet. `transferUserInfo` queues them in order and delivers them once the other app runs, also after
/// either was killed. The iPhone also hands the watch its plans, the same `WatchPlans` the `Watch` zone holds, as the
/// application context, which only the newest counts in and which waits on the watch for its next launch; with them the
/// user's descriptions of the planned exercises, and each of their photos as a file. Those two reach the watch this way
/// only. A thin wrapper, like `Health`: what goes out and how it applies are in `WatchLink.swift` and `WatchPlans.swift`,
/// with tests. It all runs in order on a queue of its own.
public final class WatchLinkSession: NSObject, WCSessionDelegate, Sendable {
    /// The running link, once the store opened: the session holds its delegate weakly.
    @MainActor public private(set) static var current: WatchLinkSession?
    /// On the watch, where plans from the iPhone go: its `WatchSync` keeps the newest of these and iCloud's.
    @MainActor public static var plansArrived: (@Sendable (Data) -> Void)?

    private let container: ModelContainer
    private let queue = DispatchQueue(label: "WatchLinkSession")

    private init(container: ModelContainer) {
        self.container = container
    }

    /// Starts handing over `container`'s training changes, on an iPhone or a watch: after each save it sends what's new.
    @MainActor public static func start(_ container: ModelContainer) {
        guard current == nil, WCSession.isSupported() else { return }
        let link = WatchLinkSession(container: container)
        current = link
        if UserDefaults.standard.object(forKey: "linkSent") == nil {
            UserDefaults.standard.set(Date.now, forKey: "linkSent") // what came before goes through iCloud
        }
        WCSession.default.delegate = link
        WCSession.default.activate()
        _ = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: nil, queue: nil) { _ in
            link.queue.async { link.send() }
        }
    }

    /// Holds a background wake open until what the other device sent is in the store: the watch's `.watchConnectivity` task.
    public func settle() async {
        let deadline = ContinuousClock.now + .seconds(10)
        while WCSession.default.activationState != .activated || WCSession.default.hasContentPending, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        await withCheckedContinuation { done in queue.async { done.resume() } }
    }

    #if os(iOS)
    /// Hands the watch `plans` with the user's descriptions of their exercises, and each of their photos that changed.
    public func send(_ plans: WatchPlans) {
        queue.async { self.hand(plans) }
    }
    #endif

    // MARK: WCSessionDelegate

    public func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?) {
        #if os(watchOS)
        received(session.receivedApplicationContext) // the newest the iPhone handed over while this app didn't run
        #endif
        queue.async { self.send() } // what was saved before the session was up
    }

    public func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        let changes = (userInfo["changes"] as? [Data] ?? []).compactMap { try? JSONDecoder().decode(LinkedChange.self, from: $0) }
        queue.async { try? ModelContext(self.container).receiveLinked(changes) }
    }

    #if os(watchOS)
    public func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        received(applicationContext)
    }

    /// A photo from the iPhone. The file goes once this returns, so it's read here.
    public func session(_ session: WCSession, didReceive file: WCSessionFile) {
        guard let id = file.metadata?["exercise"] as? String, let photo = try? Data(contentsOf: file.fileURL) else { return }
        queue.async { try? ModelContext(self.container).receivePhoto(photo, of: id) }
    }
    #endif

    #if os(iOS)
    public func sessionDidBecomeInactive(_ session: WCSession) {}

    /// After the user switched to another watch: the session starts again, for that one.
    public func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }
    #endif

    // MARK: On the queue

    /// Sends the training changes recorded here since the last send. Without the other app installed they go through iCloud only.
    private func send() {
        let session = WCSession.default
        guard session.activationState == .activated, let since = UserDefaults.standard.object(forKey: "linkSent") as? Date,
              let changes = try? ModelContext(container).linkOutgoing(after: since), let newest = changes.last else { return }
        if session.hasCounterpart {
            session.transferUserInfo(["changes": changes.compactMap { try? JSONEncoder().encode($0) }])
        }
        UserDefaults.standard.set(newest.date, forKey: "linkSent")
    }

    #if os(watchOS)
    private func received(_ context: [String: Any]) {
        if let plans = context["plans"] as? Data {
            Task { @MainActor in Self.plansArrived?(plans) }
        }
        if let packed = context["details"] as? Data, let details = Packed.unpack([String: String].self, from: packed) {
            queue.async { try? ModelContext(self.container).receiveDetails(details) }
        }
    }
    #endif

    #if os(iOS)
    private func hand(_ plans: WatchPlans) {
        let session = WCSession.default
        guard session.activationState == .activated, session.hasCounterpart else { return }
        let context = ModelContext(container)
        try? session.updateApplicationContext(["plans": plans.packed, "details": Packed.pack(context.watchDetails(plans))])
        // Each photo once, by its hash: the watch keeps what it got.
        var sent = UserDefaults.standard.dictionary(forKey: "linkPhotos") as? [String: String] ?? [:]
        let folder = URL.cachesDirectory.appending(path: "WatchPhotos")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (id, photo) in context.watchPhotos(plans) {
            let hash = SHA256.hash(data: photo).description
            let file = folder.appending(path: "\(id).jpg")
            guard sent[id] != hash, let small = Photo.jpeg(photo, maxPixels: 256), (try? small.write(to: file)) != nil else { continue }
            session.transferFile(file, metadata: ["exercise": id])
            sent[id] = hash
        }
        UserDefaults.standard.set(sent, forKey: "linkPhotos")
    }
    #endif
}

private extension WCSession {
    /// Whether the other app is there to receive: the watch app on a paired watch, or the iPhone app.
    var hasCounterpart: Bool {
        #if os(iOS)
        return isPaired && isWatchAppInstalled
        #else
        return isCompanionAppInstalled
        #endif
    }
}
#endif
