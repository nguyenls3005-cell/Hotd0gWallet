import Foundation

enum Hotd0g {

    static func connect() -> Bool {
        connectDetail().0
    }

    static func connectDetail() -> (ok: Bool, detail: String) {
        guard let r = hd_connect() as? [AnyHashable: Any] else {
            return (false, "hd_connect trả nil")
        }
        let ok = (r["ok"] as? Bool) ?? false
        let control = (r["control"] as? String) ?? "?"
        let err = (r["error"] as? String) ?? ""
        return (ok, ok ? "control=\(control)" : "control=\(control) · \(err)")
    }

    static func grant(_ path: String) throws {
        if okDict(hd_fid_grant(path)) != nil { return }
        if okDict(hd_grant(path)) != nil { return }
        if path.hasPrefix("/private/var/mobile/Media") ||
           path.hasPrefix("/private/var/mobile/Containers") {
            if okDict(hd_photos_grant(path)) != nil { return }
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

    static func consumeSavedTokens() {}

    private static func okDict(_ v: Any?) -> [AnyHashable: Any]? {
        guard let d = v as? [AnyHashable: Any],
              (d["ok"] as? Bool) == true else { return nil }
        return d
    }
}