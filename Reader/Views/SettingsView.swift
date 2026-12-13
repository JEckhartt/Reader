import SwiftData
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: ReaderSettings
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
                Section("Storage") {
                    LabeledContent("Books", value: "\(books.count)")
                    LabeledContent("Space used", value: ByteCountFormatter.string(fromByteCount: BookStorage.size(of: BookStorage.booksDirectory), countStyle: .file))
                }
                SigningSection()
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

private struct SigningSection: View {
    private let info = SigningInfo.current

    var body: some View {
        Section {
            CopyRow(label: "Bundle ID", value: info.bundleID)
            CopyRow(label: "Signed for", value: info.profileAppID ?? "No profile found")
            if let name = info.profileName { CopyRow(label: "Profile", value: name) }
            if let team = info.teamID { CopyRow(label: "Team", value: team) }
            if let match = info.matches {
                LabeledContent("Status") {
                    Text(match ? "Match" : "Mismatch")
                        .foregroundStyle(match ? .green : .red)
                }
            }
        } header: {
            Text("Signing")
        } footer: {
            Text("Long-press a value to copy it.")
        }
    }
}

private struct CopyRow: View {
    let label: String
    let value: String

    var body: some View {
        LabeledContent(label) {
            Text(value).font(.footnote.monospaced()).textSelection(.enabled)
        }
        .contextMenu {
            Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = value }
        }
    }
}
