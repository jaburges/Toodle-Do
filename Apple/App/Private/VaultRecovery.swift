import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct RecoveryConfirmation: View {
    let code: String
    let confirm: () -> Void
    @State private var checking = false
    @State private var answer = ""
    @State private var saved = false

    private var suffix: String { String(code.filter { $0 != "=" }.suffix(8)) }

    var body: some View {
        Form {
            Section("Save your new recovery code") {
                Text("Keep this entire code offline, separate from encrypted backups. Anyone with both can open the vault. It won’t be shown again after setup.")
                if checking {
                    SecureField("Last 8 characters, ignoring trailing =", text: $answer)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    Button("Show code again") {
                        checking = false
                        answer = ""
                        saved = false
                    }
                } else {
                    Text(verbatim: code)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("If you copy it, clipboard history or another device may receive it. Never send it to an agent.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("Hide code and verify") { checking = true }
                }
            }
            if checking {
                Section {
                    Toggle("I stored the complete code safely and understand there is no password reset.", isOn: $saved)
                    Button("Finish setup", action: confirm)
                        .disabled(!saved || answer != suffix)
                } footer: {
                    Text("Enter the last eight characters from your saved copy, excluding any final = signs. Then export a new encrypted backup.")
                }
            }
            Section {
                Text("Locking before confirmation discards setup. No existing backup will be changed.")
                    .foregroundStyle(.secondary)
            }
        }
        .writingToolsBehavior(.disabled)
    }
}

@MainActor
struct RestoreVault: View {
    @ObservedObject var session: VaultSession
    @State private var code = ""
    @State private var choosing = false

    var body: some View {
        Form {
            Section("Restore an independent copy") {
                Text("Choose a trusted Toodle private backup, up to 128 MiB. The file stays unchanged. This device gets new keys and a NEW recovery code. Prior devices and agents have no access to the new copy.")
                Text("This doesn’t revoke access to the original vault or old backups. A valid backup can be out of date. No lists are merged or synced.")
            }
            Section("Original recovery code") {
                SecureField("TD1.…", text: $code)
                    .autocorrectionDisabled()
                    .writingToolsBehavior(.disabled)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                Button("Choose encrypted backup…") { choosing = true }
                    .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .navigationTitle("Restore vault")
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.data]) { result in
            switch result {
            case let .success(url):
                session.stage(backup: url, code: code.trimmingCharacters(in: .whitespacesAndNewlines))
                code = ""
            case .failure:
                session.error = "Couldn’t access the selected backup."
            }
        }
    }
}
