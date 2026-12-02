import Foundation

// Cardio: an exercise done for a time and a distance instead of reps at a weight, like the elliptical trainer.
// A plan's exercise is cardio while it has a target duration or distance, a logged set while it has a duration or distance.

public extension PlanItem {
    var isCardio: Bool { targetDuration > 0 || targetDistanceKm > 0 }

    /// "3 × 10", or for cardio "1 × 15 min".
    var targetsText: String {
        "\(targetSets) × " + (isCardio ? minutesText(targetDuration) : "\(targetReps)")
    }
}

public extension LoggedSet {
    var isCardio: Bool { duration > 0 || distanceKm > 0 }

    /// "10 × 38 kg", or for cardio "15 min · 3 km".
    func text(in unit: WeightUnit) -> String {
        isCardio ? cardioText(duration: duration, distanceKm: distanceKm) : "\(reps) × \(unit.format(weightKg))"
    }
}

/// "15 min · 3 km" in the user's language, leaving out what is 0.
public func cardioText(duration: TimeInterval, distanceKm: Double) -> String {
    [duration > 0 ? minutesText(duration) : nil, distanceKm > 0 ? kmText(distanceKm) : nil].compactMap { $0 }.joined(separator: " · ")
}

/// "15 min", "90 min".
public func minutesText(_ duration: TimeInterval) -> String {
    Duration.seconds(duration).formatted(.units(allowed: [.minutes], width: .abbreviated))
}

/// "3 km", "2.5 km".
// shortcut: distances show in km only; add miles like `WeightUnit` once someone trains on a treadmill in miles
public func kmText(_ km: Double) -> String {
    Measurement(value: km, unit: UnitLength.kilometers)
        .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0...2))))
}
