import Core
import SwiftUI

/// The build this watch runs, down to its commit, and how it syncs.
struct InfoView: View {
    var body: some View {
        let info = Bundle.main.infoDictionary ?? [:]
        List {
            LabeledContent("Version") {
                Text(verbatim: "\(info["CFBundleShortVersionString"] as? String ?? "") (\(info["CFBundleVersion"] as? String ?? ""))")
            }
            // Stamped into Info.plist by the watch target's build phase.
            LabeledContent("Commit") { Text(verbatim: info["GitCommit"] as? String ?? "–").monospaced() }
            SyncStatusView()
        }
        .navigationTitle("Info")
    }
}
