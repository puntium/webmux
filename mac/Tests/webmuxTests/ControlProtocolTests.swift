import XCTest
@testable import webmux

/// The control socket's reply encoding and command table are plain data; the
/// socket itself is exercised by running the app (mac/README.md).
final class ControlProtocolTests: XCTestCase {
    func testHelpListsEveryCommand() {
        let names = ControlCommands.help.map { $0.split(separator: " ").first.map(String.init) ?? "" }
        for cmd in ["dump:", "menu", "setting", "window", "connections", "key", "text", "resize", "wait", "screenshot", "notify-dump", "notify-click", "pill-drag", "downloads:", "downloads-act", "quit"] {
            XCTAssertTrue(names.contains(where: { $0.hasPrefix(cmd) }), cmd)
        }
    }

    func testNotificationTextIsOneLineAndTheTitleFallsBack() {
        XCTAssertEqual(DesktopNotifications.oneLine("  build\r\ndone\u{07}\u{1b}[0m ok "), "build done [0m ok")
        XCTAssertEqual(DesktopNotifications.title(given: "ci", paneTitle: "vim", conn: "box"), "ci")
        XCTAssertEqual(DesktopNotifications.title(given: "", paneTitle: "vim", conn: "box"), "vim")
        XCTAssertEqual(DesktopNotifications.title(given: "\n", paneTitle: nil, conn: "box"), "box")
        XCTAssertEqual(DesktopNotifications.title(given: "", paneTitle: "", conn: ""), "webmux")
    }

    @MainActor
    func testNotificationsAreRecordedAndAClickNamesThePane() {
        // The test binary is no .app: nothing reaches Notification Center.
        let n = DesktopNotifications(record: true)
        XCTAssertFalse(n.delivers)
        var clicked: [DesktopNotifications.Target] = []
        n.onClick = { clicked.append($0) }
        n.show(conn: "box", pane: "s1", title: "", paneTitle: "vim", body: "saved")
        for i in 0..<DesktopNotifications.recentMax { n.show(conn: "box", pane: "s2", title: "t\(i)", paneTitle: nil, body: "b") }
        XCTAssertEqual(n.recent.count, DesktopNotifications.recentMax, "bounded: the oldest is forgotten")
        XCTAssertEqual(n.recent.first?.title, "t0")
        XCTAssertEqual(n.recent.last, .init(target: .init(conn: "box", pane: "s2"), title: "t\(DesktopNotifications.recentMax - 1)", body: "b", sent: false))
        n.clicked(n.recent[0].target)
        XCTAssertEqual(clicked, [.init(conn: "box", pane: "s2")])
    }
}
