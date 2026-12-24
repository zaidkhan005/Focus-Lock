import XCTest
@testable import FocusLockCore

/// Controllable clock for tests. Not shipped in the app.
final class SimulatedClock: FocusClock {
    var wall: Date
    var monotonic: TimeInterval
    var boot: String

    init(wall: Date, monotonic: TimeInterval = 1000, boot: String = "boot-1") {
        self.wall = wall
        self.monotonic = monotonic
        self.boot = boot
    }

    func wallNow() -> Date { wall }
    func monotonicNow() -> TimeInterval { monotonic }
    func bootIdentifier() -> String { boot }

    func advance(seconds: TimeInterval) {
        wall = wall.addingTimeInterval(seconds)
        monotonic += seconds
    }

    /// Simulates a reboot after `offline` seconds with a new boot id.
    func restart(offline: TimeInterval, newBoot: String) {
        wall = wall.addingTimeInterval(offline)
        monotonic = 5
        boot = newBoot
    }

    /// Moves only the wall clock (tampering), leaving the monotonic clock.
    func moveWall(by seconds: TimeInterval) {
        wall = wall.addingTimeInterval(seconds)
    }

    func setWall(_ date: Date) {
        wall = date
    }
}

func utc(_ string: String) -> Date {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    guard let date = formatter.date(from: string) else {
        fatalError("Bad test date: \(string)")
    }
    return date
}

func makeTempStore() throws -> (FocusLockStore, String) {
    let path = FileManager.default.temporaryDirectory
        .appendingPathComponent("focuslock-test-\(UUID().uuidString).sqlite").path
    let store = try FocusLockStore(path: path)
    return (store, path)
}

func cleanupStore(_ path: String) {
    let fileManager = FileManager.default
    for suffix in ["", "-wal", "-shm"] {
        try? fileManager.removeItem(atPath: path + suffix)
    }
}
