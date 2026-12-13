import Foundation

/// Reads the provisioning profile the app was signed with, so the bundle ID can be
/// compared with the app ID the profile (and so the signature) is made for.
struct SigningInfo {
    let bundleID: String
    let profileAppID: String?
    let profileName: String?
    let teamID: String?

    static let current = SigningInfo()

    init() {
        bundleID = Bundle.main.bundleIdentifier ?? "—"
        guard let plist = SigningInfo.loadProfile() else {
            profileAppID = nil; profileName = nil; teamID = nil
            return
        }
        profileName = plist["Name"] as? String
        let entitlements = plist["Entitlements"] as? [String: Any]
        let full = entitlements?["application-identifier"] as? String
        let team = (entitlements?["com.apple.developer.team-identifier"] as? String)
            ?? (plist["TeamIdentifier"] as? [String])?.first
        teamID = team
        if let full, let dot = full.firstIndex(of: ".") {
            profileAppID = String(full[full.index(after: dot)...])
        } else {
            profileAppID = full
        }
    }

    var isWildcard: Bool { profileAppID?.hasSuffix("*") == true }

    /// nil when there is no profile to compare against.
    var matches: Bool? {
        guard let id = profileAppID else { return nil }
        if id == "*" { return true }
        if id.hasSuffix("*") { return bundleID.hasPrefix(String(id.dropLast())) }
        return id == bundleID
    }

    private static func loadProfile() -> [String: Any]? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex)
        else { return nil }
        let xml = data.subdata(in: start.lowerBound..<end.upperBound)
        return (try? PropertyListSerialization.propertyList(from: xml, format: nil)) as? [String: Any]
    }
}
