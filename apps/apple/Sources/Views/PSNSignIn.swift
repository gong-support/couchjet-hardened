import SwiftUI

/// The legacy sheet name is retained for existing callers; the hardened app never opens a PSN
/// login page. It accepts only the non-secret numeric or Base64 PSN account identifier.
struct PSNSignInSheet: View {
    var onSignedIn: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var account = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Local PlayStation account ID").font(.headline)
            Text("Enter your numeric PlayStation Network account ID, or the 8-byte Base64 account ID used by Chiaki-ng. This is not your username, password or the temporary pairing PIN.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("The hardened app only pairs and streams on your local network. It does not sign in to Sony or retain PSN tokens.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Account ID", text: $account)
                .textFieldStyle(.roundedBorder)
                .onChange(of: account) { error = nil }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Use Account ID", action: submit)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
                    .disabled(account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 480)
        .padFocusScope(.sheet) { dismiss() }
    }

    private func submit() {
        guard Pairing.setLocalAccount(account) else {
            error = "Enter a valid nonzero numeric or Base64 PSN account ID."
            return
        }
        account = ""
        onSignedIn()
        dismiss()
    }
}
