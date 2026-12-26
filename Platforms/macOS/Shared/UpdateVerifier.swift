import Foundation
import Security

// Verification of a candidate FOCUS LOCK.app for the manual, file-based
// in-app updater. The same checks run in the unprivileged app (to show the
// result to the user) and in the root daemon (which installs the bundle and
// must not trust the app's answer). No network access is used.

/// Result of checking one candidate bundle.
public struct UpdateVerification: Equatable, Sendable {
    public var valid: Bool
    public var identifier: String?
    public var teamID: String?
    public var shortVersion: String?
    public var buildVersion: Int?
    public var problem: String?

    public init(
        valid: Bool,
        identifier: String? = nil,
        teamID: String? = nil,
        shortVersion: String? = nil,
        buildVersion: Int? = nil,
        problem: String? = nil
    ) {
        self.valid = valid
        self.identifier = identifier
        self.teamID = teamID
        self.shortVersion = shortVersion
        self.buildVersion = buildVersion
        self.problem = problem
    }
}

public enum UpdateVerifier {

    /// Team ID of the running process, or nil when it is unsigned or
    /// ad-hoc signed.
    public static func ownTeamID() -> String? {
        var selfCode: SecCode?
        guard SecCodeCopySelf([], &selfCode) == errSecSuccess, let code = selfCode else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let resolved = staticCode else { return nil }
        return teamID(forStaticCode: resolved)
    }

    /// Verifies that the bundle at `url` is a validly signed app with
    /// identifier `com.focuslock.app` and the expected Team ID, that it has
    /// embedded system extensions signed by the same Team ID, and reads its
    /// version. This does not check whether the version is newer.
    public static func verifyAppBundle(at url: URL, expectedTeamID: String) -> UpdateVerification {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return UpdateVerification(valid: false, problem: "The selected item is not an application bundle.")
        }
        let infoURL = url.appendingPathComponent("Contents/Info.plist")
        guard let infoData = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(from: infoData, options: [], format: nil),
              let info = plist as? [String: Any] else {
            return UpdateVerification(valid: false, problem: "The bundle has no readable Contents/Info.plist.")
        }
        let identifier = info["CFBundleIdentifier"] as? String
        let shortVersion = info["CFBundleShortVersionString"] as? String
        let buildVersion = (info["CFBundleVersion"] as? String).flatMap { Int($0) }
        guard identifier == focusLockAppBundleIdentifier else {
            return UpdateVerification(
                valid: false,
                identifier: identifier,
                shortVersion: shortVersion,
                buildVersion: buildVersion,
                problem: "The bundle identifier is not \(focusLockAppBundleIdentifier)."
            )
        }
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess, let code = staticCode else {
            return UpdateVerification(
                valid: false,
                identifier: identifier,
                shortVersion: shortVersion,
                buildVersion: buildVersion,
                problem: "The bundle is not signed."
            )
        }
        let flags = SecCSFlags(rawValue: UInt32(kSecCSCheckAllArchitectures) | UInt32(kSecCSStrictValidate) | UInt32(kSecCSCheckNestedCode))
        let validity = SecStaticCodeCheckValidity(code, flags, nil)
        guard validity == errSecSuccess else {
            return UpdateVerification(
                valid: false,
                identifier: identifier,
                shortVersion: shortVersion,
                buildVersion: buildVersion,
                problem: "The code signature is not valid (OSStatus \(validity))."
            )
        }
        guard let team = teamID(forStaticCode: code), !team.isEmpty else {
            return UpdateVerification(
                valid: false,
                identifier: identifier,
                shortVersion: shortVersion,
                buildVersion: buildVersion,
                problem: "The bundle has no Team ID. Updates must be signed with a Developer ID."
            )
        }
        guard team == expectedTeamID else {
            return UpdateVerification(
                valid: false,
                identifier: identifier,
                teamID: team,
                shortVersion: shortVersion,
                buildVersion: buildVersion,
                problem: "The update is signed by Team ID \(team), not \(expectedTeamID). It was not accepted."
            )
        }
        // Embedded system extensions: must exist and be signed by the same Team ID.
        let extensionsDirectory = url.appendingPathComponent("Contents/Library/SystemExtensions", isDirectory: true)
        guard let entries = try? fileManager.contentsOfDirectory(at: extensionsDirectory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return UpdateVerification(
                valid: false,
                identifier: identifier,
                teamID: team,
                shortVersion: shortVersion,
                buildVersion: buildVersion,
                problem: "The update does not contain Contents/Library/SystemExtensions."
            )
        }
        let extensions = entries.filter { $0.pathExtension == "systemextension" }
        guard !extensions.isEmpty else {
            return UpdateVerification(
                valid: false,
                identifier: identifier,
                teamID: team,
                shortVersion: shortVersion,
                buildVersion: buildVersion,
                problem: "The update does not contain the embedded system extensions."
            )
        }
        var extensionIdentifiers: Set<String> = []
        for extensionURL in extensions {
            var extensionCode: SecStaticCode?
            guard SecStaticCodeCreateWithPath(extensionURL as CFURL, [], &extensionCode) == errSecSuccess,
                  let resolved = extensionCode,
                  SecStaticCodeCheckValidity(resolved, flags, nil) == errSecSuccess,
                  let extensionTeam = teamID(forStaticCode: resolved),
                  extensionTeam == team else {
                return UpdateVerification(
                    valid: false,
                    identifier: identifier,
                    teamID: team,
                    shortVersion: shortVersion,
                    buildVersion: buildVersion,
                    problem: "Embedded extension \(extensionURL.lastPathComponent) is not validly signed by the same Team ID."
                )
            }
            if let infoData = try? Data(contentsOf: extensionURL.appendingPathComponent("Contents/Info.plist")),
               let plist = try? PropertyListSerialization.propertyList(from: infoData, options: [], format: nil),
               let info = plist as? [String: Any],
               let extensionIdentifier = info["CFBundleIdentifier"] as? String,
               !extensionIdentifier.isEmpty {
                extensionIdentifiers.insert(extensionIdentifier)
            }
        }
        let requiredExtensions: Set<String> = ["com.focuslock.app.filter", "com.focuslock.app.dnsproxy"]
        guard extensionIdentifiers.isSuperset(of: requiredExtensions) else {
            return UpdateVerification(
                valid: false,
                identifier: identifier,
                teamID: team,
                shortVersion: shortVersion,
                buildVersion: buildVersion,
                problem: "The update does not contain both required FOCUS LOCK system extensions (com.focuslock.app.filter and com.focuslock.app.dnsproxy)."
            )
        }
        return UpdateVerification(
            valid: true,
            identifier: identifier,
            teamID: team,
            shortVersion: shortVersion,
            buildVersion: buildVersion
        )
    }

    /// Reads the short version and build number of an app bundle without
    /// verifying it. Returns nil when the bundle is missing or unreadable.
    public static func version(ofAppBundleAt url: URL) -> (shortVersion: String?, build: Int?)? {
        let infoURL = url.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let info = plist as? [String: Any] else {
            return nil
        }
        let buildString = info["CFBundleVersion"] as? String
        return (info["CFBundleShortVersionString"] as? String, buildString.flatMap { Int($0) })
    }

    private static func teamID(forStaticCode code: SecStaticCode) -> String? {
        var information: CFDictionary?
        let flags = SecCSFlags(rawValue: UInt32(kSecCSSigningInformation))
        guard SecCodeCopySigningInformation(code, flags, &information) == errSecSuccess,
              let info = information as? [String: Any] else {
            return nil
        }
        return info[kSecCodeInfoTeamIdentifier as String] as? String
    }
}
