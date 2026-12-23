import RasatCore
import UserNotifications

/// Sends a notification when a finding first appears, at most once an hour per finding.
@MainActor
final class Notifier {
    static let shared = Notifier()
    private var lastSent: [String: Date] = [:]

    /// UNUserNotificationCenter traps when the process has no bundle, as with a bare `swift run`.
    private var center: UNUserNotificationCenter? { Bundle.main.bundleIdentifier == nil ? nil : .current() }

    func requestPermission() async -> Bool {
        (try? await center?.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func consider(_ report: InsightReport) {
        let preferences = Preferences.shared
        guard preferences.notifies, let center else { return }
        for finding in report.findings where preferences.rules[finding.rule]?.notifies == true {
            guard report.date.timeIntervalSince(lastSent[finding.id] ?? .distantPast) > 3600 else { continue }
            lastSent[finding.id] = report.date
            let content = UNMutableNotificationContent()
            content.title = finding.title
            content.body = finding.observation
            if finding.severity == .critical { content.sound = .default }
            center.add(UNNotificationRequest(identifier: finding.id, content: content, trigger: nil))
        }
    }
}
