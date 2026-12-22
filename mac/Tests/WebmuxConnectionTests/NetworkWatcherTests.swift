import XCTest
@testable import WebmuxConnection

/// What counts as a change of network (deviation 39), as plain values.
final class NetworkWatcherTests: XCTestCase {
    private let home = NetworkPathState(satisfied: true, route: ["en0", "192.168.1.1"])
    private let cafe = NetworkPathState(satisfied: true, route: ["en0", "10.0.0.1"])
    private let none = NetworkPathState(satisfied: false, route: [])

    func testTheFirstPathIsNoChangeUnlessThereIsNone() {
        var t = NetworkPathTracker()
        XCTAssertNil(t.update(home))
        var offline = NetworkPathTracker()
        XCTAssertEqual(offline.update(none), .lost)
        XCTAssertEqual(offline.update(home), .available)
    }

    func testLosingAndRegainingTheNetwork() {
        var t = NetworkPathTracker()
        _ = t.update(home)
        XCTAssertNil(t.update(home), "the same path again")
        XCTAssertEqual(t.update(none), .lost)
        XCTAssertNil(t.update(none))
        XCTAssertEqual(t.update(home), .available, "even the same network: links died meanwhile")
    }

    func testAnotherRouteIsAChange() {
        var t = NetworkPathTracker()
        _ = t.update(home)
        XCTAssertEqual(t.update(cafe), .changed)
        XCTAssertNil(t.update(cafe))
        let vpn = NetworkPathState(satisfied: true, route: ["utun4", "en0", "10.0.0.1"])
        XCTAssertEqual(t.update(vpn), .changed)
    }
}
