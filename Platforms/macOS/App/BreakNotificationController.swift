import Foundation
import UserNotifications
import FocusLockCore
import FocusLockXPC

/// Shows break reminders while the app is not in front. Reminders are local
/// macOS notifications from this unprivileged app only. They never unlock
/// anything and never contact a network. The app asks for notification
/// permission the first time a strict session with break reminders starts.
final class BreakNotificationController: ObservableObject {
    @Published private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    @Published private(set) var scheduledCount = 0
    @Published private(set) var lastError: String?

    private let center = UNUserNotificationCenter.current()
    private let delegate = BreakNotificationDelegate()
    private let identifierPrefix = "focuslock.break."
    private var scheduledKey: String?
    private var requestInFlight = false
    private var didInitialCleanup = false

    init() {
        center.delegate = delegate
    }

    func refreshAuthorization() {
        center.getNotificationSettings { [weak self] settings in
            DispatchQueue.main.async {
                self?.authorizationStatus = settings.authorizationStatus
            }
        }
    }

    private func requestAuthorization(completion: @escaping () -> Void) {
        guard !requestInFlight else { return }
        requestInFlight = true
        center.requestAuthorization(options: [.alert, .sound]) { [weak self] _, error in
            DispatchQueue.main.async {
                self?.requestInFlight = false
                if let error = error { self?.lastError = error.localizedDescription }
                self?.refreshAuthorization()
                completion()
            }
        }
    }

    /// Keeps the pending reminders in sync with the daemon status. Called by
    /// the app whenever the status changes. Reminders exist only for an
    /// active strict session whose frozen profile has break reminders and
    /// notifications enabled.
    func sync(status: DaemonStatusPayload?) {
        guard let status = status,
              status.sessionActive,
              let startedAt = status.sessionStartedAt,
              let deadline = status.deadline,
              let policy = status.breakPolicy,
              policy.mode == .reminderEvery,
              status.breakNotificationsEnabled != false else {
            cancelSessionReminders()
            return
        }
        let times = BreakReminder.reminderTimes(startedAt: startedAt, deadline: deadline, policy: policy, now: Date())
        guard !times.isEmpty else {
            cancelSessionReminders()
            return
        }
        let key = "\(Int(startedAt.timeIntervalSince1970))-\(Int(deadline.timeIntervalSince1970))-\(policy.intervalMinutes ?? 0)-\(status.sessionID?.uuidString ?? "")"
        if key == scheduledKey { return }
        if authorizationStatus == .notDetermined {
            requestAuthorization { [weak self] in
                self?.schedule(times: times, key: key)
            }
        } else {
            schedule(times: times, key: key)
        }
    }

    private func schedule(times: [Date], key: String) {
        scheduledKey = key
        didInitialCleanup = true
        cancelPending { [weak self] in
            // The session may have changed or ended while the old requests
            // were being cancelled. Do not add reminders for a stale key.
            guard let self = self, self.scheduledKey == key else { return }
            let now = Date()
            var added = 0
            for (index, time) in times.enumerated() {
                let interval = time.timeIntervalSince(now)
                guard interval > 0 else { continue }
                let content = UNMutableNotificationContent()
                content.title = "Break reminder"
                content.body = "Look away and rest your eyes. The strict session and its deadline stay in force."
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
                let request = UNNotificationRequest(
                    identifier: "\(self.identifierPrefix)\(key).\(index)",
                    content: content,
                    trigger: trigger
                )
                self.center.add(request) { error in
                    if let error = error {
                        DispatchQueue.main.async { self.lastError = error.localizedDescription }
                    }
                }
                added += 1
            }
            DispatchQueue.main.async {
                self.scheduledCount = added
                self.lastError = added == 0 ? "Notifications are not allowed. Allow them in System Settings → Notifications → FOCUS LOCK." : nil
            }
        }
    }

    /// Removes only this app's own pending break reminders. Runs once at
    /// startup to clean up reminders left by an earlier run, and afterwards
    /// only when this controller actually scheduled something. Status is
    /// polled every two seconds, so the idle path must stay silent.
    func cancelSessionReminders() {
        if !didInitialCleanup {
            didInitialCleanup = true
            scheduledKey = nil
            scheduledCount = 0
            cancelPending(completion: nil)
            return
        }
        guard scheduledKey != nil || scheduledCount > 0 else { return }
        scheduledKey = nil
        scheduledCount = 0
        cancelPending(completion: nil)
    }

    private func cancelPending(completion: (() -> Void)?) {
        center.getPendingNotificationRequests { [weak self] requests in
            guard let self = self else { return }
            let identifiers = requests.map { $0.identifier }.filter { $0.hasPrefix(self.identifierPrefix) }
            if !identifiers.isEmpty {
                self.center.removePendingNotificationRequests(withIdentifiers: identifiers)
            }
            if let completion = completion {
                DispatchQueue.main.async { completion() }
            }
        }
    }
}

/// Shows break reminders as banners even while FOCUS LOCK is the front app.
final class BreakNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}
