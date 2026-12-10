// Downloads, as a browser's toolbar shows them (GTK deviation 77; reference:
// gtk/ghostty/src/apprt/webmux/chrome/downloads.zig): every file-browser
// download of the app, newest first. `DownloadList` is the model: the file
// browsers feed it through `begin` / `end`, the toolbar's `DownloadsButton`
// (DownloadsUI.swift) shows it. A saved row opens the file with its default
// application; it can be shown in Finder, a running one cancelled, a
// finished one dropped from the list.
//
// The list is the app's, not a connection's. Finished rows are kept in
// `<Application Support>/downloads.json` (the GTK client's format), so the
// history survives a restart. Main thread only; the one exception is an
// item's byte counter, which the streaming task stores into.
import AppKit
import os
import WebmuxHost

@MainActor
public final class DownloadList {
    private static let logger = Logger(subsystem: "me.puntium.webmux.mac", category: "downloads")

    public enum State: String, Sendable {
        case active, saved, failed, cancelled
    }

    public enum Outcome: Sendable {
        case saved, failed, cancelled
    }

    public struct Item: Identifiable {
        public let id: UInt64
        /// The connection it came from ("" when none).
        public var conn: String
        public var name: String
        /// Where it is saved (a local path).
        public var dest: String
        public var total: Int64?
        public let counter: ByteCounter
        public var state: State
        public var error: String?
        /// When it started (unix seconds).
        public var when: Int64
        var cancel: (@MainActor () -> Void)?

        public var received: Int64 { counter.value }
    }

    /// Finished rows kept (running ones are never dropped).
    public static let maxItems = 50

    /// Newest first.
    public private(set) var items: [Item] = []
    /// A download finished since the list was last open.
    public private(set) var unseen = false
    /// The list's shape changed (a row added, ended, removed).
    public var onChange: (() -> Void)?
    /// Whether the list is on screen (a download finishing then is seen).
    public var isListOpen: () -> Bool = { false }
    /// Open a file with its default application / show it in Finder.
    public var opener: (URL) -> Void = { NSWorkspace.shared.open($0) }
    public var revealer: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }

    private let historyURL: URL?
    private var nextID: UInt64 = 1

    /// `historyURL`: the history file, read now; nil keeps nothing.
    public init(historyURL: URL?) {
        self.historyURL = historyURL
        load()
    }

    // MARK: The model

    /// A download starts streaming to `dest`.
    @discardableResult
    public func begin(conn: String, name: String, dest: String, total: Int64?, cancel: (@MainActor () -> Void)?) -> Item {
        let item = Item(id: nextID, conn: conn, name: name, dest: dest, total: total, counter: ByteCounter(), state: .active,
                        error: nil, when: Int64(Date().timeIntervalSince1970), cancel: cancel)
        nextID += 1
        items.insert(item, at: 0)
        prune()
        onChange?()
        return item
    }

    /// That download is over; `error` says why it failed.
    public func end(_ id: UInt64, _ outcome: Outcome, error: String? = nil) {
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].state == .active else { return }
        items[i].cancel = nil
        switch outcome {
        case .saved: items[i].state = .saved
        case .failed: items[i].state = .failed
        case .cancelled: items[i].state = .cancelled
        }
        items[i].error = error
        if outcome == .saved {
            if items[i].total == nil { items[i].total = items[i].received }
            if !isListOpen() { unseen = true }
        }
        save()
        onChange?()
    }

    public func item(_ id: UInt64) -> Item? { items.first { $0.id == id } }

    /// Keep every running download and the newest `maxItems` finished ones.
    private func prune() {
        var kept = 0
        items.removeAll { it in
            if it.state == .active { return false }
            kept += 1
            return kept > Self.maxItems
        }
    }

    public var anyActive: Bool { items.contains { $0.state == .active } }

    /// How far the running downloads are, as one number: nil when nothing is
    /// running or a running download's size is unknown.
    public var fraction: Double? {
        var got: Int64 = 0, want: Int64 = 0, n = 0
        for it in items where it.state == .active {
            guard let total = it.total else { return nil }
            got += min(it.received, total)
            want += total
            n += 1
        }
        if n == 0 { return nil }
        return want == 0 ? 1 : Double(got) / Double(want)
    }

    /// The list was opened: what finished has been seen.
    public func markSeen() {
        guard unseen else { return }
        unseen = false
        onChange?()
    }

    /// Cancel a running download: its file browser stops it and reports
    /// back through `end`.
    @discardableResult
    public func cancel(_ id: UInt64) -> Bool {
        guard let c = item(id)?.cancel else { return false }
        c()
        return true
    }

    /// Drop a finished row (the file stays).
    @discardableResult
    public func remove(_ id: UInt64) -> Bool {
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].state != .active else { return false }
        items.remove(at: i)
        save()
        onChange?()
        return true
    }

    /// Drop every finished row.
    public func clear() {
        items.removeAll { $0.state != .active }
        unseen = false
        save()
        onChange?()
    }

    public func exists(_ item: Item) -> Bool { FileManager.default.fileExists(atPath: item.dest) }

    /// Open a saved file with its default application.
    @discardableResult
    public func open(_ id: UInt64) -> Bool {
        guard let it = item(id), it.state == .saved, exists(it) else { return false }
        Self.logger.info("download open: \(it.dest, privacy: .public)")
        opener(URL(fileURLWithPath: it.dest))
        return true
    }

    /// Show a saved file in Finder; its folder when the file is gone.
    @discardableResult
    public func showInFolder(_ id: UInt64) -> Bool {
        guard let it = item(id), it.state == .saved else { return false }
        let url = URL(fileURLWithPath: it.dest)
        if exists(it) {
            revealer(url)
            return true
        }
        let dir = url.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: dir.path) else { return false }
        opener(dir)
        return true
    }

    // MARK: The history file

    private struct Stored: Codable {
        var conn: String?
        var name: String?
        var dest: String?
        var bytes: Int64?
        var state: String?
        var err: String?
        var when: Int64?
    }

    private struct StoredFile: Codable {
        var version: Int? = 1
        var items: [Stored]? = []
    }

    private func load() {
        guard let url = historyURL, let data = try? Data(contentsOf: url) else { return }
        guard let file = try? JSONDecoder().decode(StoredFile.self, from: data) else {
            Self.logger.warning("downloads.json ignored: not readable")
            return
        }
        for s in file.items ?? [] {
            guard let name = s.name, !name.isEmpty, let dest = s.dest, !dest.isEmpty,
                  let state = State(rawValue: s.state ?? "saved"), state != .active else { continue }
            items.append(Item(id: nextID, conn: s.conn ?? "", name: name, dest: dest, total: s.bytes,
                              counter: ByteCounter(s.bytes ?? 0), state: state, error: s.err, when: s.when ?? 0, cancel: nil))
            nextID += 1
        }
        prune()
    }

    private func save() {
        guard let url = historyURL else { return }
        let stored = items.filter { $0.state != .active }.map {
            Stored(conn: $0.conn, name: $0.name, dest: $0.dest, bytes: $0.total, state: $0.state.rawValue, err: $0.error, when: $0.when)
        }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let data = try JSONEncoder().encode(StoredFile(items: stored))
            try data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            Self.logger.warning("downloads.json not written: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: Text

    /// "0 B", "812 B", "3.4 KB", "12.0 MB", "1.25 GB" (decimal units, as
    /// Finder shows them).
    public nonisolated static func sizeText(_ n: Int64) -> String {
        let f = Double(n)
        if n < 1000 { return "\(n) B" }
        if n < 1_000_000 { return String(format: "%.1f KB", f / 1e3) }
        if n < 1_000_000_000 { return String(format: "%.1f MB", f / 1e6) }
        return String(format: "%.2f GB", f / 1e9)
    }

    /// The small line under a row's name.
    public func subText(_ it: Item, now: Date = Date()) -> String {
        var s: String
        switch it.state {
        case .active:
            s = Self.sizeText(it.received)
            if let t = it.total { s += " of \(Self.sizeText(t))" }
        case .saved:
            if !exists(it) {
                s = "File moved or deleted"
            } else if let t = it.total {
                s = Self.sizeText(t)
            } else {
                s = "Saved"
            }
        case .failed: s = "Failed: \(it.error ?? "unknown error")"
        case .cancelled: s = "Cancelled"
        }
        if !it.conn.isEmpty { s += " · \(it.conn)" }
        if it.state != .active, it.when > 0 {
            let date = Date(timeIntervalSince1970: TimeInterval(it.when))
            let today = Calendar.current.isDate(date, inSameDayAs: now)
            s += " · " + DateFormatter.localizedString(from: date, dateStyle: today ? .none : .medium, timeStyle: today ? .short : .none)
        }
        return s
    }
}
