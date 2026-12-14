import XCTest
import WebmuxConnection
@testable import webmux

/// `state.json` (docs/macos-client.md deviation 38): the file's text, the
/// pointers to profiles, and when the keeper writes. The restore itself is
/// verified by running the app (mac/README.md › Smoke).
final class AppStateTests: XCTestCase {
    private func state() -> AppState {
        AppState(connections: [
            .init(profile: "aaaa000000000001", name: "box"),
            .init(profile: "aaaa000000000002", name: "say \"hi\"", zoom: 1.1),
        ], front: "aaaa000000000002")
    }

    func testTheTextRoundTripsAndIsStable() throws {
        let s = state()
        XCTAssertEqual(s.serialized(), """
        {
          "version": 1,
          "connections": [
            {"profile": "aaaa000000000001", "name": "box"},
            {"profile": "aaaa000000000002", "name": "say \\"hi\\"", "zoom": 1.1}
          ],
          "front": "aaaa000000000002",
          "unsettled": 0
        }

        """)
        XCTAssertEqual(AppState.parse(Data(s.serialized().utf8)), s)
        let empty = AppState()
        XCTAssertEqual(empty.serialized(), "{\n  \"version\": 1,\n  \"connections\": [],\n  \"front\": null,\n  \"unsettled\": 0\n}\n")
        XCTAssertEqual(AppState.parse(Data(empty.serialized().utf8)), empty)
    }

    func testAMalformedFileLosesOnlyWhatIsMalformed() {
        XCTAssertNil(AppState.parse(Data("[1,2]".utf8)))
        XCTAssertNil(AppState.parse(Data("{\"connections\":".utf8)))
        XCTAssertEqual(AppState.parse(Data("{}".utf8)), AppState())
        let text = """
        {"connections": [7, {"profile": 5}, {"profile": "ab", "zoom": "big"}, {"name": "old", "zoom": 400},
                         {"profile": "cd", "name": "c", "zoom": true}, {"profile": "ef", "zoom": 2}],
         "front": 3, "unsettled": -4, "more": {}}
        """
        XCTAssertEqual(AppState.parse(Data(text.utf8)), AppState(connections: [
            .init(profile: "ab", name: ""), .init(profile: "", name: "old"),
            .init(profile: "cd", name: "c"), .init(profile: "ef", name: "", zoom: 2),
        ]))
    }

    func testConnectionsPointAtProfilesByIdThenByName() {
        let profiles = [
            Profile(id: "aaaa000000000002", name: "renamed", host: "h2"),
            Profile(id: "bbbb000000000009", name: "box", host: "h1"),
            Profile(id: "cccc000000000003", name: "other", host: "h3"),
        ]
        var s = state()
        s.connections.append(.init(profile: "dddd000000000004", name: "gone"))
        // a second pointer to a profile already restored
        s.connections.append(.init(profile: "BBBB000000000009", name: "x"))
        let r = s.restore(profiles: profiles)
        // "box": its id is no profile's any more, the name still is one;
        // the second follows its id through the rename, and is the front.
        XCTAssertEqual(r.hosts, [.init(name: "box", zoom: 1), .init(name: "renamed", zoom: 1.1)])
        XCTAssertEqual(r.front, "renamed")
        XCTAssertEqual(r.missing, ["gone"])

        // the front host's profile is gone: nothing in front
        s.front = "dddd000000000004"
        XCTAssertNil(s.restore(profiles: profiles).front)
        XCTAssertEqual(AppState().restore(profiles: profiles), AppState.Restore())
    }

    private func scratch() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("webmux-state-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir.appendingPathComponent("state.json")
    }

    private func onDisk(_ url: URL) -> AppState? {
        (try? Data(contentsOf: url)).flatMap(AppState.parse)
    }

    @MainActor
    func testTheKeeperWritesWhatChangesAndTheLastStateAtQuit() throws {
        let url = scratch()
        let first = AppStateKeeper(url: url)
        XCTAssertNil(first.loaded)
        XCTAssertNil(first.toRestore)
        var current = AppState()
        // not started: nothing is written (the launch has not restored yet)
        first.saveIfChanged()
        first.noteChanged()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        first.start { current }
        first.saveIfChanged()
        XCTAssertEqual(onDisk(url), AppState())
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int, 0o600)

        current = state()
        first.saveIfChanged()
        XCTAssertEqual(onDisk(url), state())
        // an equal state is not written again
        try FileManager.default.removeItem(at: url)
        first.saveIfChanged()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        // quit writes the state as it is then, and nothing after it
        current.front = "aaaa000000000001"
        first.finish()
        XCTAssertEqual(onDisk(url)?.front, "aaaa000000000001")
        current = AppState()
        first.saveIfChanged()
        first.finish()
        XCTAssertEqual(onDisk(url)?.connections.count, 2)

        // the next launch finds it
        let second = AppStateKeeper(url: url)
        XCTAssertEqual(second.toRestore?.connections.map(\.name), ["box", "say \"hi\""])
        second.finish()
    }

    @MainActor
    func testAStateThatKeepsCrashingTheAppIsGivenUpOn() throws {
        let url = scratch()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(state().serialized().utf8).write(to: url)

        // Two launches restore it and die before settling (no finish).
        for attempt in 1...AppStateKeeper.maxUnsettled {
            let k = AppStateKeeper(url: url)
            XCTAssertNotNil(k.toRestore, "attempt \(attempt)")
            k.beginRestore()
            XCTAssertEqual(onDisk(url)?.unsettled, attempt)
            let live = state()
            k.start { live }
            k.saveIfChanged()
            XCTAssertEqual(onDisk(url)?.unsettled, attempt, "a save before settling keeps the count")
        }
        // The third does not restore it, and starts from nothing.
        let third = AppStateKeeper(url: url)
        XCTAssertTrue(third.gaveUp)
        XCTAssertNil(third.toRestore)
        XCTAssertEqual(third.loaded?.connections.count, 2)
        third.beginRestore()
        third.start { AppState() }
        third.saveIfChanged()
        XCTAssertEqual(onDisk(url), AppState())
        third.finish()

        // A launch that settles, or quits cleanly, clears the count.
        try Data(state().serialized().utf8).write(to: url)
        for clean in [false, true] {
            let k = AppStateKeeper(url: url)
            k.beginRestore()
            XCTAssertEqual(onDisk(url)?.unsettled, 1)
            let live = state()
            k.start { live }
            if clean { k.finish() } else { k.settled() }
            XCTAssertEqual(onDisk(url), state())
            if !clean { k.finish() }
        }
    }
}
