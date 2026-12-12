import SwiftData
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: ReaderSettings
    @EnvironmentObject private var drive: GoogleDrive
    @Environment(\.dismiss) private var dismiss
    @Query private var books: [Book]
    @AppStorage("appearance") private var appearance = 0

    var body: some View {
        NavigationStack {
            Form {
                Section("Appearance") {
                    Picker("App theme", selection: $appearance) {
                        Text("System").tag(0)
                        Text("Light").tag(1)
                        Text("Dark").tag(2)
                    }
                }
                Section("Reading") {
                    NavigationLink("Text & Layout") { ReaderAppearanceForm(isPDF: false).navigationTitle("Text & Layout") }
                    Toggle("Tap left edge for previous page", isOn: $settings.prefs.tapLeftGoesBack)
                    Toggle("Keep screen on while reading", isOn: $settings.prefs.keepAwake)
                    Toggle("Invert PDFs in dark themes", isOn: $settings.prefs.invertPDFInDark)
                }
                Section {
                    if drive.isSignedIn {
                        LabeledContent("Account", value: drive.accountEmail ?? "Signed in")
                        Button("Sign out", role: .destructive) { drive.signOut() }
                    }
                    TextField("OAuth client ID", text: $drive.clientID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.footnote.monospaced())
                } header: { Text("Google Drive") } footer: {
                    Text("See SETUP-GOOGLE-DRIVE.md in the repository for how to create a client ID.")
                }
                Section("Storage") {
                    LabeledContent("Books", value: "\(books.count)")
                    LabeledContent("Space used", value: ByteCountFormatter.string(fromByteCount: BookStorage.size(of: BookStorage.booksDirectory), countStyle: .file))
                }
                Section {
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
