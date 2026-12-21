import Foundation

enum Hotd0g {

    static func connect() -> Bool {
        guard let r = hd_connect() as? [AnyHashable: Any] else { return false }
        return (r["ok"] as? Bool) ?? false
    }

    static func grant(_ path: String) throws {
        if let _ = okDict(hd_fid_grant(path)) { return }
        if let _ = okDict(hd_grant(path)) { return }
        if path.hasPrefix("/private/var/mobile/Media") ||
           path.hasPrefix("/private/var/mobile/Containers") {
            if let _ = okDict(hd_photos_grant(path)) { return }
        }
        throw NSError(domain: "Hotd0g", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "grant failed for \(path)"
        ])
    }

    static func signingSummary() -> String {
        let info = Bundle.main.infoDictionary
        let id = info?["CFBundleIdentifier"] as? String ?? "?"
        let ver = info?["CFBundleShortVersionString"] as? String ?? "?"
        return "unsigned · \(id) \(ver)"
    }

    static func consumeSavedTokens() {
        // No persisted scopes — each grant consumes its own token.
    }

    private static func okDict(_ v: Any?) -> [AnyHashable: Any]? {
        guard let d = v as? [AnyHashable: Any],
              (d["ok"] as? Bool) == true else { return nil }
        return d
    }
}