import Foundation

#if os(macOS)
import Darwin
#else
import Glibc
#endif

/// Abstraction over wall-clock time, a monotonic clock and the current boot.
///
/// The monotonic clock is used while the Mac stays up so that changes to the
/// wall clock cannot shorten a strict session. The boot identifier lets the
/// session engine detect a restart when the monotonic clock has restarted too.
public protocol FocusClock: AnyObject {
    /// Current wall-clock time.
    func wallNow() -> Date
    /// Seconds since boot, counting time spent asleep. Never goes backwards
    /// while the machine stays booted. On macOS this is `CLOCK_MONOTONIC`,
    /// which continues during sleep. On Linux (test hosts only)
    /// `CLOCK_MONOTONIC` does not count suspend time; that is documented.
    func monotonicNow() -> TimeInterval
    /// Stable identifier for the current boot. Changes on every restart.
    func bootIdentifier() -> String
}

/// Real system clock used by the app, the daemon and the CLI.
public final class SystemClock: FocusClock {
    public init() {}

    public func wallNow() -> Date {
        return Date()
    }

    public func monotonicNow() -> TimeInterval {
        var ts = timespec()
        clock_gettime(CLOCK_MONOTONIC, &ts)
        return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1_000_000_000.0
    }

    public func bootIdentifier() -> String {
        #if os(macOS)
        // kern.bootsessionuuid is a UUID that macOS creates at each boot.
        var size = 0
        if sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 0 {
            var buffer = [CChar](repeating: 0, count: size)
            if sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 {
                let value = String(cString: buffer)
                if !value.isEmpty { return "macos-boot:\(value)" }
            }
        }
        // Fallback: derive a boot marker from wall time minus uptime.
        let uptime = ProcessInfo.processInfo.systemUptime
        let bootWall = Date().timeIntervalSince1970 - uptime
        return "macos-boot-fallback:\(Int(bootWall.rounded()))"
        #else
        if let data = try? String(contentsOfFile: "/proc/sys/kernel/random/boot_id", encoding: .utf8) {
            let trimmed = data.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return "linux-boot:\(trimmed)" }
        }
        let uptime = ProcessInfo.processInfo.systemUptime
        let bootWall = Date().timeIntervalSince1970 - uptime
        return "linux-boot-fallback:\(Int(bootWall.rounded()))"
        #endif
    }
}
