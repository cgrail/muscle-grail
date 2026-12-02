import Core
import SwiftData
import SwiftUI

/// An exercise's sets and reps as text, "3 × 10", or for cardio its sets and minutes, "1 × 15 min". A click opens them
/// to type or step; minutes above 0 make it cardio, and back to 0 (with no distance) counted in reps again.
struct TargetsButton: View {
    @Environment(\.modelContext) private var context
    let item: PlanItem
    @State private var editing = false

    var body: some View {
        Button { editing = true } label: {
            HStack(spacing: 4) {
                Text(verbatim: "\(item.targetSets)").fontWeight(.semibold)
                Text(verbatim: "× " + (item.isCardio ? minutesText(item.targetDuration) : "\(item.targetReps)")).foregroundStyle(.secondary)
            }
            .monospacedDigit()
            .contentShape(.rect)
        }
        #if os(iOS)
        .buttonStyle(.bordered)
        #else
        .buttonStyle(.plain)
        #endif
        .help("Click to change the sets and reps.")
        .popover(isPresented: $editing) {
            TargetsEditor(sets: item.targetSets, reps: item.isCardio ? nil : item.targetReps, minutes: Int(item.targetDuration / 60)) {
                context.setTargets(item, sets: $0)
            } setReps: {
                context.setTargets(item, reps: $0)
            } setMinutes: {
                context.setTargets(item, duration: Double($0) * 60)
            }
                .padding()
                .presentationCompactAdaptation(.popover)
        }
    }
}

/// Sets and reps, each a number to step to, or on the Mac to type, and for a plan's exercise its minutes. Nil leaves one out.
struct TargetsEditor: View {
    let sets: Int, reps: Int?
    var minutes: Int?
    let setSets: (Int) -> Void, setReps: (Int) -> Void
    var setMinutes: (Int) -> Void = { _ in }

    var body: some View {
        Grid(alignment: .leading) {
            GridRow {
                Text("Sets")
                count("Sets", sets, in: 1...20, set: setSets)
            }
            if let reps {
                GridRow {
                    Text("Reps")
                    count("Reps", reps, in: 1...100, set: setReps)
                }
            }
            if let minutes {
                GridRow {
                    Text("Minutes")
                    count("Minutes", minutes, in: 0...600, set: setMinutes)
                }
            }
        }
    }

    /// A typed number outside `range` lands on its nearest end.
    private func count(_ title: LocalizedStringKey, _ value: Int, in range: ClosedRange<Int>, set: @escaping (Int) -> Void) -> some View {
        let binding = Binding { value } set: { set(min(max($0, range.lowerBound), range.upperBound)) }
        return Stepper(value: binding, in: range) {
            #if os(iOS) // a number pad has no return key to commit a typed number with
            Text(verbatim: "\(value)").monospacedDigit().frame(minWidth: 44, alignment: .trailing)
            #else
            TextField(title, value: binding, format: .number)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 44)
            #endif
        }
    }
}

/// A cardio exercise's target distance, to step, or on the Mac to type.
struct DistanceTarget: View {
    @Environment(\.modelContext) private var context
    let item: PlanItem

    var body: some View {
        DistanceStepper(km: Binding { item.targetDistanceKm } set: { context.setTargets(item, distanceKm: $0) })
    }
}
