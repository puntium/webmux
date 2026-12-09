// Desktop notifications: a program in a session asked for one (OSC 9 or OSC
// 777; the host turns those into `notification` frames and
// `TerminalPaneView` decides which of them are shown; docs/how-it-works.md ›
// Desktop notifications). GTK reference: panels/notify.zig.
//
// They go to Notification Center through `UNUserNotificationCenter`. A click
// on one brings the app and its window to the front and shows the pane it came
// from (`onClick`, the AppDelegate's `revealPane`). Permission is asked the
// first time a notification is to be shown, not at launch.
//
// Notification Center needs a bundle: a bare binary (`swift run`, the tests)
// has none, and `WEBMUX_MAC_NOTIFY=record` (scripted runs) keeps them off the
// desktop too. Either way the most recent ones are kept for the control
// socket's `notify-dump`, and `notify-click` acts as a click does.
import AppKit
import os
import UserNotifications

@MainActor
final class DesktopNotifications: NSObject, UNUserNotificationCenterDelegate {
    nonisolated private static let logger = Logger(subsystem: "me.puntium.webmux.mac", category: "notify")

    /// Where a click on a notification leads.
    struct Target: Equatable {
        /// The connection it came from.
        var conn: String
        /// The pane (for a terminal: its session id).
        var pane: String
    }

    struct Shown: Equatable {
        var target: Target
        var title: String
        var body: String
        /// Handed to Notification Center (false: recorded only).
        var sent: Bool
    }

    /// The most recent notifications, oldest first.
    private(set) var recent: [Shown] = []
    static let recentMax = 32

    /// A notification was clicked.
    var onClick: ((Target) -> Void)?
    /// True if the user is looking at this pane right now (the app is active,
    /// its host in front, the pane focused): its notification is then not
    /// shown (deviation 31).
    var isWatching: ((Target) -> Bool)?

    /// Whether notifications leave the app at all.
    let delivers: Bool
    private var askedPermission = false

    init(record: Bool = AppEnvironment.recordNotifications) {
        delivers = !record && Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
        super.init()
        if delivers { UNUserNotificationCenter.current().delegate = self }
    }

    func clearRecent() {
        recent.removeAll()
    }

    /// One line of whatever a program printed: control characters and line
    /// breaks become spaces, runs of them one, the ends trimmed.
    nonisolated static func oneLine(_ s: String) -> String {
        var out = ""
        var gap = false
        for u in s.unicodeScalars {
            if u.properties.generalCategory == .control || u == "\u{2028}" || u == "\u{2029}" {
                gap = true
                continue
            }
            if gap && !out.isEmpty { out.append(" ") }
            gap = false
            out.unicodeScalars.append(u)
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    /// The notification's title: the program's own, else the title of the pane
    /// showing the session (OSC 9 has none), else the connection's name.
    nonisolated static func title(given: String, paneTitle: String?, conn: String) -> String {
        for candidate in [given, paneTitle ?? "", conn] {
            let t = oneLine(candidate)
            if !t.isEmpty { return t }
        }
        return "webmux"
    }

    /// Show a notification from `conn`'s pane `pane`.
    func show(conn: String, pane: String, title: String, paneTitle: String?, body: String) {
        let target = Target(conn: conn, pane: pane)
        let title = Self.title(given: title, paneTitle: paneTitle, conn: conn)
        let body = Self.oneLine(body)
        let watching = isWatching?(target) ?? false
        let sent = delivers && !watching
        Self.logger.info("notification [\(conn, privacy: .public)] \(title, privacy: .public): \(body, privacy: .public)\(sent ? "" : " (not sent)", privacy: .public)")
        if recent.count == Self.recentMax { recent.removeFirst() }
        recent.append(Shown(target: target, title: title, body: body, sent: sent))
        guard sent else { return }

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["conn": conn, "pane": pane]
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        let center = UNUserNotificationCenter.current()
        let add = {
            center.add(request) { error in
                if let error { Self.logger.warning("notification not shown: \(error.localizedDescription, privacy: .public)") }
            }
        }
        if askedPermission {
            add()
        } else {
            askedPermission = true
            center.requestAuthorization(options: [.alert, .sound]) { granted, error in
                if let error { Self.logger.warning("notification permission: \(error.localizedDescription, privacy: .public)") }
                if !granted { Self.logger.info("notifications are not allowed for webmux (System Settings › Notifications)") }
                // Denied: `add` reports it once more per notification, at no cost.
                add()
            }
        }
    }

    /// A click on a notification (also the control socket's `notify-click`).
    func clicked(_ target: Target) {
        Self.logger.info("notification clicked [\(target.conn, privacy: .public)] pane \(target.pane, privacy: .public)")
        onClick?(target)
    }

    // MARK: UNUserNotificationCenterDelegate

    /// The app is frontmost: the banner still shows (whether the user is
    /// looking at that very pane was decided in `show`).
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        let conn = info["conn"] as? String
        let pane = info["pane"] as? String
        let isClick = response.actionIdentifier == UNNotificationDefaultActionIdentifier
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if isClick, let conn, let pane { self.clicked(Target(conn: conn, pane: pane)) }
            }
            completionHandler()
        }
    }
}
