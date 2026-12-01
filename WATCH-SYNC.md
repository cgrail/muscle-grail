# Watch sync: plan

The watch syncs its own small CloudKit zone instead of SwiftData's whole store. Status: planned, nothing built yet.
Read with [PLAN.md](PLAN.md): the sections listed under "Docs" change once this is built.

## Why

- The watch mirrors the whole SwiftData store through iCloud (`Store.configurations`): every workout and set, the
  action log (one action per typed key), every catalog photo, and every photo change, each with the whole JPEG in its
  `CatalogAction`. A GymBook import alone is about 10,000 records. A watch imports for minutes, falls behind, and is
  unreliable.
- Its screens walk that history: `Plan.lastDone` and `timesDone` fault every workout and set of a plan for each row of
  the plan list, `lastSets(of:)` fetches every set of an exercise for one prefill, `ActivityView` queries all workouts,
  and Info's Plan changes reads the log.
- The watch only trains. It needs the current plans, when each was last done, the last weight of each exercise, and its
  own workouts until they are safe on the iPhone. History and statistics stay on the iPhone and the Mac.

## Requirements

- The watch syncs through iCloud in the background, on its own: neither the iPhone app nor the watch app has to be
  open, and they never have to be open at the same time.
- A typical sync of the watch through iCloud stays under 10 KB.
- Plan edits on the iPhone and on the Mac reach the watch, each without the other device.
- Pictures and descriptions reach the watch only over Bluetooth (WatchConnectivity), never through iCloud.
- Training on the watch works offline, as today. Nothing logged on the watch is lost or doubled.
- No SwiftData model change. If one turns out necessary, ask first (CLAUDE.md, Data model).

## Decisions

| Decision | Why |
|---|---|
| The watch's store is local only (`cloudKitDatabase: .none`) | SwiftData can't choose what a store downloads: it mirrors everything. |
| A `Watch` zone in the private database, synced with `CKSyncEngine` on the iPhone, the Mac and the watch | Its fetch and send can be awaited in any background wake, and the watch fetches only this zone, as `PartnerSync` fetches only `Partner`. |
| Two record types, each with one kind of writer: `WatchPlans` (iPhone and Mac) and `WatchWorkout` (watch) | The watch and the other devices never write the same record. |
| The iPhone and the Mac both write `WatchPlans` | A plan edit on either reaches the watch, even with the other device off. |
| Only the iPhone imports `WatchWorkout` records into SwiftData | Two importers would record the same actions twice, and SwiftData has no unique constraints. The iPhone is the device the watch is paired with. |
| Deleting a `WatchWorkout` record is the receipt | The watch keeps its workout until the iPhone has it in its store. |
| One `CKSyncEngine` for the private database on the iPhone and the Mac, serving `Partner` (when this person owns the share) and `Watch` | Apple: no two engines for the same database in Production. The partner's engine on the shared database stays as it is. |
| Pictures and descriptions go from the iPhone to the watch over Bluetooth | They are the heaviest data and the watch needs them only to show how an exercise goes. The Mac has no WatchConnectivity. |
| The watch's Activity shows gym days from Health only | Every workout is saved to Health, and the watch keeps no history. |
| The Bluetooth link for the running workout stays | The gym has no internet (acceptance test M). |

## The `Watch` zone

### `WatchPlans`: one record, written by the iPhone and the Mac

Record name `plans`. Fields:

- `version`: the format version of `payload`. The format is frozen like `Change`: never rename a field, give a new
  field an optional type, and bump the version with each new field.
- `actions`: how many actions the store it was built from holds.
- `payload`: JSON, packed with zlib (as `WatchLinkSession` packs today).

The payload holds only what the watch shows or needs to train:

| Data | Used for |
|---|---|
| Per plan: `id`, `name`, `order`, `picture` | the plan list |
| Per plan: `lastDone` (start of its last finished workout), `timesDone` | "Next up" and "Last done 5 days ago · 12 times" |
| Per exercise of a plan, in order: `id`, `exerciseID`, `order`, sets, reps, kg, `own` (only in a shared plan, when not for both) | training; the training partner's own show greyed and are skipped |
| Per exercise of a plan: `last`, the first set of its last workout (reps, kg) | the prefill: `nextSet` uses only that set |
| Per exercise the user made or renamed, or shows in lb: name, unit | the name and unit on the watch |

Not in it: workouts, sets, the log, descriptions, video links, photos, statistics, the training partner's state.

Size: 8 plans of 8 exercises are about 8 KB of JSON, about 3 KB packed. A test builds 15 plans of 10 exercises and
fails above 10 KB packed.

Writing:

- The iPhone and the Mac build it from their store (`ModelContext.watchPlans()`, Core) after each save and each
  finished SwiftData import, a moment after the last one, and queue it only when the payload differs from the
  record's in iCloud.
- On `serverRecordChanged` the record with more `actions` wins: a device writes its own on top of the server's only
  when its store holds at least as many. Two devices holding the same actions build the same payload, so once
  SwiftData has carried everything, they agree.
- A watch that finds a newer `version` than it reads keeps its last plans; training goes on, as with `Action.newer`.

### `WatchWorkout`: one record per workout the watch ran, written by the watch

Record name: the workout's id. Fields: `version`, and `payload`: the workout's training changes as `LinkedChange`s
(`startWorkout`, `logSet`, `deleteSet`, `finishWorkout`, `savedToHealth`), the format the Bluetooth link already
sends, packed with zlib. Only changes the watch recorded itself; changes the iPhone handed over by Bluetooth stay out.
About 2 KB packed for 20 sets.

1. The watch records each change locally (`record(_:)`) and queues its workout's record. The engine sends it once there
   is a network: at home, over Wi-Fi or through the iPhone's connection.
2. The iPhone fetches it and applies the changes with `receiveLinked`, recording each with the watch's id and date and
   skipping any it has, so the Bluetooth link and the zone never double a set. They are the record now, not copies
   that wait for an original. SwiftData carries them to iCloud and the Mac.
3. Once the workout is finished and saved, the iPhone deletes the record and saves a new `WatchPlans` in one atomic
   batch. If the batch fails, both stay pending and go again together.
4. The watch sees the deletion. It keeps the workout until a `WatchPlans` covers it (its plan's `lastDone` is at
   least the workout's start), so "Next up" and the prefill never go back, then deletes the workout, its sets and its
   actions.
5. A change the watch makes after the deletion, say `savedToHealth`, creates the record again; the iPhone applies it
   and deletes it again.

A workout the iPhone never received stays on the watch and in the zone. The Mac ignores `WatchWorkout` records.

## Over Bluetooth

- **Training changes, both ways, unchanged** (`WatchLinkSession`, `transferUserInfo`), for the gym without internet.
  The watch's messages carry `"original": true`, so the iPhone records them as the record, not as copies waiting for
  iCloud. Messages without it come from an old watch build that still mirrors SwiftData and stay copies, as today.
- **Pictures, from the iPhone only.** For each exercise in a plan: the user's photo, else the illustration
  `PhotoCache` downloaded, as a JPEG of at most 256 px, with `transferFile`, only when it changed (exercise id and a
  hash, remembered in the `UserDefaults` key `linkPictures`). The watch keeps them in `PhotoCache`'s folder and no
  longer downloads illustrations itself.
- **Descriptions, from the iPhone only.** The user's descriptions (`CatalogEntry.details`) of the exercises in plans,
  as one `updateApplicationContext` (latest wins, delivered in the background). The watch puts them into its local
  catalog store. RepDB's steps ship in the app already.
- **Fix:** `send()` moves `linkSent` on even when the other app isn't there (`hasCounterpart`). With iCloud gone from
  the watch, that would lose a set; it moves on only after `transferUserInfo`.
- `askForStart`, `linkedStart` and `receiveStart` go: `WatchPlans` reaches a new watch through iCloud in seconds.

## On the watch

- **Store.** `Store.makeContainer` gets a local-only option, used by the watch. On the first launch of the new build,
  the watch opens the old store, copies the training changes of the last 7 days (`linkOutgoing(after:)`) into the new
  local store with their ids and dates, and deletes the old store once (`Store.deleteLocalCopy`, `UserDefaults` key
  `localStore`). Those workouts then go out as `WatchWorkout` records, and the iPhone skips what it already has.
- **Plans.** Each `WatchPlans` updates the local store in place, by id, through the existing changes applied without
  recording (`addPlan`, `renamePlan`, `reorder`, `setPicture`, `deletePlan`, `addExercise`, `setTargets`,
  `deleteExercise`, `editExercise` with the name and the Bluetooth description, `setUnit`). Not while a plan is open
  (`WatchLinkSession.planOpen`): it applies once the plan closes, so no view loses its model.
- **Last done and prefill.** The watch keeps the last `WatchPlans` as a file. On the watch, `lastDone`, `timesDone` and
  the prefill read it and add the watch's own workouts not yet covered.
- **Copies.** A workout the iPhone handed over by Bluetooth goes once a `WatchPlans` covers it. The watch knows its own
  workouts by their pending records.
- **Activity.** Gym days, and the day's workouts, come from Health only; `ActivityView` drops its `@Query`.
- **Info and sync status.** Plan changes leaves the watch. The status in the Train list's footer and Info reports the
  `Watch` zone: syncing, "Waiting to upload" while a workout record is pending, else when it last synced.
- **Wakes.** The engine's database subscription brings silent pushes (the watch has `aps-environment` and the
  `remote-notification` mode). The HealthKit step wake also awaits the engine's fetch and send. Pushes also come for
  SwiftData's changes in the private database; each costs one small fetch of the changed zones' names.
- **State.** The engine's state and the pending workout ids in `Watch.json` in Application Support.

## On the iPhone and the Mac

- **One engine for the private database** (App, an actor like `PartnerSync`), always running, scoped to `Watch` and,
  while this person owns a share, `Partner`. Its delegate hands each zone's events to the partner sync or the watch
  sync. Its state in `Sync.json`; `Partner.json` keeps its name and fields, and the partner's shared-database engine
  keeps its state there.
- **The rules in Core, with tests:** building `WatchPlans`, the `actions` rule, applying it to a local store, packing
  and unpacking both records, the receipt, when the watch drops a workout. The engine stays a thin wrapper, checked by
  the acceptance tests.
- **Schema.** `-initializeCloudKitSchema` (`CloudKitSchema`) also saves one full `WatchPlans` and `WatchWorkout` in its
  throwaway zone, so Development has both types. Deploy them to Production before the next TestFlight or App Store
  upload, or the watch's uploads fail for every user.

## Code that goes

- `linkedStart`, `receiveStart`, `askForStart`, `withoutTwins`, the plan copies in `dropCopies`,
  `WatchLinkSession.imported`, and the iPhone's reply to the watch's message.
- `LinkCopy` on the iPhone for messages without `"original"` once no old watch build sends them.
- On the watch: the `@Query` in `ActivityView`, Plan changes in Info, `PhotoCache`'s downloads.

## Transition

The watch app updates apart from the iPhone app.

- Old watch, new iPhone: the old watch keeps mirroring SwiftData; its Bluetooth messages carry no flag and stay copies.
  Nothing doubles.
- New watch, old iPhone: nobody imports `WatchWorkout` yet. The watch keeps its workouts, and they still reach the
  iPhone over Bluetooth, where they stay as copies, which are the record when no original comes. Once the iPhone
  updates, it imports the records, skips what it has and deletes them.

## Acceptance tests

Changed:

- **A — Mac to devices.** Edit a plan on the Mac; once it says synced, quit it. Turn the iPhone off. Don't touch the
  watch for 24 h, then turn on airplane mode and open it: the edit is there.
- **B — Watch to everything.** With airplane mode on, log a workout on the watch only. At home, turn airplane mode off
  and open nothing. Within 24 h the workout shows once on the iPhone and the Mac, and the `Watch` zone in the CloudKit
  Console holds no `WatchWorkout` record.
- **N — New watch.** Delete the watch app and install it again, with the iPhone off. Once the watch is online it lists
  the plans within a minute, the one due next on top, and an exercise prefills the weight of your last set. Pictures
  and descriptions follow once the iPhone is on and in reach.

New:

- **O — Size.** With your real plans, the `WatchPlans` record is under 10 KB in the CloudKit Console, and the watch's
  store holds no workout older than its last receipt.
- **P — Pictures by Bluetooth.** Change an exercise's photo and description on the iPhone. With Wi-Fi off on the watch
  and the iPhone in reach, both show on the watch, and no record in the `Watch` zone holds them.
- **Q — Both edit.** With the iPhone offline, edit a plan on the Mac; then, with the Mac offline, edit another on the
  iPhone. Bring both online and open nothing: within 24 h the watch has both edits.

## Steps

One commit each. `swift test` and the iOS and macOS compile checks pass after each.

1. Core: the `WatchPlans` payload, building it from a store, the `actions` rule, applying it to a local store, the size
   test.
2. Core: `WatchWorkout` records from the watch's actions, the receipt, when the watch drops a workout.
3. App: one private-database engine for `Partner` and `Watch`; `PartnerSync` moves onto it; the iPhone imports watch
   workouts; the iPhone and the Mac write `WatchPlans`; `CloudKitSchema` adds both types.
4. Watch: local-only store, moving the last week out of the old store, the engine, the step wake awaits it.
5. Watch: last done, times and prefill from `WatchPlans`; Activity from Health; Info and sync status.
6. Bluetooth: the `"original"` flag, the `linkSent` fix, pictures and descriptions; `askForStart` and its friends go.
7. Docs: PLAN.md (Decisions, How a device stays current, acceptance tests, Known risks), CLAUDE.md (Sync and
   HealthKit; the saved keys `localStore`, `linkPictures`, `Watch.json`, `Sync.json`), CHANGELOG.md.

## Known risks

- **Pushes on the watch are budgeted.** If plan edits lag, the hourly HealthKit step wake still fetches.
- **A watch workout reaches the Mac only through the iPhone.** The iPhone imports it when a push or step wake runs it.
- **`WatchPlans` over 10 KB** with many plans: the size test shows it. Then leave out the exercises' ids, or split the
  record per plan.
- **Moving the partner sync onto a shared engine** touches working code: acceptance tests F–K run again.
- **Pushes for SwiftData's changes** wake the watch more often than its zone changes. If that costs battery, limit
  the watch's pushes to the `Watch` zone with a zone subscription of its own.
