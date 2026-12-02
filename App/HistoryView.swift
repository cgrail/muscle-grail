import Core
import SwiftData
import SwiftUI

struct HistoryView: View {
    @Query(Workout.history) private var workouts: [Workout]
    @State private var opened: OpenedPeriod?

    var body: some View {
        NavigationStack {
            List {
                ActivitySection(workouts: workouts)
                StatsSection(workouts: workouts, opened: $opened)
                Section("Workouts") { PeriodLinks(workouts: workouts, period: .year) }
            }
            .navigationTitle("History")
            .navigationDestination(item: $opened) { PeriodHistory(period: $0.period, interval: $0.interval) }
            #if os(macOS)
            .toolbar { GymBookMenu() }
            #else
            .toolbar { SettingsButton() }
            #endif
        }
    }
}

/// A workout's title, start, and each exercise with its sets.
struct WorkoutSummary: View {
    @Environment(\.modelContext) private var context
    let workout: Workout

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(workout.title).font(.headline)
            Text(workout.start, format: .dateTime.weekday().day().month().hour().minute())
                .font(.subheadline).foregroundStyle(.secondary)
            ForEach(workout.exercises, id: \.id) { exercise in
                HStack(spacing: 0) {
                    ExerciseName(exercise.id)
                    let unit = context.weightUnit(of: exercise.id)
                    if exercise.sets.contains(where: \.isCardio) {
                        Text(verbatim: ": \(exercise.sets.map { $0.text(in: unit) }.joined(separator: "  "))")
                    } else {
                        Text(verbatim: ": \(exercise.sets.map { "\($0.reps)×\(unit.number($0.weightKg))" }.joined(separator: "  ")) \(unit.rawValue)")
                    }
                }
            }
        }
    }
}
