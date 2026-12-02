import SwiftUI

/// The hardened fork has no automatic update client or upstream update channel.
struct UpdatesPage: View {
    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Couchjet Hardened", value: version)
                Text("Automatic updates are disabled. Obtain future builds from this fork only, and verify their provenance before installing.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
