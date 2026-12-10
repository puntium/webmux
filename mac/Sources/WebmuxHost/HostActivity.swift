// When bytes last arrived from each host socket (reference:
// gtk/ghostty/src/webmux/net/activity.zig). Every `SocketConnection` made
// by `connect(path:)` stamps its path on each read that returned bytes, so
// the connection supervisor can tell a slow link (probes time out, data
// still arrives) from a dead one (GTK deviation 78). The terminals' session
// sockets are the Zig backend's and are stamped there
// (`ghostty_webmux_activity_since_ms`); the app asks both.
import Foundation
import os

public enum HostActivity {
    private static let stamps = OSAllocatedUnfairLock<[String: UInt64]>(initialState: [:])

    private static func nowNs() -> UInt64 { clock_gettime_nsec_np(CLOCK_MONOTONIC) }

    /// Bytes arrived from the host socket at `path` just now.
    public static func stamp(_ path: String) {
        let t = nowNs()
        stamps.withLock { $0[path] = t }
    }

    /// Milliseconds since bytes last arrived on any connection to `path`;
    /// nil when nothing ever has. Any thread; never blocks for long.
    public static func sinceMs(_ path: String) -> Int? {
        guard let last = stamps.withLock({ $0[path] }) else { return nil }
        let now = nowNs()
        return now > last ? Int((now - last) / 1_000_000) : 0
    }
}
