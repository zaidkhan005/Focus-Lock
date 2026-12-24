import Foundation

// MARK: - Curiosity capture

public enum CuriosityPriority: String, Codable, CaseIterable, Sendable {
    case low
    case normal
    case high
}

/// An idea captured during a session without opening a browser.
public struct CuriosityItem: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var text: String
    public var createdAt: Date
    public var profileID: UUID?
    public var profileName: String?
    public var sessionID: UUID?
    public var tags: [String]
    public var priority: CuriosityPriority
    public var reviewed: Bool

    public init(
        id: UUID = UUID(),
        text: String,
        createdAt: Date = Date(),
        profileID: UUID? = nil,
        profileName: String? = nil,
        sessionID: UUID? = nil,
        tags: [String] = [],
        priority: CuriosityPriority = .normal,
        reviewed: Bool = false
    ) {
        self.id = id
        self.text = text
        self.createdAt = createdAt
        self.profileID = profileID
        self.profileName = profileName
        self.sessionID = sessionID
        self.tags = tags
        self.priority = priority
        self.reviewed = reviewed
    }
}

public struct CuriosityFilter: Equatable, Sendable {
    public var search: String?
    public var profileID: UUID?
    public var sessionID: UUID?
    public var reviewed: Bool?
    public var tag: String?

    public init(
        search: String? = nil,
        profileID: UUID? = nil,
        sessionID: UUID? = nil,
        reviewed: Bool? = nil,
        tag: String? = nil
    ) {
        self.search = search
        self.profileID = profileID
        self.sessionID = sessionID
        self.reviewed = reviewed
        self.tag = tag
    }

    public func matches(_ item: CuriosityItem) -> Bool {
        if let search = search, !search.isEmpty {
            let needle = search.lowercased()
            if !item.text.lowercased().contains(needle) &&
                !item.tags.contains(where: { $0.lowercased().contains(needle) }) {
                return false
            }
        }
        if let profileID = profileID, item.profileID != profileID { return false }
        if let sessionID = sessionID, item.sessionID != sessionID { return false }
        if let reviewed = reviewed, item.reviewed != reviewed { return false }
        if let tag = tag, !item.tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) { return false }
        return true
    }
}

public enum CuriosityExporter {
    private static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    public static func csv(items: [CuriosityItem]) -> String {
        let header = "id,created_at,text,tags,priority,reviewed,profile_name,session_id"
        var lines = [header]
        for item in items {
            let row = [
                item.id.uuidString,
                iso(item.createdAt),
                item.text,
                item.tags.joined(separator: ";"),
                item.priority.rawValue,
                item.reviewed ? "true" : "false",
                item.profileName ?? "",
                item.sessionID?.uuidString ?? ""
            ]
            lines.append(row.map(LogExporter.escapeCSV).joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public static func json(items: [CuriosityItem]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(items)
    }
}
