import AuthenticationServices
import CryptoKit
import Foundation
import Security
import UIKit

enum Keychain {
    static func set(_ value: String?, for key: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: key]
        SecItemDelete(base as CFDictionary)
        guard let value else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: key,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
}

struct DriveFile: Identifiable, Hashable, Decodable {
    let id: String
    let name: String
    let mimeType: String
    let size: String?
    let modifiedTime: String?

    var isFolder: Bool { mimeType == "application/vnd.google-apps.folder" }
    var isGoogleDoc: Bool { mimeType == "application/vnd.google-apps.document" }
    var ext: String { (name as NSString).pathExtension.lowercased() }

    var isBook: Bool {
        if isGoogleDoc { return true }
        if BookProcessor.supportedExtensions.contains(ext) { return true }
        return ["application/epub+zip", "application/pdf", "text/plain", "application/x-mobipocket-ebook"].contains(mimeType)
    }

    var byteSize: Int64? { size.flatMap { Int64($0) } }
}

private struct DriveList: Decodable {
    let files: [DriveFile]
    let nextPageToken: String?
}

private struct TokenResponse: Decodable {
    let access_token: String
    let expires_in: Double?
    let refresh_token: String?
}

private final class AuthPresenter: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap { $0.windows }.first { $0.isKeyWindow } ?? ASPresentationAnchor()
    }
}

@MainActor
final class GoogleDrive: ObservableObject {
    static let shared = GoogleDrive()

    @Published var clientID: String {
        didSet { UserDefaults.standard.set(clientID.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "googleClientID") }
    }
    @Published private(set) var isSignedIn: Bool
    @Published private(set) var accountEmail: String?

    private var accessToken: String?
    private var accessExpiry = Date.distantPast
    private var session: ASWebAuthenticationSession?
    private let presenter = AuthPresenter()

    private init() {
        clientID = UserDefaults.standard.string(forKey: "googleClientID") ?? ""
        isSignedIn = Keychain.get("google.refresh") != nil
        accountEmail = UserDefaults.standard.string(forKey: "googleEmail")
    }

    var isConfigured: Bool { cleanClientID.hasSuffix(".apps.googleusercontent.com") }
    private var cleanClientID: String { clientID.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Google's iOS OAuth clients use the reversed client ID as redirect scheme.
    private var redirectScheme: String {
        cleanClientID.split(separator: ".").reversed().joined(separator: ".")
    }
    private var redirectURI: String { "\(redirectScheme):/oauth2redirect" }

    // MARK: Sign in

    func signIn() async throws {
        guard isConfigured else { throw ReaderError("Add your Google OAuth client ID first.") }
        let verifierBytes = (0..<32).map { _ in UInt8.random(in: 0...255) }
        let verifier = Data(verifierBytes).base64URL
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        c.queryItems = [
            URLQueryItem(name: "client_id", value: cleanClientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "https://www.googleapis.com/auth/drive.readonly email"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
        ]
        let authURL = c.url!
        let scheme = redirectScheme
        let callback: URL = try await withCheckedThrowingContinuation { cont in
            let s = ASWebAuthenticationSession(url: authURL, callbackURLScheme: scheme) { url, error in
                if let url { cont.resume(returning: url) } else { cont.resume(throwing: error ?? ReaderError("Sign-in cancelled.")) }
            }
            s.presentationContextProvider = presenter
            s.prefersEphemeralWebBrowserSession = false
            session = s
            s.start()
        }
        session = nil
        guard let code = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "code" })?.value else {
            throw ReaderError("Google didn't return a sign-in code.")
        }
        let token = try await tokenRequest([
            "code": code, "client_id": cleanClientID, "redirect_uri": redirectURI,
            "grant_type": "authorization_code", "code_verifier": verifier,
        ])
        guard let refresh = token.refresh_token else { throw ReaderError("Google didn't return a refresh token.") }
        Keychain.set(refresh, for: "google.refresh")
        accessToken = token.access_token
        accessExpiry = Date().addingTimeInterval((token.expires_in ?? 3600) - 60)
        isSignedIn = true
        await loadEmail()
    }

    func signOut() {
        Keychain.set(nil, for: "google.refresh")
        accessToken = nil
        accessExpiry = .distantPast
        isSignedIn = false
        accountEmail = nil
        UserDefaults.standard.removeObject(forKey: "googleEmail")
    }

    private func tokenRequest(_ params: [String: String]) async throws -> TokenResponse {
        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        req.httpBody = params.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&").data(using: .utf8)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            let msg = String(data: data, encoding: .utf8) ?? ""
            if msg.contains("invalid_grant") { signOut(); throw ReaderError("Google session expired. Sign in again.") }
            throw ReaderError("Google sign-in failed: \(msg.prefix(200))")
        }
        return try JSONDecoder().decode(TokenResponse.self, from: data)
    }

    private func validToken() async throws -> String {
        if let t = accessToken, Date() < accessExpiry { return t }
        guard let refresh = Keychain.get("google.refresh") else {
            isSignedIn = false
            throw ReaderError("Sign in to Google Drive first.")
        }
        let token = try await tokenRequest(["client_id": cleanClientID, "refresh_token": refresh, "grant_type": "refresh_token"])
        accessToken = token.access_token
        accessExpiry = Date().addingTimeInterval((token.expires_in ?? 3600) - 60)
        return token.access_token
    }

    private func loadEmail() async {
        struct About: Decodable { struct User: Decodable { let emailAddress: String? }; let user: User? }
        guard let data = try? await get("https://www.googleapis.com/drive/v3/about?fields=user(emailAddress)"),
              let about = try? JSONDecoder().decode(About.self, from: data) else { return }
        accountEmail = about.user?.emailAddress
        UserDefaults.standard.set(accountEmail, forKey: "googleEmail")
    }

    private func get(_ urlString: String) async throws -> Data {
        guard let url = URL(string: urlString) else { throw ReaderError("Bad request.") }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(try await validToken())", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw ReaderError("Google Drive error (HTTP \(status)).") }
        return data
    }

    // MARK: Browsing

    enum Location: Hashable {
        case folder(id: String, name: String)
        case shared
        case recent
        case search(String)
    }

    func list(_ location: Location) async throws -> [DriveFile] {
        let fields = "nextPageToken,files(id,name,mimeType,size,modifiedTime)"
        var q: String
        var order = "folder,name_natural"
        switch location {
        case .folder(let id, _): q = "'\(id)' in parents and trashed=false"
        case .shared: q = "sharedWithMe=true and trashed=false"
        case .recent:
            q = "trashed=false and mimeType!='application/vnd.google-apps.folder'"
            order = "modifiedTime desc"
        case .search(let text):
            let esc = text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
            q = "name contains '\(esc)' and trashed=false"
        }
        var out: [DriveFile] = []
        var pageToken: String? = nil
        repeat {
            var c = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
            var items = [
                URLQueryItem(name: "q", value: q),
                URLQueryItem(name: "fields", value: fields),
                URLQueryItem(name: "orderBy", value: order),
                URLQueryItem(name: "pageSize", value: "200"),
                URLQueryItem(name: "supportsAllDrives", value: "true"),
                URLQueryItem(name: "includeItemsFromAllDrives", value: "true"),
            ]
            if let t = pageToken { items.append(URLQueryItem(name: "pageToken", value: t)) }
            c.queryItems = items
            let data = try await get(c.url!.absoluteString)
            let page = try JSONDecoder().decode(DriveList.self, from: data)
            out += page.files
            pageToken = page.nextPageToken
            if case .recent = location { break }
        } while pageToken != nil && out.count < 2000
        return out.filter { $0.isFolder || $0.isBook }
    }

    /// Downloads a Drive file to a temporary location. Google Docs are exported as EPUB.
    func download(_ file: DriveFile) async throws -> (URL, String) {
        let urlString: String
        var name = file.name
        if file.isGoogleDoc {
            urlString = "https://www.googleapis.com/drive/v3/files/\(file.id)/export?mimeType=application/epub%2Bzip"
            name += ".epub"
        } else {
            urlString = "https://www.googleapis.com/drive/v3/files/\(file.id)?alt=media&supportsAllDrives=true"
        }
        var req = URLRequest(url: URL(string: urlString)!)
        req.setValue("Bearer \(try await validToken())", forHTTPHeaderField: "Authorization")
        let (tmp, resp) = try await URLSession.shared.download(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw ReaderError("Download failed (HTTP \(status)).") }
        let dir = try BookStorage.makeTempDirectory()
        let dest = dir.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-"))
        try FileManager.default.moveItem(at: tmp, to: dest)
        return (dest, name)
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
