import Foundation

/// Version comparison for the manual in-app updater. Pure logic, tested on
/// Linux. A candidate update must be strictly newer than the installed app.
public enum AppVersion {

    /// Compares two dot-separated version strings by numeric component.
    /// Non-numeric components count as 0. Returns 1 when `a` is newer, -1
    /// when `b` is newer, 0 when equal.
    public static func compare(_ a: String, _ b: String) -> Int {
        let left = a.split(separator: ".").map { Int($0) ?? 0 }
        let right = b.split(separator: ".").map { Int($0) ?? 0 }
        for index in 0..<max(left.count, right.count) {
            let x = index < left.count ? left[index] : 0
            let y = index < right.count ? right[index] : 0
            if x != y { return x > y ? 1 : -1 }
        }
        return 0
    }

    /// True when the candidate is strictly newer than the installed app.
    /// Short versions are compared first; when they are equal, the build
    /// numbers decide. Unknown candidate versions are never "newer".
    public static func isNewer(
        candidateShortVersion: String?,
        candidateBuild: Int?,
        currentShortVersion: String?,
        currentBuild: Int?
    ) -> Bool {
        let candidate = (candidateShortVersion ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let current = (currentShortVersion ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else {
            if let candidateBuild = candidateBuild, let currentBuild = currentBuild {
                return candidateBuild > currentBuild
            }
            return false
        }
        let order = compare(candidate, current)
        if order != 0 { return order > 0 }
        if let candidateBuild = candidateBuild, let currentBuild = currentBuild {
            return candidateBuild > currentBuild
        }
        return false
    }
}
