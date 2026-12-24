import Foundation

// MARK: - Logs

public enum LogCategory: String, Codable, CaseIterable, Sendable {
    case network
    case application
    case session
    case schedule
    case enforcement
    case curiosity
    case recovery
    case system
}

public enum LogResult: String, Codable, CaseIterable, Sendable {
    case allowed
    case blocked
    /// The destination could not be identified, or the outcome is uncertain.
    case unknown
    case info
    case failure
}

/// One local log entry. Nothing is transmitted anywhere.
public struct LogEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: Int64?
    public var timestamp: Date
    public var category: LogCategory
    public var destination: String
    public var result: LogResult
    public var profileID: UUID?
    public var profileName: String?
    public var sessionID: UUID?
    public var ruleID: UUID?
    /// The enforcement mechanism that made or observed the decision, such as
    /// "content-filter", "dns-proxy", "app-control", "core-policy",
    /// "session-engine" or "scheduler".
    public var mechanism: String
    public var reason: String
    public var detail: String?
    /// Set when enforcement failed or the result is uncertain.
    public var failureOrUncertainty: String?

    public init(
        id: Int64? = nil,
        timestamp: Date = Date(),
        category: LogCategory,
        destination: String,
        result: LogResult,
        profileID: UUID? = nil,
        profileName: String? = nil,
        sessionID: UUID? = nil,
        ruleID: UUID? = nil,
        mechanism: String,
        reason: String,
        detail: String? = nil,
        failureOrUncertainty: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.category = category
        self.destination = destination
        self.result = result
        self.profileID = profileID
        self.profileName = profileName
        self.sessionID = sessionID
        self.ruleID = ruleID
        self.mechanism = mechanism
        self.reason = reason
        self.detail = detail
        self.failureOrUncertainty = failureOrUncertainty
    }
}

public struct LogFilter: Equatable, Sendable {
    public var from: Date?
    public var to: Date?
    public var category: LogCategory?
    public var result: LogResult?
    public var profileID: UUID?
    public var sessionID: UUID?
    public var search: String?

    public init(
        from: Date? = nil,
        to: Date? = nil,
        category: LogCategory? = nil,
        result: LogResult? = nil,
        profileID: UUID? = nil,
        sessionID: UUID? = nil,
        search: String? = nil
    ) {
        self.from = from
        self.to = to
        self.category = category
        self.result = result
        self.profileID = profileID
        self.sessionID = sessionID
        self.search = search
    }

    public func matches(_ entry: LogEntry) -> Bool {
        if let from = from, entry.timestamp < from { return false }
        if let to = to, entry.timestamp > to { return false }
        if let category = category, entry.category != category { return false }
        if let result = result, entry.result != result { return false }
        if let profileID = profileID, entry.profileID != profileID { return false }
        if let sessionID = sessionID, entry.sessionID != sessionID { return false }
        if let search = search, !search.isEmpty {
            let needle = search.lowercased()
            let fields = [entry.destination, entry.reason, entry.detail ?? "", entry.mechanism, entry.profileName ?? ""]
            if !fields.contains(where: { $0.lowercased().contains(needle) }) { return false }
        }
        return true
    }
}

// MARK: - Export helpers

public enum ExportFormat: String, Codable, Sendable {
    case json
    case csv
}

public enum LogExporter {
    private static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    public static func csv(entries: [LogEntry]) -> String {
        let header = "id,timestamp,category,destination,result,profile_id,profile_name,session_id,rule_id,mechanism,reason,detail,failure_or_uncertainty"
        var lines = [header]
        for entry in entries {
            let row: [String] = [
                entry.id.map(String.init) ?? "",
                iso(entry.timestamp),
                entry.category.rawValue,
                entry.destination,
                entry.result.rawValue,
                entry.profileID?.uuidString ?? "",
                entry.profileName ?? "",
                entry.sessionID?.uuidString ?? "",
                entry.ruleID?.uuidString ?? "",
                entry.mechanism,
                entry.reason,
                entry.detail ?? "",
                entry.failureOrUncertainty ?? ""
            ]
            lines.append(row.map(escapeCSV).joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func escapeCSV(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }

    public static func json(entries: [LogEntry]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(entries)
    }
}
