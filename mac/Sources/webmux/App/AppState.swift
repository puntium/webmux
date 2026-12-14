// The app's state across runs: which connections were live, in the pills'
// order, which one was in front, and each workspace's zoom. Saved to
// `<Application Support>/state.json` when it changes, every `period` as a
// catch-all, and at quit; read at launch, when the app connects the same
// profiles again in the same order and puts the same one in front
// (docs/macos-client.md deviation 38). A crash leaves the last save behind,
// so the next launch restores from it the same way.
//
//     {"version": 1,
//      "connections": [{"profile": "9f2c…", "name": "devbox", "zoom": 1.1}],
//      "front": "9f2c…",
//      "unsettled": 0}
//
// A connection is a pointer to its profile in config.json, by the profile's
// id (which survives a rename); nothing of the profile is copied but its
// name, which is there for a reader of the file and as the fallback when no
// profile has the id any more (config.json edited by hand). What each
// workspace looked like is not here: panes, sizes and the focused pane are
// the layout file's (`layout/<slug>.json`), the sessions are the host's, the
// window's frame is AppKit's autosave.
//
// `unsettled` guards against a state that crashes the app when restored: it
// counts the launches in a row that restored it and did not live for
// `settleAfter` (or quit cleanly). At `maxUnsettled` the state is not
// restored and the app starts as it does with none.
//
// The file is untrusted: anything malformed is dropped entry by entry, and
// a file that is not a JSON object is no state.
import Foundation
import os
import WebmuxConnection

struct AppState: Equatable {
    static let version = 1

    struct Connection: Equatable {
        /// The profile's id in config.json.
        var profile: String
        /// The profile's name when this was saved.
        var name: String
        /// The workspace's zoom (View › Zoom In / Out).
        var zoom: Double = 1
    }

    /// The live connections, in the pills' order.
    var connections: [Connection] = []
    /// The profile id of the host in front; nil = none (the landing view).
    var front: String?
    /// Launches in a row that restored this state and did not settle.
    var unsettled = 0

    // MARK: Restore

    /// What a launch does with a saved state, against the profiles there are now.
    struct Restore: Equatable {
        struct Host: Equatable {
            var name: String
            var zoom: Double
        }
        /// The profiles to connect, in order.
        var hosts: [Host] = []
        /// The one to put in front (a name in `hosts`).
        var front: String?
        /// Saved connections whose profile is gone (the saved names).
        var missing: [String] = []
    }

    /// Resolve the pointers: each connection's profile by id, else by the
    /// saved name; one whose profile is gone, or that names a profile an
    /// earlier one already did, is left out.
    func restore(profiles: [Profile]) -> Restore {
        var out = Restore()
        for c in connections {
            let p = profiles.first { !c.profile.isEmpty && $0.id.caseInsensitiveCompare(c.profile) == .orderedSame }
                ?? profiles.first { !c.name.isEmpty && $0.name == c.name }
            guard let p else {
                out.missing.append(c.name.isEmpty ? c.profile : c.name)
                continue
            }
            if out.hosts.contains(where: { $0.name == p.name }) { continue }
            out.hosts.append(Restore.Host(name: p.name, zoom: c.zoom))
            if let front, !front.isEmpty, c.profile == front, out.front == nil { out.front = p.name }
        }
        return out
    }

    // MARK: The file

    /// Zoom outside this range is not a zoom the app can have set
    /// (`MainWindowController.zoomLevels`); it reads as 1.
    static let zoomRange: ClosedRange<Double> = 0.25...4

    /// nil when `data` is not a JSON object.
    static func parse(_ data: Data) -> AppState? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        var s = AppState()
        for item in root["connections"] as? [Any] ?? [] {
            guard let o = item as? [String: Any] else { continue }
            let profile = o["profile"] as? String ?? ""
            let name = o["name"] as? String ?? ""
            if profile.isEmpty && name.isEmpty { continue }
            var zoom = 1.0
            // A JSON true is an NSNumber too; it is not a zoom.
            if let n = o["zoom"] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), zoomRange.contains(n.doubleValue) {
                zoom = n.doubleValue
            }
            s.connections.append(Connection(profile: profile, name: name, zoom: zoom))
        }
        if let f = root["front"] as? String, !f.isEmpty { s.front = f }
        if let n = root["unsettled"] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
            s.unsettled = max(0, min(n.intValue, 1000))
        }
        return s
    }

    /// The file's text: stable key order, one connection per line, so two
    /// saves of the same state are the same bytes.
    func serialized() -> String {
        func str(_ s: String) -> String {
            let d = (try? JSONSerialization.data(withJSONObject: s, options: .fragmentsAllowed)) ?? Data("\"\"".utf8)
            return String(decoding: d, as: UTF8.self)
        }
        var out = "{\n  \"version\": \(Self.version),\n  \"connections\": ["
        for (i, c) in connections.enumerated() {
            out += i == 0 ? "\n" : ",\n"
            out += "    {\"profile\": \(str(c.profile)), \"name\": \(str(c.name))"
            // `description` is the shortest text that reads back as the same Double.
            if c.zoom != 1, c.zoom.isFinite { out += ", \"zoom\": \(c.zoom.description)" }
            out += "}"
        }
        out += connections.isEmpty ? "]" : "\n  ]"
        out += ",\n  \"front\": \(front.map(str) ?? "null")"
        out += ",\n  \"unsettled\": \(unsettled)\n}\n"
        return out
    }
}

/// Owns `state.json`: reads it at launch, and from `start` on writes the
/// state `capture` returns whenever it differs from what the file holds.
@MainActor
final class AppStateKeeper {
    private static let logger = Logger(subsystem: "me.puntium.webmux.mac", category: "state")

    /// A change is on disk this long after it happened (a burst is one write).
    static let saveDelay: TimeInterval = 0.5
    /// The catch-all save, for what changes without telling (zoom).
    static let period: TimeInterval = 30
    /// A launch that lived this long restored a state that is safe to restore.
    static let settleAfter: TimeInterval = 15
    /// This many launches in a row that died before settling: not restored again.
    static let maxUnsettled = 2

    let url: URL
    /// What the file held at launch (nil: no file, or one that is no state).
    let loaded: AppState?
    private var capture: (() -> AppState)?
    private var unsettled = 0
    /// The text last written (or found at launch), to skip equal writes.
    private var onDisk: String?
    private var closed = false
    private var pending: Timer?
    private var periodic: Timer?
    private var settle: Timer?

    init(url: URL) {
        self.url = url
        if let data = try? Data(contentsOf: url) {
            loaded = AppState.parse(data)
            if loaded == nil { Self.logger.warning("state.json ignored: not a JSON object") }
        } else {
            loaded = nil
        }
    }

    /// Whether the saved state crashed the app too often to be tried again.
    var gaveUp: Bool { (loaded?.unsettled ?? 0) >= Self.maxUnsettled }

    /// The state this launch restores: nil when there is none, when it holds
    /// no connection, or when restoring it was given up on.
    var toRestore: AppState? {
        guard let loaded, !loaded.connections.isEmpty, !gaveUp else { return nil }
        return loaded
    }

    /// Call before restoring `toRestore`: the file now says this launch is
    /// trying, so a crash on the way counts against the state.
    func beginRestore() {
        guard var s = toRestore else { return }
        unsettled = s.unsettled + 1
        s.unsettled = unsettled
        write(s)
    }

    /// The app is up (and whatever was to be restored is under way): from
    /// here on the file follows `capture`.
    func start(capture: @escaping () -> AppState) {
        guard self.capture == nil, !closed else { return }
        self.capture = capture
        periodic = Timer.scheduledTimer(withTimeInterval: Self.period, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveIfChanged() }
        }
        periodic?.tolerance = Self.period / 10
        settle = Timer.scheduledTimer(withTimeInterval: Self.settleAfter, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.settled() }
        }
        noteChanged()
    }

    /// Something the state holds changed: save soon. Cheap; call freely.
    func noteChanged() {
        guard capture != nil, !closed, pending == nil else { return }
        pending = Timer.scheduledTimer(withTimeInterval: Self.saveDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pending = nil
                self?.saveIfChanged()
            }
        }
    }

    /// This launch has lived long enough: the state is safe to restore.
    func settled() {
        settle?.invalidate()
        settle = nil
        guard unsettled != 0 else { return }
        unsettled = 0
        saveIfChanged()
    }

    /// Write the current state unless the file already holds it.
    func saveIfChanged() {
        guard let capture, !closed else { return }
        var s = capture()
        s.unsettled = unsettled
        write(s)
    }

    /// Quit: the last save, as a settled state. Nothing is written after it
    /// (the connections are torn down next, and that is not the state).
    func finish() {
        guard !closed else { return }
        unsettled = 0
        saveIfChanged()
        closed = true
        for t in [pending, periodic, settle] { t?.invalidate() }
        pending = nil
        periodic = nil
        settle = nil
    }

    private func write(_ state: AppState) {
        let text = state.serialized()
        if text == onDisk { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try Data(text.utf8).write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            onDisk = text
        } catch {
            Self.logger.warning("state.json not written: \(String(describing: error), privacy: .public)")
        }
    }
}
