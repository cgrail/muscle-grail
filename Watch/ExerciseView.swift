import Core
import SwiftData
import SwiftUI

/// One exercise of the running workout: its next set as prefilled (for cardio its time and distance), logged in one tap, adjusted first, or logged with all
/// the remaining sets at once. Below, the sets done, swiped to delete, and how to do it. `onDone` runs once its target
/// sets are logged, so three taps on Log set log the exercise and go back to the list.
struct ExerciseView: View {
    @Environment(\.modelContext) private var context
    @Query private var entries: [CatalogEntry]
    private let item: PlanItem
    @Binding private var workout: Workout?
    private let onDone: () -> Void
    @State private var adjusting = false
    @State private var photo: CGImage?

    init(item: PlanItem, workout: Binding<Workout?>, onDone: @escaping () -> Void) {
        (self.item, self.onDone) = (item, onDone)
        _workout = workout
        let id = item.exerciseID
        _entries = Query(filter: #Predicate { $0.id == id })
    }

    var body: some View {
        let done = workout?.sets(of: item.exerciseID) ?? []
        let next = context.nextSet(for: item, in: workout)
        let cardio = context.nextCardio(for: item, in: workout)
        let unit = context.weightUnit(of: item.exerciseID)
        List {
            Section {
                VStack(spacing: 2) {
                    ExerciseName(item.exerciseID).font(.headline).foregroundStyle(.orange)
                    Text("Set \(done.count + 1) of \(item.targetSets)").foregroundStyle(.cyan)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if item.isCardio {
                        Text(verbatim: cardioText(duration: cardio.duration, distanceKm: cardio.distanceKm)).font(.title3.bold())
                    } else {
                        Text(verbatim: "\(next.reps)").font(.title2.bold())
                        Text("reps").foregroundStyle(.secondary)
                        if next.weightKg > 0 {
                            Text(verbatim: "@ \(unit.number(next.weightKg))").font(.title2.bold())
                            Text(verbatim: unit.rawValue).foregroundStyle(.secondary)
                        }
                    }
                }
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity)
                Button("Log set \(done.count + 1)", systemImage: "checkmark") {
                    log(reps: next.reps, weightKg: next.weightKg, duration: cardio.duration, distanceKm: cardio.distanceKm)
                }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .listRowBackground(Color.clear)
                VStack { // side by side, German labels break mid-word
                    Button("Adjust", systemImage: "slider.horizontal.3") { adjusting = true }
                    if item.targetSets - done.count > 1 {
                        Button("Log all", systemImage: "checkmark.circle") {
                            workout = context.logRemaining(of: item, in: workout, reps: next.reps, weightKg: next.weightKg,
                                                           duration: cardio.duration, distanceKm: cardio.distanceKm)
                            onDone()
                        }
                        .foregroundStyle(.yellow)
                    }
                }
                .buttonStyle(.bordered)
                .font(.footnote)
                .listRowBackground(Color.clear)
            }
            if !done.isEmpty {
                Section("Done") {
                    ForEach(done) { set in
                        Text(verbatim: set.text(in: unit))
                            .swipeActions { Button("Delete", systemImage: "trash", role: .destructive) { context.undo(set) } }
                    }
                }
            }
            let steps = instructions(item.exerciseID, entry: entries.first)
            if photo != nil || !steps.isEmpty {
                Section("How to") {
                    if let photo {
                        Image(decorative: photo, scale: 1).resizable().scaledToFit().frame(maxHeight: 90)
                    }
                    ForEach(steps, id: \.self) { Text(verbatim: $0).font(.footnote) }
                }
            }
        }
        .sheet(isPresented: $adjusting) {
            NavigationStack {
                if item.isCardio {
                    AdjustCardioView(number: done.count + 1, duration: cardio.duration, distanceKm: cardio.distanceKm) {
                        log(reps: 0, weightKg: 0, duration: $0, distanceKm: $1)
                    }
                } else {
                    AdjustSetView(exerciseID: item.exerciseID, number: done.count + 1, reps: next.reps, weightKg: next.weightKg) {
                        log(reps: $0, weightKg: $1)
                    }
                }
            }
        }
        .task { photo = PhotoCache.shared.image(for: item.exerciseID, entry: entries.first) }
    }

    private func log(reps: Int, weightKg: Double, duration: TimeInterval = 0, distanceKm: Double = 0) {
        guard let workout = context.started(workout, for: item) else { return }
        self.workout = workout
        context.log(item.exerciseID, reps: reps, weightKg: weightKg, duration: duration, distanceKm: distanceKm, in: workout)
        if workout.sets(of: item.exerciseID).count >= item.targetSets { onDone() }
    }
}
