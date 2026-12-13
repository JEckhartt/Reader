import UIKit
import UniformTypeIdentifiers

/// UIKit document picker. Used instead of SwiftUI's .fileImporter, which silently drops
/// the selection when presented from inside a sheet.
@MainActor
final class DocumentPicker: NSObject, UIDocumentPickerDelegate {
    static let shared = DocumentPicker()
    private var completion: (([URL]) -> Void)?

    static var bookTypes: [UTType] {
        var t: [UTType] = [.epub, .pdf, .plainText, .text]
        if let m = UTType("com.amazon.mobi") { t.append(m) }
        t.append(.zip)
        for ext in ["mobi", "azw", "azw3", "prc", "kf8"] { if let u = UTType(filenameExtension: ext) { t.append(u) } }
        t.append(.data)
        return t
    }

    func present(completion: @escaping ([URL]) -> Void) {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: Self.bookTypes, asCopy: true)
        picker.allowsMultipleSelection = true
        picker.shouldShowFileExtensions = true
        picker.delegate = self
        self.completion = completion
        Self.topViewController()?.present(picker, animated: true)
    }

    func presentFolder(completion: @escaping (URL) -> Void) {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.allowsMultipleSelection = false
        picker.delegate = self
        self.completion = { urls in if let u = urls.first { completion(u) } }
        Self.topViewController()?.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let c = completion
        completion = nil
        c?(urls)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        completion = nil
    }

    /// True for copies the picker placed inside our own container (safe to delete after import).
    static func isOwnCopy(_ url: URL) -> Bool {
        let home = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.resolvingSymlinksInPath().path
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        return path.hasPrefix(home + "/")
    }

    static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap { $0.windows }.first { $0.isKeyWindow } ?? scenes.first?.windows.first
        var top = window?.rootViewController
        while let p = top?.presentedViewController, !p.isBeingDismissed { top = p }
        return top
    }
}
