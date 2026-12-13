import SwiftData
import SwiftUI
import UniformTypeIdentifiers

enum PickerMode {
    case files, folder
}

enum BookTypes {
    static var all: [UTType] {
        var t: [UTType] = [.epub, .pdf, .plainText, .text]
        if let m = UTType("com.amazon.mobi") { t.append(m) }
        for ext in ["mobi", "azw", "azw3", "prc", "kf8"] { if let u = UTType(filenameExtension: ext) { t.append(u) } }
        t.append(.data)
        return t
    }
}

/// Items of the "+" menu.
struct AddBooksMenuItems: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var importer: BookImporter
    @Environment(\.modelContext) private var context
    var body: some View {
        if let name = importer.libraryFolderName {
            Button { importer.rescanLibraryFolder(context: context) } label: {
                Label("Rescan “\(name)”", systemImage: "arrow.clockwise")
            }
            .disabled(importer.busy)
            Divider()
        }
        Button { app.present(.files) } label: { Label("Import Files", systemImage: "doc") }
        Button { app.present(.folder) } label: { Label("Import Folder", systemImage: "folder") }
        Button { app.showLinkPrompt = true } label: { Label("From Link", systemImage: "link") }
    }
}
