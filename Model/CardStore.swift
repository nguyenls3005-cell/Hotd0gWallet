import Foundation
import UIKit
import CryptoKit

enum CardStoreError: LocalizedError {
    case lease(String)
    case list(String)
    case io(String)
    case noCards

    var errorDescription: String? {
        switch self {
        case .lease(let s): return "Không lấy được quyền: " + s
        case .list(let s): return "Không liệt kê được thẻ: " + s
        case .io(let s): return "Đọc/ghi lỗi: " + s
        case .noCards: return "Không tìm thấy file .pkpass nào trong Passes"
        }
    }
}

final class CardStore {
    static let shared = CardStore()

    private let fm = FileManager.default
    private(set) var cardsRoot: String?
    private(set) var passesRoot: String?
    private(set) var accessMethod = "hotd0g"
    private let backupThumbCache = NSCache<NSString, UIImage>()

    private let candidates = [
        "/private/var/mobile/Library/Passes/Cards",
        "/private/var/mobile/Library/Passes",
    ]

    private var documents: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    private var baseDirectory: URL {
        documents.appendingPathComponent("CardFace", isDirectory: true)
    }
    private var backupsDirectory: URL {
        baseDirectory.appendingPathComponent("Backups", isDirectory: true)
    }
    private var indexURL: URL {
        baseDirectory.appendingPathComponent("applied.json")
    }

    // MARK: - lease

    @discardableResult
    func acquire() throws -> String {
        if let root = cardsRoot, fm.fileExists(atPath: root) {
            if let pr = passesRoot { try? Hotd0g.grant(pr) }
            return root
        }
        var failures: [String] = []
        for candidate in candidates {
            do {
                try Hotd0g.grant(candidate)
            } catch {
                failures.append("\(candidate): \(error.localizedDescription)")
                continue
            }
            var root = candidate
            if candidate.hasSuffix("/Passes"),
               fm.fileExists(atPath: candidate + "/Cards") {
                root = candidate + "/Cards"
            }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue else {
                failures.append("\(candidate): grant acquired but dir couldn't be opened")
                continue
            }
            cardsRoot = root
            passesRoot = (root as NSString).deletingLastPathComponent
            if let pr = passesRoot { try? Hotd0g.grant(pr) }   // sqlite nằm ở Passes/, phải cấp riêng
            accessMethod = "hotd0g · LocalStorage fid"
            SamaeLog.shared.append("[wallet] grant \(root) + \(passesRoot ?? "-")")
            return root
        }
        SamaeLog.shared.append("[wallet] lease failed: " + failures.joined(separator: " | "))
        throw CardStoreError.lease(failures.joined(separator: " | "))
    }

    // MARK: - scan

    func scan() throws -> [WalletCard] {
        let root = try acquire()
        let names: [String]
        do {
            names = try fm.contentsOfDirectory(atPath: root)
        } catch {
            throw CardStoreError.list(error.localizedDescription)
        }
        let applied = loadAppliedIndex()
        var cards: [WalletCard] = []
        for name in names.sorted() where name.hasSuffix(".pkpass") {
            let id = String(name.dropLast(".pkpass".count))
            let dir = root + "/" + name
            let meta = readPassJSON(dir)
            let art = readFirstArt(dir)
            let thumb = art.flatMap(Skins.image(fromArt:)).flatMap { Skins.thumbnail(fromImage: $0) }
            let hash = art.map { Self.digest($0) } ?? "-"
            cards.append(WalletCard(
                id: id,
                directory: dir,
                organization: meta.organization,
                title: meta.title,
                network: meta.network,
                passType: meta.passType,
                serialNumber: meta.serialNumber,
                thumbnailPNG: thumb,
                appliedAt: applied[id].map { Date(timeIntervalSince1970: $0) },
                artworkHash: hash
            ))
        }
        if cards.isEmpty { throw CardStoreError.noCards }
        SamaeLog.shared.append("[wallet] scan: \(cards.count) pass(es) in \(root)")
        return cards
    }

    // MARK: - artwork + suffix helpers

    func artworkImage(for card: WalletCard) -> UIImage? {
        guard let data = readFirstArt(card.directory) else { return nil }
        return Skins.image(fromArt: data)
    }

    func readSuffix(for card: WalletCard) throws -> String? {
        _ = try acquire()
        guard let pr = passesRoot, !card.serialNumber.isEmpty else { return nil }
        try? Hotd0g.grant(pr)
        let path = pr + "/passes23.sqlite"
        guard fm.fileExists(atPath: path) else { return nil }
        return try Passes23Store(dbPath: path).readSuffix(serialNumber: card.serialNumber)
    }

    // MARK: - apply

    struct ApplyResult {
        let written: Int
        let artworkHash: String
        let backupID: String?
        let suffixChanged: Bool
        let artworkChanged: Bool
        let suffixBefore: String?
        let suffixAfter: String?
    }

    func apply(pngData: Data?,
               to card: WalletCard,
               newSuffix: String?,
               log: @escaping (String) -> Void) throws -> ApplyResult {

        let root = try acquire()
        let passDir = root + "/" + card.id + ".pkpass"
        guard fm.fileExists(atPath: passDir) else {
            throw CardStoreError.io("\(passDir) không tồn tại")
        }

        var skins: [String: Data] = [:]
        if let pngData = pngData {
            guard let image = UIImage(data: pngData) else {
                throw CardStoreError.io("Ảnh không đọc được (\(pngData.count) B)")
            }
            let pxW = Int(image.size.width * image.scale)
            let pxH = Int(image.size.height * image.scale)
            log("Ảnh nguồn: \(pxW)×\(pxH) px (\(pngData.count) B)")
            let plan = Self.artPlan(in: passDir, image: image, fileManager: fm)
            guard !plan.isEmpty else {
                throw CardStoreError.io("Thẻ chỉ có icon/logo — không có file nền để thay")
            }
            for item in plan { skins[item.name] = item.data }
            log("Sinh \(skins.count) file nền:")
            for (name, data) in skins.sorted(by: { $0.key < $1.key }) {
                log("  → \(name): \(data.count) B, sha256=\(Self.digest(data).prefix(12))")
            }
        } else {
            log("Không đổi ảnh")
        }

        var sqlitePath: String? = nil
        var suffixWillChange = false
        var originalSuffix: String? = nil
        if let newSuffix = newSuffix {
            guard !card.serialNumber.isEmpty else {
                throw CardStoreError.io("pass.json không có serialNumber — không đổi được số")
            }
            guard let pr = passesRoot else {
                throw CardStoreError.io("passesRoot chưa có")
            }
            try? Hotd0g.grant(pr)
            let dbPath = pr + "/passes23.sqlite"
            guard fm.fileExists(atPath: dbPath) else {
                throw CardStoreError.io("Không tìm thấy \(dbPath)")
            }
            sqlitePath = dbPath
            let sqlite = Passes23Store(dbPath: dbPath)
            originalSuffix = try sqlite.readSuffix(serialNumber: card.serialNumber)
            log("SQLite đọc: serial='\(card.serialNumber)' → '\(originalSuffix ?? "NULL")'")
            suffixWillChange = (originalSuffix ?? "") != newSuffix
            if suffixWillChange {
                log("SQLite sẽ đổi: '\(originalSuffix ?? "NULL")' → '\(newSuffix)'")
            } else {
                log("SQLite: không đổi (đã là '\(newSuffix)')")
            }
        } else {
            log("Không đổi số")
        }

        guard !skins.isEmpty || suffixWillChange else {
            throw CardStoreError.io("Không có thay đổi nào")
        }

        let stamp = Self.stamp()
        let backupID = "\(card.id)-\(stamp)-\(UUID().uuidString)"
        let backupDir = backupsDirectory.appendingPathComponent(backupID, isDirectory: true)
        var entries: [BackupManifest.Entry] = []
        var published = false
        defer { if !published { try? fm.removeItem(at: backupDir) } }

        try fm.createDirectory(at: backupDir.appendingPathComponent("files"),
                               withIntermediateDirectories: true)

        for (name, _) in skins.sorted(by: { $0.key < $1.key }) {
            let target = passDir + "/" + name
            let existed = fm.fileExists(atPath: target)
            if existed {
                let stored = "skin__" + name
                do {
                    try fm.copyItem(atPath: target,
                                    toPath: backupDir.appendingPathComponent("files/" + stored).path)
                } catch {
                    throw CardStoreError.io("Backup \(name) lỗi: \(error.localizedDescription)")
                }
            }
            entries.append(.init(kind: "skin", target: name, existed: existed,
                                 storage: existed ? "skin__" + name : nil))
        }

        if suffixWillChange {
            let sanitized = card.serialNumber.replacingOccurrences(of: "/", with: "_")
            let stored = "sqlite__\(sanitized).txt"
            let backupValue = originalSuffix ?? ""
            do {
                try Data(backupValue.utf8).write(
                    to: backupDir.appendingPathComponent("files/" + stored))
            } catch {
                throw CardStoreError.io("Backup số lỗi: \(error.localizedDescription)")
            }
            entries.append(.init(
                kind: "sqlite",
                target: "passes23.sqlite|serial=\(card.serialNumber)",
                existed: originalSuffix != nil,
                storage: stored
            ))
        }

        var cacheTargets: [URL] = []
        for ext in [".cache", ".pkcache"] {
            let cacheDir = root + "/" + card.id + ext
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: cacheDir, isDirectory: &isDir), isDir.boolValue else { continue }
            for leaf in ["FrontFace", "Preview", "PlaceHolder"] {
                let target = cacheDir + "/" + leaf
                let existed = fm.fileExists(atPath: target)
                if existed {
                    let url = URL(fileURLWithPath: target)
                    guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                        throw CardStoreError.io("Cache không phải file: \(leaf)")
                    }
                    let stored = "cache__\(ext)__\(leaf)"
                    try fm.copyItem(atPath: target,
                                    toPath: backupDir.appendingPathComponent("files/" + stored).path)
                }
                entries.append(.init(kind: "cache", target: "\(ext)|\(leaf)",
                                     existed: existed,
                                     storage: existed ? "cache__\(ext)__\(leaf)" : nil))
                cacheTargets.append(URL(fileURLWithPath: target))
            }
        }

        let manifest = BackupManifest(id: backupID, cardID: card.id,
                                      cardName: card.displayName,
                                      createdAt: Date().timeIntervalSince1970,
                                      direction: "flash", entries: entries)
        try JSONEncoder().encode(manifest).write(
            to: backupDir.appendingPathComponent("manifest.json"), options: .atomic)
        published = true
        log("Backup: \(backupID) (\(entries.count) mục)")

        var written = 0
        if !skins.isEmpty {
            for (name, data) in skins.sorted(by: { $0.key < $1.key }) {
                let target = passDir + "/" + name
                do {
                    try data.write(to: URL(fileURLWithPath: target))
                    written += 1
                } catch {
                    throw CardStoreError.io("Ghi \(name) lỗi: \(error.localizedDescription)")
                }
            }
            log("Đã ghi \(written)/\(skins.count) file nền")
        }

        var suffixChanged = false
        var suffixAfter: String? = originalSuffix
        if suffixWillChange, let newSuffix = newSuffix, let dbPath = sqlitePath {
            let sqlite = Passes23Store(dbPath: dbPath)
            try sqlite.writeSuffix(serialNumber: card.serialNumber, newSuffix: newSuffix)
            let readback = try sqlite.readSuffix(serialNumber: card.serialNumber)
            log("SQLite ghi: '\(originalSuffix ?? "NULL")' → '\(newSuffix)', readback='\(readback ?? "NULL")'")
            if (readback ?? "") != newSuffix {
                throw CardStoreError.io("Readback sqlite không khớp: expect '\(newSuffix)', got '\(readback ?? "NULL")'")
            }
            suffixChanged = true
            suffixAfter = readback
        }

        if !cacheTargets.isEmpty {
            let corrupted = Data("corrupted".utf8)
            for target in cacheTargets { try corrupted.write(to: target) }
            log("Đã invalidate \(cacheTargets.count) file cache")
        }

        if !skins.isEmpty {
            var verified = 0
            for (name, expected) in skins {
                let actual = try Data(contentsOf: URL(fileURLWithPath: passDir + "/" + name))
                guard actual == expected else {
                    throw CardStoreError.io("Readback \(name) không khớp")
                }
                verified += 1
            }
            log("Xác minh \(verified)/\(skins.count) file nền OK")
        }

        let primary: Data
        if !skins.isEmpty {
            primary = skins["cardBackgroundCombined@3x.png"]
                ?? skins["cardBackgroundCombined@2x.png"]
                ?? skins["cardBackgroundCombined.pdf"]
                ?? skins.first?.value ?? Data()
        } else {
            primary = readFirstArt(passDir) ?? Data()
        }
        let hash = Self.digest(primary)
        log("Artwork hash hiện tại: \(hash.prefix(16))…")

        if !skins.isEmpty {
            var index = loadAppliedIndex()
            index[card.id] = Date().timeIntervalSince1970
            saveAppliedIndex(index)
            pruneBackups(cardID: card.id, keep: 8)
        }

        return ApplyResult(written: written, artworkHash: hash,
                           backupID: backupID,
                           suffixChanged: suffixChanged,
                           artworkChanged: !skins.isEmpty,
                           suffixBefore: originalSuffix, suffixAfter: suffixAfter)
    }

    // MARK: - manual snapshot (no changes)

    func snapshot(card: WalletCard, log: @escaping (String) -> Void) throws -> String {
        let root = try acquire()
        let passDir = root + "/" + card.id + ".pkpass"
        guard fm.fileExists(atPath: passDir) else {
            throw CardStoreError.io("\(passDir) không tồn tại")
        }
        let names = (try? fm.contentsOfDirectory(atPath: passDir)) ?? []
        let skinNames = names.filter { Self.artKind(for: $0) != nil }.sorted()
        guard !skinNames.isEmpty else {
            throw CardStoreError.io("Không tìm thấy file nền trong \(passDir)")
        }

        var originalSuffix: String? = nil
        var sqliteFound = false
        if !card.serialNumber.isEmpty, let pr = passesRoot {
            try? Hotd0g.grant(pr)
            let dbPath = pr + "/passes23.sqlite"
            if fm.fileExists(atPath: dbPath) {
                sqliteFound = true
                originalSuffix = try Passes23Store(dbPath: dbPath)
                    .readSuffix(serialNumber: card.serialNumber)
            }
        }

        let backupID = "\(card.id)-\(Self.stamp())-snapshot-\(UUID().uuidString)"
        let backupDir = backupsDirectory.appendingPathComponent(backupID, isDirectory: true)
        var entries: [BackupManifest.Entry] = []
        var published = false
        defer { if !published { try? fm.removeItem(at: backupDir) } }

        try fm.createDirectory(at: backupDir.appendingPathComponent("files"),
                               withIntermediateDirectories: true)
        for name in skinNames {
            let target = passDir + "/" + name
            let stored = "skin__" + name
            try fm.copyItem(atPath: target,
                            toPath: backupDir.appendingPathComponent("files/" + stored).path)
            let size = ((try? fm.attributesOfItem(atPath: target))?[.size] as? NSNumber)?.intValue ?? 0
            log("  backup \(name) (\(size) B)")
            entries.append(.init(kind: "skin", target: name, existed: true, storage: stored))
        }
        if sqliteFound {
            let sanitized = card.serialNumber.replacingOccurrences(of: "/", with: "_")
            let stored = "sqlite__\(sanitized).txt"
            try Data((originalSuffix ?? "").utf8).write(
                to: backupDir.appendingPathComponent("files/" + stored))
            entries.append(.init(kind: "sqlite",
                                 target: "passes23.sqlite|serial=\(card.serialNumber)",
                                 existed: originalSuffix != nil, storage: stored))
            log("  backup số: '\(originalSuffix ?? "NULL")'")
        }

        let manifest = BackupManifest(id: backupID, cardID: card.id,
                                      cardName: card.displayName,
                                      createdAt: Date().timeIntervalSince1970,
                                      direction: "snapshot", entries: entries)
        try JSONEncoder().encode(manifest).write(
            to: backupDir.appendingPathComponent("manifest.json"), options: .atomic)
        published = true
        log("Backup thủ công: \(entries.count) mục → \(backupID)")
        return backupID
    }

    // MARK: - backups

    func backups() -> [BackupEntry] {
        guard let dirs = try? fm.contentsOfDirectory(at: backupsDirectory, includingPropertiesForKeys: nil) else {
            return []
        }
        var out: [BackupEntry] = []
        for dir in dirs {
            let manifestURL = dir.appendingPathComponent("manifest.json")
            guard let data = try? Data(contentsOf: manifestURL),
                  let manifest = try? JSONDecoder().decode(BackupManifest.self, from: data) else { continue }
            out.append(BackupEntry(
                id: manifest.id,
                cardID: manifest.cardID,
                cardName: manifest.cardName,
                createdAt: Date(timeIntervalSince1970: manifest.createdAt),
                fileCount: manifest.entries.filter { $0.existed }.count,
                direction: manifest.direction
            ))
        }
        return out.sorted { $0.createdAt > $1.createdAt }
    }

    /// Đọc ảnh gốc đã lưu trong backup (từ file skin__...), trả thumbnail 240px.
    func backupArtwork(backupID: String) -> UIImage? {
        if let cached = backupThumbCache.object(forKey: backupID as NSString) { return cached }
        let dir = backupsDirectory.appendingPathComponent(backupID, isDirectory: true)
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("manifest.json")),
              let manifest = try? JSONDecoder().decode(BackupManifest.self, from: data) else { return nil }
        let skinEntries = manifest.entries.filter { $0.kind == "skin" && $0.existed }
        let ordered = skinEntries.sorted { a, b in
            let pa = Self.artNames.firstIndex(of: a.target) ?? Int.max
            let pb = Self.artNames.firstIndex(of: b.target) ?? Int.max
            return pa < pb
        }
        for e in ordered {
            guard let storage = e.storage, !storage.contains("/") else { continue }
            let url = dir.appendingPathComponent("files/" + storage)
            guard let bytes = try? Data(contentsOf: url),
                  let img = Skins.image(fromArt: bytes) else { continue }
            let thumb = Self.smallThumb(img)
            backupThumbCache.setObject(thumb, forKey: backupID as NSString)
            return thumb
        }
        return nil
    }

    private static func smallThumb(_ img: UIImage, width: CGFloat = 240) -> UIImage {
        let height = width * 969.0 / 1536.0
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: fmt).image { _ in
            let sa = img.size.width / img.size.height
            let ca = width / height
            var w: CGFloat, h: CGFloat
            if sa > ca { h = height; w = height * sa } else { w = width; h = width / sa }
            img.draw(in: CGRect(x: (width - w) / 2, y: (height - h) / 2, width: w, height: h))
        }
    }

    @discardableResult
    func restore(backupID: String, log: @escaping (String) -> Void) throws -> Int {
        let root = try acquire()
        let dir = backupsDirectory.appendingPathComponent(backupID, isDirectory: true)
        let manifestURL = dir.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(BackupManifest.self, from: data) else {
            throw CardStoreError.io("Không đọc được manifest backup")
        }
        let passDir = root + "/" + manifest.cardID + ".pkpass"
        guard fm.fileExists(atPath: passDir) else {
            throw CardStoreError.io("\(passDir) không còn")
        }
        guard manifest.id == backupID, !manifest.cardID.contains("/"),
              manifest.entries.contains(where: { $0.kind == "skin" || $0.kind == "sqlite" }) else {
            throw CardStoreError.io("Manifest backup không hợp lệ")
        }

        enum Op {
            case writeFile(URL, Data)
            case deleteFile(URL)
            case restoreSuffix(serial: String, value: String?)
        }
        var ops: [Op] = []

        for entry in manifest.entries {
            switch entry.kind {
            case "skin":
                guard !entry.target.contains("/"), Self.artKind(for: entry.target) != nil else {
                    throw CardStoreError.io("Tên file nền trong manifest không hợp lệ")
                }
                let target = URL(fileURLWithPath: passDir).appendingPathComponent(entry.target)
                if entry.existed {
                    guard let storage = entry.storage, !storage.contains("/") else {
                        throw CardStoreError.io("Thiếu tên file backup")
                    }
                    let source = dir.appendingPathComponent("files/" + storage)
                    let original = try StoredFile.readIfPresent(source)
                    guard let original, !original.isEmpty else {
                        throw CardStoreError.io("Thiếu backup file nền: \(entry.target)")
                    }
                    ops.append(.writeFile(target, original))
                } else if fm.fileExists(atPath: target.path) {
                    ops.append(.deleteFile(target))
                }

            case "cache":
                let parts = entry.target.components(separatedBy: "|")
                guard parts.count == 2,
                      [".cache", ".pkcache"].contains(parts[0]),
                      ["FrontFace", "Preview", "PlaceHolder"].contains(parts[1]) else {
                    throw CardStoreError.io("Cache entry không hợp lệ")
                }
                let cacheDir = root + "/" + manifest.cardID + parts[0]
                guard fm.fileExists(atPath: cacheDir) else { continue }
                let target = URL(fileURLWithPath: cacheDir).appendingPathComponent(parts[1])
                if entry.existed {
                    guard let storage = entry.storage, !storage.contains("/") else {
                        throw CardStoreError.io("Thiếu tên file cache backup")
                    }
                    let source = dir.appendingPathComponent("files/" + storage)
                    let original = try StoredFile.readIfPresent(source)
                    if original == nil {
                        log("Backup cũ thiếu cache \(entry.target) — giữ nguyên")
                        continue
                    }
                    ops.append(.writeFile(target, original!))
                } else if fm.fileExists(atPath: target.path) {
                    ops.append(.deleteFile(target))
                }

            case "sqlite":
                let parts = entry.target.components(separatedBy: "|")
                guard parts.count == 2, parts[0] == "passes23.sqlite",
                      parts[1].hasPrefix("serial=") else {
                    throw CardStoreError.io("SQLite entry không hợp lệ")
                }
                let serial = String(parts[1].dropFirst("serial=".count))
                if entry.existed {
                    guard let storage = entry.storage, !storage.contains("/") else {
                        throw CardStoreError.io("Thiếu tên file backup số")
                    }
                    let source = dir.appendingPathComponent("files/" + storage)
                    guard let original = try StoredFile.readIfPresent(source),
                          let text = String(data: original, encoding: .utf8) else {
                        throw CardStoreError.io("Thiếu giá trị số cũ")
                    }
                    ops.append(.restoreSuffix(serial: serial, value: text))
                } else {
                    ops.append(.restoreSuffix(serial: serial, value: nil))
                }

            default:
                throw CardStoreError.io("Loại entry lạ: \(entry.kind)")
            }
        }

        var restored = 0
        for op in ops {
            switch op {
            case .writeFile(let target, let data):
                try data.write(to: target)
                guard try Data(contentsOf: target) == data else {
                    throw CardStoreError.io("Xác minh restore lỗi: \(target.lastPathComponent)")
                }
                restored += 1

            case .deleteFile(let target):
                if fm.fileExists(atPath: target.path) {
                    try fm.removeItem(at: target)
                }

            case .restoreSuffix(let serial, let value):
                guard let pr = passesRoot else {
                    throw CardStoreError.io("passesRoot chưa có")
                }
                try? Hotd0g.grant(pr)   // cấp lại quyền thư mục Passes trước khi mở sqlite
                let dbPath = pr + "/passes23.sqlite"
                guard fm.fileExists(atPath: dbPath) else {
                    throw CardStoreError.io("Không tìm thấy \(dbPath)")
                }
                let sqlite = Passes23Store(dbPath: dbPath)
                let before = try sqlite.readSuffix(serialNumber: serial)
                try sqlite.writeSuffix(serialNumber: serial, newSuffix: value)
                let readback = try sqlite.readSuffix(serialNumber: serial)
                log("Khôi phục số: serial='\(serial)' '\(before ?? "NULL")' → '\(value ?? "NULL")', readback='\(readback ?? "NULL")'")
                restored += 1
            }
        }

        log("Đã restore \(restored) mục từ \(backupID)")
        var index = loadAppliedIndex()
        index.removeValue(forKey: manifest.cardID)
        saveAppliedIndex(index)
        return restored
    }

    func deleteBackup(backupID: String) {
        backupThumbCache.removeObject(forKey: backupID as NSString)
        try? fm.removeItem(at: backupsDirectory.appendingPathComponent(backupID, isDirectory: true))
    }

    func diagnostics() -> String {
        var lines: [String] = ["signing: " + Hotd0g.signingSummary()]
        let (ok, detail) = Hotd0g.connectDetail()
        lines.append("connect: \(ok ? "ok" : "FAILED") · \(detail)")
        lines.append("cardsRoot: \(cardsRoot ?? "-")")
        lines.append("passesRoot: \(passesRoot ?? "-")")
        for path in candidates {
            do {
                try Hotd0g.grant(path)
                lines.append("grant(\(path)) = ok")
            } catch {
                lines.append("grant(\(path)) = \(error.localizedDescription)")
            }
        }
        return lines.joined(separator: "\n")
    }

    private func readPassJSON(_ dir: String) -> (organization: String, title: String, network: String, passType: String, serialNumber: String) {
        guard let data = fm.contents(atPath: dir + "/pass.json"),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ("", "", "", "", "")
        }
        let org = obj["organizationName"] as? String ?? ""
        let logo = obj["logoText"] as? String ?? ""
        let desc = obj["description"] as? String ?? ""
        let passType = obj["passTypeIdentifier"] as? String ?? ""
        let serial = obj["serialNumber"] as? String ?? ""
        var network = ""
        if let payment = obj["paymentInformation"] as? [String: Any] {
            network = payment["network"] as? String ?? ""
        }
        if network.isEmpty, let nfc = obj["nfc"] as? [String: Any] {
            network = nfc["message"] as? String ?? ""
        }
        var title = logo
        if title.isEmpty { title = desc }
        if title.isEmpty { title = org }
        return (org, title, network, passType, serial)
    }

    private struct SkinFile {
        let name: String
        let data: Data
    }

    private enum ArtKind {
        case png(CGSize)
        case pdf
    }

    private static func artKind(for name: String) -> ArtKind? {
        let lower = name.lowercased()
        guard lower.hasSuffix(".png") || lower.hasSuffix(".pdf") else { return nil }
        let stems = ["cardbackgroundcombined", "background", "diffuse", "strip"]
        guard stems.contains(where: { lower.hasPrefix($0) }) else { return nil }
        if lower.hasSuffix(".pdf") { return .pdf }
        if lower.contains("@3x") { return .png(CGSize(width: 1536, height: 969)) }
        if lower.contains("@2x") { return .png(CGSize(width: 1024, height: 646)) }
        return .png(CGSize(width: 512, height: 323))
    }

    private static func artPlan(in dir: String, image: UIImage, fileManager fm: FileManager) -> [SkinFile] {
        let names = (try? fm.contentsOfDirectory(atPath: dir)) ?? []
        var out: [SkinFile] = []
        for name in names.sorted() {
            guard let kind = artKind(for: name) else { continue }
            switch kind {
            case .png(let size):
                if let data = Skins.png(from: image, size: size) {
                    out.append(SkinFile(name: name, data: data))
                }
            case .pdf:
                out.append(SkinFile(name: name, data: Skins.pdf(from: image)))
            }
        }
        return out
    }

    private static let artNames = [
        "cardBackgroundCombined@3x.png",
        "cardBackgroundCombined@2x.png",
        "cardBackgroundCombined.png",
        "cardBackgroundCombined.pdf",
        "strip@3x.png", "strip@2x.png", "strip.png", "strip.pdf",
        "background@3x.png", "background@2x.png", "background.png", "background.pdf",
        "diffuse@3x.png", "diffuse@2x.png", "diffuse.png",
    ]

    private func readFirstArt(_ dir: String) -> Data? {
        for name in Self.artNames {
            if let data = fm.contents(atPath: dir + "/" + name), !data.isEmpty { return data }
        }
        return nil
    }

    private func loadAppliedIndex() -> [String: TimeInterval] {
        guard let data = try? Data(contentsOf: indexURL),
              let map = try? JSONDecoder().decode([String: TimeInterval].self, from: data) else { return [:] }
        return map
    }

    private func saveAppliedIndex(_ map: [String: TimeInterval]) {
        try? fm.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(map) {
            try? data.write(to: indexURL)
        }
    }

    private func pruneBackups(cardID: String, keep: Int) {
        let all = backups().filter { $0.cardID == cardID }
        for entry in all.dropFirst(keep) {
            deleteBackup(backupID: entry.id)
        }
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func stamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date())
    }
}

struct BackupManifest: Codable {
    struct Entry: Codable {
        let kind: String
        let target: String
        let existed: Bool
        let storage: String?
    }
    let id: String
    let cardID: String
    let cardName: String
    let createdAt: TimeInterval
    let direction: String
    let entries: [Entry]
}