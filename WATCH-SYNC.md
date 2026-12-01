# Watch sync

The watch syncs a small CloudKit zone of its own instead of SwiftData's whole store. Status: built; acceptance tests A,
B and M–Q in [PLAN.md](PLAN.md) on devices are open. PLAN.md (How a device stays current) and CLAUDE.md (Sync and
HealthKit) hold the rules; this is why and how.

## Why

- The watch mirrored the whole SwiftData store through iCloud: every workout and set, the action log (one action per
  typed key), every catalog photo, and every photo change with the whole JPEG in its `CatalogAction`. A GymBook import
  alone is about 10,000 records. A watch imported for minutes, fell behind, and was unreliable.
- Its screens walked that history: `Plan.lastDone` and `timesDone` for each row of the plan list, `lastSets(of:)` for
  one prefill, `ActivityView` all workouts, Info's Plan changes the log.
- The watch only trains. It needs the current plans, when each was last done, the last weight of each exercise, and its
  own workouts until they are safe on the iPhone. History and statistics stay on the iPhone and the Mac.

## Requirements (the user's, 2026-12-01)

- The watch syncs in the background on its own: neither app has to be open, and never both at once.
- Under 10 KB through iCloud for a sync of the watch.
- Plans reach the watch first and fast, from edits on the iPhone and on the Mac, each without the other device.
- Photos and descriptions reach the watch over Bluetooth only, never through iCloud. Illustrations come over Bluetooth
  or the watch's own network, whichever is there; training never waits for a picture.
- The sync with the training partner stays on the iPhone and the Mac, with a mechanism of its own.
- Model changes were allowed, and the past needn't be carried over. None turned out necessary.

## How

- **Store.** The watch's is local (`Store.makeContainer(local: true)`, files `WatchGym` and `WatchCatalog`). Its old
  mirrored store is deleted at launch.
- **`Watch` zone**, in the private database, with plain CloudKit calls: the partner sync holds the database's one
  `CKSyncEngine`. A zone subscription (`watch`) sends silent pushes to every device of the account; each app syncs on
  its own pushes only (`WatchRecords.isZonePush`).
- **`WatchPlans`**, one record named `plans`, field `plans`, packed JSON: the plans with their exercises (targets,
  owner), each plan's last finished workout and each planned exercise's with only each exercise's first set, the user's
  names and units of the planned exercises, and the ids of the workouts finished in the last 30 days. About 3 KB packed
  for 8 plans of 8 exercises; a test keeps 15 plans of 10 under 10 KB. The iPhone and the Mac build it after each save
  and each finished SwiftData import and overwrite the record when its content changed.
- **`WatchWorkout`**, one record per workout the watch ran, named by its id, field `changes`: the training changes the
  watch logged for it, as `LinkedChange`s. The watch puts it up after each save that changed it, once there is a network.
  The iPhone fetches the zone's changes, asking only for `changes`, and records them with the watch's ids and dates
  (`receiveLinked`), skipping what the Bluetooth link brought. The Mac ignores them.
- **Applying on the watch** (`applyWatchPlans`): the newest plans win, by when they were built, from iCloud or Bluetooth;
  none apply while a plan is open. Plans and exercises change in place by id. The last workouts become workouts without a
  log, which stand in for the history: "Next up", "Last done" and the prefill come from them. A workout of the watch's
  own goes, with its log and its record, once the plans list it as finished.
- **Fetching on the watch**: on a zone push, the HealthKit step wake and whenever the app comes to the front. The record's
  change tag first, so plans that didn't change aren't downloaded.
- **Bluetooth** (`WatchLinkSession`): training changes both ways, as before; from the iPhone the packed plans and the
  user's descriptions as the application context, and each changed photo, 256 px, as a file. The watch downloads RepDB's
  illustrations itself while it has network.
- **Schema.** `-initializeCloudKitSchema` creates `WatchPlans` and `WatchWorkout` in Development. Deploy them to
  Production before the next TestFlight or App Store upload.

## Known risks

- **Two writers of the plans.** The iPhone and the Mac each overwrite `WatchPlans`. One that hasn't imported a watch
  workout yet can put up plans without it for a moment; the watch keeps its workout until a build lists it, and the
  other device's next build puts it right.
- **Pushes on the watch are budgeted.** If plan edits lag, the hourly step wake and opening the app still fetch.
- **A watch workout reaches the Mac only through the iPhone**, which imports it on the zone's push, the step wake and at
  launch.
- **Pushes registered by the apps.** SwiftData and `CKSyncEngine` handle their own; the zone's come through the app
  delegates, which `registerForRemoteNotifications`. Acceptance tests A and B check that they arrive.
