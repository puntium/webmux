// Links in a terminal pane (PARITY T-24, T-25, T-26, C-11; GTK reference
// terminal/links.zig and panels/model.zig `urlKind`): what counts as a link, how a
// URL under the pointer is found in a row of text, and the per-host dedupe of the
// host's `open-url` relay frames.
//
// Detection for the click is done here, in Swift, over the row text read from
// the core (`ghostty_surface_read_text`), so a click the program gets (mouse
// reporting) still opens the link and Shift+click can copy it; the core's own
// link rule (installed by `ghostty_config_webmux_links`, see TerminalConfig.swift)
// does the hover underline with the same regex, the xterm.js web-links addon's
// `strictUrlRegex`. OSC 8 hyperlinks come from the core's cell state
// (`TerminalPaneView.osc8URL(at:)`).
import Foundation

/// What a URL is, for the click rules (T-24/T-25, GTK deviation 26).
public enum LinkKind: Equatable, Sendable {
    /// http(s): a plain click opens the browser, Shift+click copies.
    case http
    /// mailto: never opened by a click; the chooser offers Open (mail app) and Copy.
    case mailto
    /// Anything else (file:, ssh:, …): the chooser offers Copy only.
    case other
    /// The host's `open-url` relay (a program ran xdg-open): the chooser,
    /// Cancel / Copy / Open in browser (C-11, M-04), unless the frame answers a
    /// click the client already acted on (`ClickedLink`).
    case relay

    public init(url: String) {
        let lower = url.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            self = .http
        } else if lower.hasPrefix("mailto:") {
            self = .mailto
        } else {
            self = .other
        }
    }

    /// Only http(s) links act on a click (T-25).
    public var isClickable: Bool { self == .http }
}

public enum TerminalLinks {
    /// xterm.js web-links `strictUrlRegex` (also gtk config.zig `url_regex`), in
    /// ICU syntax: http(s) only, no trailing punctuation. NUL is excluded because
    /// the core renders an empty cell as U+0000 in text dumps.
    static let urlPattern = #"(?:https?|HTTPS?)://[^\s\x00"'!*(){}|\\^<>`]*[^\s\x00"':,.!?{}|\\^~\[\]`()<>]"#

    static let urlRegex: NSRegularExpression = {
        // The pattern is a constant; a failure here is a bug caught by the tests.
        (try? NSRegularExpression(pattern: urlPattern)) ?? NSRegularExpression()
    }()

    /// A URL found in a row.
    public struct Match: Equatable {
        public var url: String
        /// Columns (character offsets into the row text) the URL covers.
        public var range: Range<Int>
    }

    /// Every URL in a row of terminal text, in order.
    public static func urls(in row: String) -> [Match] {
        let ns = row as NSString
        return urlRegex.matches(in: row, range: NSRange(location: 0, length: ns.length)).map { m in
            Match(url: ns.substring(with: m.range), range: m.range.location..<(m.range.location + m.range.length))
        }
    }

    /// The URL whose text covers `column` (a UTF-16 offset into `row`, which is
    /// one cell per character for the terminal's text dump), or nil.
    public static func url(in row: String, atColumn column: Int) -> Match? {
        urls(in: row).first { $0.range.contains(column) }
    }

    /// The grid cell under a point, in the pane's own coordinates (origin at the
    /// bottom-left, as AppKit has it): `topY` is measured from the top edge. The
    /// grid starts `TerminalConfig.padding` from the top-left corner (T-09,
    /// `window-padding-balance = false`).
    public static func cell(x: CGFloat, topY: CGFloat, cellSize: CGSize, columns: Int, rows: Int) -> (col: Int, row: Int)? {
        guard cellSize.width > 0, cellSize.height > 0, columns > 0, rows > 0 else { return nil }
        let fx = (x - TerminalConfig.padding) / cellSize.width
        let fy = (topY - TerminalConfig.padding) / cellSize.height
        guard fx >= 0, fy >= 0 else { return nil }
        let col = Int(fx.rounded(.down))
        let row = Int(fy.rounded(.down))
        guard col < columns, row < rows else { return nil }
        return (col, row)
    }
}

/// The link a click last opened or copied, and when. A program with mouse
/// reporting on sees that click too, and one that opens links itself (Claude
/// Code) runs xdg-open on the host, which comes back as an `open-url` frame for
/// the same URL: that frame is the click again, not a question to ask. GTK
/// reference: panels/url.zig `noteClicked` / `takeClicked`.
@MainActor
public final class ClickedLink {
    public static let shared = ClickedLink()

    /// How long after a click a request for the same URL counts as that click
    /// (the program's xdg-open, the host's spool watcher, the socket).
    public static let window: TimeInterval = 3

    private var last: (url: String, at: TimeInterval)?
    private let now: () -> TimeInterval

    public init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
    }

    /// A click on `url` was acted on (opened or copied).
    public func note(_ url: String) {
        last = (url, now())
    }

    /// True, once, if `url` is the link clicked a moment ago.
    public func take(_ url: String) -> Bool {
        guard let c = last, now() - c.at <= Self.window, Self.sameLink(c.url, url) else { return false }
        last = nil
        return true
    }

    /// The program may normalise the URL it opens (a trailing slash).
    static func sameLink(_ a: String, _ b: String) -> Bool {
        func trim(_ s: String) -> Substring {
            var t = Substring(s)
            while t.hasSuffix("/") { t = t.dropLast() }
            return t
        }
        return trim(a) == trim(b)
    }
}

/// C-11: an `open-url` frame is broadcast on every socket of the host when the
/// session that asked is unknown, and a `notification` frame on every socket
/// when it fires and again whenever its session is attached anew, so each `id`
/// is acted on at most once per host. Keyed by the host's socket path; bounded
/// so a long-lived app never grows.
@MainActor
public final class HostFrameDedupe {
    public static let shared = HostFrameDedupe()

    private var seen: [String: [String]] = [:]
    private let limit: Int

    public init(limit: Int = 256) {
        self.limit = limit
    }

    /// True the first time `id` is seen for `host`.
    public func shouldShow(id: String, host: String) -> Bool {
        var ids = seen[host] ?? []
        if ids.contains(id) { return false }
        ids.append(id)
        if ids.count > limit { ids.removeFirst(ids.count - limit) }
        seen[host] = ids
        return true
    }

    public func reset(host: String) {
        seen[host] = nil
    }
}
