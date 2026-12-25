import Foundation
import MachO
import ObjectiveC

/// Makes the Files picker work when the app is signed for a different app ID than its own.
///
/// Signing tools can keep Reader's bundle ID while signing it with a profile made for
/// another app ID. The picker introduces the app to iOS by its bundle ID, iOS compares that
/// with the ID in the signature, and when they differ it never hands over the selection:
/// Open does nothing. Here the picker gets the ID the app was really signed with.
///
/// Uses private API (fine for sideloading, not for the App Store). Does nothing when the two
/// IDs already match, or when the class or method isn't there.
enum SignedIdentity {
    static func fixFilePicker() {
        guard let own = Bundle.main.bundleIdentifier, let signed = appID, signed != own else { return }
        for name in ["DocumentManager", "DocumentManagerCore"] {
            dlopen("/System/Library/PrivateFrameworks/\(name).framework/\(name)", RTLD_NOW)
        }
        for i in 0..<_dyld_image_count() {
            guard let image = _dyld_get_image_name(i), String(cString: image).contains("/DocumentManager") else { continue }
            var count: UInt32 = 0
            guard let names = objc_copyClassNamesForImage(image, &count) else { continue }
            for n in 0..<Int(count) {
                if let cls = objc_lookUpClass(names[n]) { replaceHostID(in: cls, own: own, signed: signed) }
            }
            free(names)
        }
    }

    /// The app ID in this app's signature ("TEAMID.com.example.app" → "com.example.app"),
    /// or nil when it can't be read or covers any app ("TEAMID.*").
    static var appID: String? {
        typealias Create = @convention(c) (UnsafeRawPointer?) -> UnsafeMutableRawPointer?
        typealias Copy = @convention(c) (UnsafeRawPointer, UnsafeRawPointer, UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer?
        guard let security = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_NOW),
              let createSymbol = dlsym(security, "SecTaskCreateFromSelf"),
              let copySymbol = dlsym(security, "SecTaskCopyValueForEntitlement"),
              let task = unsafeBitCast(createSymbol, to: Create.self)(nil) else { return nil }
        defer { Unmanaged<AnyObject>.fromOpaque(task).release() }
        let key = "application-identifier" as NSString
        let value = withExtendedLifetime(key) {
            unsafeBitCast(copySymbol, to: Copy.self)(task, Unmanaged.passUnretained(key).toOpaque(), nil)
        }
        guard let value, let full = Unmanaged<AnyObject>.fromOpaque(value).takeRetainedValue() as? String,
              let dot = full.firstIndex(of: ".") else { return nil }
        let id = String(full[full.index(after: dot)...])
        return id.isEmpty || id.contains("*") ? nil : id
    }

    /// Wherever this class stores or returns the host app's ID, swap the bundle ID for the signed one.
    private static func replaceHostID(in cls: AnyClass, own: String, signed: String) {
        var count: UInt32 = 0
        guard let methods = class_copyMethodList(cls, &count) else { return }
        defer { free(methods) }
        for i in 0..<Int(count) {
            let method = methods[i]
            let selector = method_getName(method)
            switch NSStringFromSelector(selector) {
            case "setHostIdentifier:":
                guard takesObject(method) else { continue }
                typealias Setter = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
                let original = unsafeBitCast(method_getImplementation(method), to: Setter.self)
                let block: @convention(block) (AnyObject, AnyObject?) -> Void = { object, value in
                    let isOwn = (value as? String) == own
                    original(object, selector, isOwn ? signed as NSString : value)
                }
                method_setImplementation(method, imp_implementationWithBlock(unsafeBitCast(block, to: AnyObject.self)))
            case "hostIdentifier":
                guard returnsObject(method) else { continue }
                typealias Getter = @convention(c) (AnyObject, Selector) -> AnyObject?
                let original = unsafeBitCast(method_getImplementation(method), to: Getter.self)
                let block: @convention(block) (AnyObject) -> AnyObject? = { object in
                    let value = original(object, selector)
                    let isOwn = (value as? String) == own
                    return isOwn ? signed as NSString : value
                }
                method_setImplementation(method, imp_implementationWithBlock(unsafeBitCast(block, to: AnyObject.self)))
            default:
                continue
            }
        }
    }

    private static func takesObject(_ method: Method) -> Bool {
        guard let type = method_copyArgumentType(method, 2) else { return false }
        defer { free(type) }
        return type[0] == 0x40   // "@"
    }

    private static func returnsObject(_ method: Method) -> Bool {
        let type = method_copyReturnType(method)
        defer { free(type) }
        return type[0] == 0x40   // "@"
    }
}
