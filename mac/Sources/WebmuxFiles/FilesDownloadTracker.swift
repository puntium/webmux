// How a file-browser pane tells the app about its downloads (reference:
// gtk/ghostty/src/apprt/webmux/iface.zig `services.downloadBegin` /
// `downloadEnd`; GTK deviation 77). The app's download list shows them
// behind a toolbar button, with progress and a cancel.
import Foundation
import WebmuxHost

public enum FilesDownloadOutcome: Sendable, Equatable {
    case saved, failed, cancelled
}

public struct FilesDownloadTracker {
    /// What `begin` hands back: the id for `end`, and the counter the
    /// streaming task keeps at the bytes written so far.
    public struct Ticket {
        public let id: UInt64
        public let counter: ByteCounter
        public init(id: UInt64, counter: ByteCounter) {
            self.id = id
            self.counter = counter
        }
    }

    /// A download starts streaming to `destination` (`total` bytes, if the
    /// host said). `cancel` stops it; the pane then reports `.cancelled`
    /// through `end`. Main thread.
    public var begin: @MainActor (_ name: String, _ destination: URL, _ total: Int64?, _ cancel: @escaping @MainActor () -> Void) -> Ticket
    /// That download is over; `error` says why it failed. Main thread.
    public var end: @MainActor (_ id: UInt64, _ outcome: FilesDownloadOutcome, _ error: String?) -> Void

    public init(begin: @escaping @MainActor (String, URL, Int64?, @escaping @MainActor () -> Void) -> Ticket,
                end: @escaping @MainActor (UInt64, FilesDownloadOutcome, String?) -> Void) {
        self.begin = begin
        self.end = end
    }
}

/// Whether the user cancelled a running download in the list.
@MainActor
final class DownloadStop {
    var requested = false
}
