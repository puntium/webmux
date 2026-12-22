// Tells the engine when the Mac's network goes, comes back or becomes
// another one (deviation 39; not in main.js), so that connections act on it
// at once instead of finding out from timeouts. The rule is a value type
// over plain path descriptions; `NetworkWatcher` feeds it from
// NWPathMonitor, which costs nothing while nothing changes.
import Foundation
import Network

public enum NetworkChange: Sendable, Equatable {
    /// there is no usable network any more
    case lost
    /// there is one again
    case available
    /// there still is one, but the route is another (another Wi-Fi, a cable, a VPN)
    case changed
}

struct NetworkPathState: Equatable, Sendable {
    var satisfied: Bool
    /// The interfaces in the system's order of preference, then the gateways.
    var route: [String]

    init(satisfied: Bool, route: [String]) {
        self.satisfied = satisfied
        self.route = route
    }

    init(_ path: NWPath) {
        satisfied = path.status == .satisfied
        route = path.availableInterfaces.map(\.name) + path.gateways.map { "\($0)" }
    }
}

struct NetworkPathTracker {
    private var last: NetworkPathState?

    /// What the new path means against the one before (nil: nothing).
    mutating func update(_ new: NetworkPathState) -> NetworkChange? {
        let old = last
        last = new
        guard new.satisfied else { return old?.satisfied == false ? nil : .lost }
        guard let old else { return nil }
        if !old.satisfied { return .available }
        return old.route == new.route ? nil : .changed
    }
}

public final class NetworkWatcher: @unchecked Sendable {
    /// Joining a network reports several paths within moments; only the one
    /// that stands this long counts.
    static let settleMs = 300

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "webmux.network", qos: .utility)
    // queue only
    private var tracker = NetworkPathTracker()
    private var pending: DispatchWorkItem?

    /// `onChange` runs on the watcher's own queue.
    public init(onChange: @escaping @Sendable (NetworkChange) -> Void) {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let state = NetworkPathState(path)
            self.pending?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.pending = nil
                if let change = self.tracker.update(state) { onChange(change) }
            }
            self.pending = item
            self.queue.asyncAfter(deadline: .now() + .milliseconds(Self.settleMs), execute: item)
        }
        monitor.start(queue: queue)
    }

    deinit { monitor.cancel() }
}
