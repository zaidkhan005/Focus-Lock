import Foundation

/// Helpers that map an executable path to its macOS application bundle.
///
/// The daemon uses these from the Endpoint Security `AUTH_EXEC` handler so
/// that launch prevention decides from a real bundle identifier and only for
/// user-facing applications in an Applications folder. They are pure file
/// logic and are tested on Linux.
public enum ApplicationBundle {

    /// Returns the `.app` bundle path that contains `executablePath`, or nil
    /// when the executable is not inside an application bundle.
    /// Example: `/Applications/Safari.app/Contents/MacOS/Safari` returns
    /// `/Applications/Safari.app`.
    public static func bundlePath(forExecutablePath executablePath: String) -> String? {
        let marker = ".app/"
        guard let range = executablePath.range(of: marker) else { return nil }
        let bundle = String(executablePath[..<range.lowerBound]) + ".app"
        guard bundle.hasPrefix("/") else { return nil }
        return bundle
    }

    /// True when the executable is inside an application bundle that lives
    /// in an Applications folder (`/Applications/`, `/System/Applications/`
    /// or `~/Applications/`). Helpers, frameworks and background agents
    /// outside those folders are not launch-prevention targets.
    public static func isUserFacingApplication(executablePath: String) -> Bool {
        guard let bundle = bundlePath(forExecutablePath: executablePath) else { return false }
        return (bundle + "/").contains("/Applications/")
    }

    /// Bundle identifier from the bundle's `Contents/Info.plist`
    /// (`CFBundleIdentifier`). Returns nil when the bundle or the key is
    /// missing, so callers must not treat nil as allowed by itself.
    public static func bundleIdentifier(forExecutablePath executablePath: String) -> String? {
        guard let bundle = bundlePath(forExecutablePath: executablePath) else { return nil }
        return bundleIdentifier(bundlePath: bundle)
    }

    /// Reads `CFBundleIdentifier` from `bundlePath/Contents/Info.plist`.
    public static func bundleIdentifier(bundlePath: String) -> String? {
        let infoURL = URL(fileURLWithPath: bundlePath).appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dictionary = plist as? [String: Any],
              let identifier = dictionary["CFBundleIdentifier"] as? String,
              !identifier.isEmpty else {
            return nil
        }
        return identifier
    }
}
