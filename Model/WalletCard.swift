import Foundation

struct WalletCard: Identifiable, Hashable {
    let id: String
    let directory: String
    var organization: String
    var title: String
    var network: String
    var passType: String
    var serialNumber: String
    var thumbnailPNG: Data?
    var appliedAt: Date?
    var artworkHash: String

    var displayName: String {
        if !title.isEmpty { return title }
        if !organization.isEmpty { return organization }
        return id
    }

    var subtitle: String {
        var parts: [String] = []
        if !organization.isEmpty { parts.append(organization) }
        if !network.isEmpty { parts.append(network) }
        if appliedAt != nil { parts.append("đã đổi nền") }
        return parts.joined(separator: " · ")
    }
}

struct BackupEntry: Identifiable, Hashable {
    let id: String
    let cardID: String
    let cardName: String
    let createdAt: Date
    let fileCount: Int
    let direction: String
}