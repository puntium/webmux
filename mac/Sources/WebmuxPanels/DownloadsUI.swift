// The toolbar's download button and its list (GTK deviation 77; the model is
// `DownloadList`). The button is in the toolbar only while there is a
// download to list. While one streams it carries a thin progress meter (all
// running downloads together); its icon takes the accent colour when one has
// finished since the list was last opened. A click opens a popover with the
// list, newest first: a running row has a progress bar, bytes of the total
// and a cancel button; a saved row opens its file on a click and has "Show
// in Finder" and "Remove from the list"; "Clear" forgets the finished rows.
import AppKit

@MainActor
public final class DownloadsButton: NSView, NSPopoverDelegate {
    public let list: DownloadList
    /// Whether the toolbar should hold the button changed (`wantsShown`).
    public var onShownChange: (() -> Void)?

    private let button = NSButton()
    private let meter = DownloadMeterView()
    private var popover: NSPopover?
    private var content: DownloadsListController?
    private var ticker: Timer?
    static let tickMs = 150

    public init(list: DownloadList) {
        self.list = list
        super.init(frame: NSRect(x: 0, y: 0, width: 38, height: 28))
        translatesAutoresizingMaskIntoConstraints = false

        button.bezelStyle = .toolbar
        button.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: "Downloads")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 16, weight: .regular))
        button.imagePosition = .imageOnly
        button.toolTip = "Downloads"
        button.target = self
        button.action = #selector(toggle(_:))
        button.refusesFirstResponder = true
        button.translatesAutoresizingMaskIntoConstraints = false
        meter.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        addSubview(meter)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 38),
            heightAnchor.constraint(equalToConstant: 28),
            button.leadingAnchor.constraint(equalTo: leadingAnchor),
            button.trailingAnchor.constraint(equalTo: trailingAnchor),
            button.topAnchor.constraint(equalTo: topAnchor),
            button.bottomAnchor.constraint(equalTo: bottomAnchor),
            meter.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            meter.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            meter.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
            meter.heightAnchor.constraint(equalToConstant: 2.5),
        ])
        list.isListOpen = { [weak self] in self?.isOpen ?? false }
        list.onChange = { [weak self] in self?.changed() }
        changed()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// In the toolbar while there is something to list; emptied while its
    /// list is open, it stays until that closes.
    public var wantsShown: Bool { !list.items.isEmpty || isOpen }

    public var isOpen: Bool { popover?.isShown == true }

    /// What the button shows (the control socket).
    public var isBusy: Bool { list.anyActive }

    @objc public func toggle(_ sender: Any?) {
        if isOpen {
            popover?.close()
            return
        }
        guard window != nil else { return }
        let c = DownloadsListController(list: list)
        c.onDone = { [weak self] in self?.popover?.close() }
        let p = NSPopover()
        p.behavior = .transient
        p.contentViewController = c
        p.delegate = self
        content = c
        popover = p
        // Opening the list is having seen it; a file may have moved since.
        list.markSeen()
        c.rebuild()
        p.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
        refresh()
    }

    public func popoverDidClose(_ notification: Notification) {
        popover = nil
        content = nil
        onShownChange?()
    }

    /// The list changed shape: rebuild the rows, and run the ticker while
    /// anything is streaming.
    private func changed() {
        if list.anyActive, ticker == nil {
            ticker = Timer.scheduledTimer(withTimeInterval: Double(Self.tickMs) / 1000, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
        }
        content?.rebuild()
        refresh()
        onShownChange?()
    }

    private func tick() {
        refresh()
        if !list.anyActive {
            ticker?.invalidate()
            ticker = nil
        }
    }

    /// The moving parts: the button's meter and the running rows.
    private func refresh() {
        button.contentTintColor = list.unseen ? .controlAccentColor : nil
        meter.state = list.anyActive ? (list.fraction.map { .fraction($0) } ?? .indeterminate) : .hidden
        content?.refresh()
    }
}

/// The thin meter under the button's icon.
@MainActor
final class DownloadMeterView: NSView {
    enum State: Equatable { case hidden, indeterminate, fraction(Double) }

    var state: State = .hidden {
        didSet {
            if state != oldValue {
                isHidden = state == .hidden
                needsDisplay = true
            }
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds
        NSColor.tertiaryLabelColor.setFill()
        NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
        var fill = r
        switch state {
        case .hidden: return
        case .indeterminate:
            NSColor.controlAccentColor.withAlphaComponent(0.5).setFill()
        case .fraction(let f):
            fill.size.width = r.width * CGFloat(max(0, min(1, f)))
            NSColor.controlAccentColor.setFill()
        }
        NSBezierPath(roundedRect: fill, xRadius: r.height / 2, yRadius: r.height / 2).fill()
    }
}

/// The popover's content: a title with "Clear", the rows, or "No downloads".
@MainActor
final class DownloadsListController: NSViewController {
    static let width: CGFloat = 340
    static let maxListHeight: CGFloat = 380

    let list: DownloadList
    /// A row opened its file or showed it in Finder: the popover closes.
    var onDone: (() -> Void)?

    private let clearButton = NSButton(title: "Clear", target: nil, action: nil)
    private let empty = NSTextField(labelWithString: "No downloads")
    private let scroll = NSScrollView()
    private let rows = NSStackView()
    private var listHeight: NSLayoutConstraint?
    /// The bottom of the content: under the rows, or under "No downloads".
    private var listBottom: [NSLayoutConstraint] = []
    private var emptyBottom: [NSLayoutConstraint] = []
    private var live: [DownloadRowView] = []

    init(list: DownloadList) {
        self.list = list
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: Self.width, height: 80))

        let title = NSTextField(labelWithString: "Downloads")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        clearButton.bezelStyle = .accessoryBarAction
        clearButton.controlSize = .small
        clearButton.toolTip = "Forget the finished downloads (the files stay)"
        clearButton.target = self
        clearButton.action = #selector(clearClicked(_:))
        let top = NSStackView(views: [title, NSView(), clearButton])
        top.orientation = .horizontal
        top.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 6, right: 10)
        top.translatesAutoresizingMaskIntoConstraints = false

        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 0
        rows.translatesAutoresizingMaskIntoConstraints = false
        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(rows)
        scroll.documentView = doc
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        empty.textColor = .secondaryLabelColor
        empty.alignment = .center
        empty.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(top)
        root.addSubview(scroll)
        root.addSubview(empty)
        let h = scroll.heightAnchor.constraint(equalToConstant: 0)
        listHeight = h
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: Self.width),
            top.topAnchor.constraint(equalTo: root.topAnchor),
            top.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            top.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: top.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            h,
            empty.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            empty.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            rows.topAnchor.constraint(equalTo: doc.topAnchor),
            rows.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            rows.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            rows.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
        ])
        listBottom = [scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -6)]
        emptyBottom = [
            empty.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 6),
            empty.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
        ]
        view = root
    }

    /// One row per download, newest first.
    func rebuild() {
        loadViewIfNeeded()
        for v in rows.arrangedSubviews {
            rows.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        live.removeAll()
        for it in list.items {
            let row = DownloadRowView(item: it, list: list)
            row.onDone = { [weak self] in self?.onDone?() }
            rows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
            if it.state == .active { live.append(row) }
        }
        let none = list.items.isEmpty
        empty.isHidden = !none
        NSLayoutConstraint.deactivate(none ? listBottom : emptyBottom)
        NSLayoutConstraint.activate(none ? emptyBottom : listBottom)
        clearButton.isEnabled = list.items.contains { $0.state != .active }
        rows.layoutSubtreeIfNeeded()
        listHeight?.constant = min(rows.fittingSize.height, Self.maxListHeight)
        view.layoutSubtreeIfNeeded()
        preferredContentSize = view.fittingSize
    }

    /// The running rows' progress.
    func refresh() {
        for row in live { row.refresh() }
    }

    @objc private func clearClicked(_ sender: Any?) { list.clear() }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// One download: name, a progress bar while it runs, the small line, and
/// its side buttons. A click on a saved row opens the file.
@MainActor
final class DownloadRowView: NSView {
    let id: UInt64
    private let list: DownloadList
    private let sub = NSTextField(labelWithString: "")
    private let bar = NSProgressIndicator()
    private var canOpen = false
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    var onDone: (() -> Void)?

    init(item it: DownloadList.Item, list: DownloadList) {
        id = it.id
        self.list = list
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        toolTip = it.dest
        canOpen = it.state == .saved && list.exists(it)

        let name = NSTextField(labelWithString: "")
        name.lineBreakMode = .byTruncatingMiddle
        name.font = .systemFont(ofSize: 13)
        // A saved file that has since been moved or deleted is struck
        // through and does not open.
        let gone = it.state == .saved && !canOpen
        var attrs: [NSAttributedString.Key: Any] = [.foregroundColor: canOpen || it.state == .active ? NSColor.labelColor : NSColor.secondaryLabelColor]
        if gone { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        name.attributedStringValue = NSAttributedString(string: it.name, attributes: attrs)
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        sub.font = .systemFont(ofSize: 11)
        sub.textColor = it.state == .failed ? .systemRed : .secondaryLabelColor
        sub.lineBreakMode = .byTruncatingTail
        sub.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        bar.style = .bar
        bar.controlSize = .small
        bar.minValue = 0
        bar.maxValue = 1
        bar.isHidden = it.state != .active

        let text = NSStackView(views: [name, bar, sub])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        // The text takes the row's width; the side buttons sit at its end.
        text.setHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        text.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        bar.widthAnchor.constraint(equalTo: text.widthAnchor).isActive = true

        var side: [NSView] = []
        switch it.state {
        case .active:
            side.append(sideButton("xmark.circle", "Cancel", #selector(cancelClicked(_:))))
        case .saved:
            side.append(sideButton("folder", "Show in Finder", #selector(folderClicked(_:))))
            side.append(sideButton("xmark", "Remove from the list", #selector(removeClicked(_:))))
        case .failed, .cancelled:
            side.append(sideButton("xmark", "Remove from the list", #selector(removeClicked(_:))))
        }
        let row = NSStackView(views: [text] + side)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 4
        row.distribution = .fill
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(it.name)
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func sideButton(_ symbol: String, _ tip: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: "", target: self, action: action)
        b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
        b.imagePosition = .imageOnly
        b.bezelStyle = .accessoryBarAction
        b.isBordered = false
        b.toolTip = tip
        b.refusesFirstResponder = true
        b.setContentHuggingPriority(.required, for: .horizontal)
        return b
    }

    func refresh() {
        guard let it = list.item(id) else { return }
        sub.stringValue = list.subText(it)
        guard it.state == .active else { return }
        if let t = it.total {
            bar.isIndeterminate = false
            bar.doubleValue = t == 0 ? 1 : Double(min(it.received, t)) / Double(t)
        } else if !bar.isIndeterminate {
            bar.isIndeterminate = true
            bar.startAnimation(nil)
        }
    }

    // A click on the row itself opens the saved file.

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for a in trackingAreas { removeTrackingArea(a) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        guard hovering, canOpen else { return }
        NSColor.labelColor.withAlphaComponent(0.07).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 1), xRadius: 5, yRadius: 5).fill()
    }

    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        if list.open(id) { onDone?() }
    }

    override func accessibilityPerformPress() -> Bool {
        if list.open(id) { onDone?() }
        return true
    }

    @objc private func cancelClicked(_ sender: Any?) { list.cancel(id) }

    @objc private func folderClicked(_ sender: Any?) {
        if list.showInFolder(id) { onDone?() }
    }

    @objc private func removeClicked(_ sender: Any?) {
        // Not from inside the click of a button this destroys.
        let list = self.list, id = self.id
        DispatchQueue.main.async { MainActor.assumeIsolated { _ = list.remove(id) } }
    }
}
