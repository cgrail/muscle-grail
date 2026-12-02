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
            VStack(spacing: 8) {
                Stepper(value: $minutes, in: 0...600) { Text(verbatim: minutesText(Double(minutes) * 60)).font(.title3).minimumScaleFactor(0.5) }
                Stepper(value: $km, in: 0...500, step: 0.1) { Text(verbatim: kmText(km)).font(.title3).minimumScaleFactor(0.5) }
                Button("Log set \(number)", systemImage: "checkmark") {
                    dismiss()
                    onLog(Double(minutes) * 60, (km * 10).rounded() / 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
            }
        }
        .navigationTitle(Text("Set \(number)"))
    }
}
