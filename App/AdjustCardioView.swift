import Core
import SwiftUI

/// A cardio set that differs from the prefill: step its minutes and distance, then log it. The next one prefills from it
/// (`nextCardio`).
struct AdjustCardioView: View {
    @Environment(\.dismiss) private var dismiss
    private let number: Int
    private let onLog: (TimeInterval, Double) -> Void
    @State private var minutes: Int
    @State private var km: Double

    init(number: Int, duration: TimeInterval, distanceKm: Double, onLog: @escaping (TimeInterval, Double) -> Void) {
        (self.number, self.onLog) = (number, onLog)
        _minutes = State(initialValue: Int((duration / 60).rounded()))
        _km = State(initialValue: distanceKm)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                StepCard("Minutes", down: "1", up: "1") {
                    Text(verbatim: "\(minutes)").font(.title.bold().monospacedDigit()).foregroundStyle(.tint)
                } onDown: { minutes = max(minutes - 1, 0) } onUp: { minutes = min(minutes + 1, 600) }
                .tint(.orange)
                StepCard("Distance", down: kmText(0.1), up: kmText(0.1)) {
                    Text(verbatim: kmText(km)).font(.title.bold().monospacedDigit()).foregroundStyle(.tint)
                } onDown: { km = max(((km - 0.1) * 10).rounded() / 10, 0) } onUp: { km = ((km + 0.1) * 10).rounded() / 10 }
                .tint(.cyan)
                Button {
                    dismiss()
                    onLog(Double(minutes) * 60, km)
                } label: {
                    Label("Log set \(number)", systemImage: "checkmark").font(.headline).foregroundStyle(.black).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(.green)
            }
            .padding()
        }
        .navigationTitle(Text("Set \(number)"))
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
    }
}
