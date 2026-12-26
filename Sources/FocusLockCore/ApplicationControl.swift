import Foundation

/// Safety rules for application control (termination after launch and
/// Endpoint Security launch prevention).
///
/// Application control must never break the Mac itself. The processes that
/// draw the desktop, the Dock and the login window are never terminated and
/// never denied, even when the profile enforces an application allowlist.
/// FOCUS LOCK's own processes are also never targeted. Normal user
/// applications (including browsers under /System/Applications such as
/// Safari) are not protected, so the profile can still block them.
public enum ApplicationControlPolicy {

    /// Bundle identifiers of the macOS shell and login processes that must
    /// never be terminated or denied by launch prevention.
    public static let protectedBundleIdentifiers: Set<String> = [
        // Desktop shell and login.
        "com.apple.finder",
        "com.apple.dock",
        "com.apple.systemuiserver",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.windowmanager",
        "com.apple.loginwindow",
        "com.apple.securityagent",
        "com.apple.coreservices.uiagent",
        "com.apple.usernotificationcenter",
        "com.apple.universalaccessauthwarn",
        "com.apple.systemevents",
        "com.apple.spaces",
        "com.apple.screencaptureui",
        "com.apple.talagent",
        "com.apple.wallpaper.agent",
        "com.apple.backgroundtaskmanagementagent",
        // FOCUS LOCK itself.
        "com.focuslock.app",
        "com.focuslock.app.filter",
        "com.focuslock.app.dnsproxy",
    ]

    /// Executable locations that belong to macOS itself. Nothing that runs
    /// from these locations is ever terminated or denied.
    public static let protectedExecutablePrefixes: [String] = [
        "/System/Library/CoreServices/",
        "/System/Library/Frameworks/",
        "/System/Library/PrivateFrameworks/",
        "/System/Library/SubFrameworks/",
        "/System/Library/SystemProfiling/",
        "/usr/libexec/",
        "/usr/sbin/",
        "/usr/bin/",
        "/sbin/",
        "/bin/",
    ]

    /// True when the process must never be terminated or have its launch
    /// denied. Missing information (nil bundle id and nil path) is not
    /// treated as protected here; callers already skip unidentified apps.
    public static func isProtected(bundleIdentifier: String?, executablePath: String?) -> Bool {
        if let bundle = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !bundle.isEmpty,
           protectedBundleIdentifiers.contains(bundle) {
            return true
        }
        if let path = executablePath, !path.isEmpty {
            for prefix in protectedExecutablePrefixes where path.hasPrefix(prefix) {
                return true
            }
        }
        return false
    }
}
