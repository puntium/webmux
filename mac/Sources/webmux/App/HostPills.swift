// The toolbar's host switcher: one pill per live connection, coloured by its
// status (green connected, yellow connecting / degraded, red retrying /
// failed), with the host's name in small type above the minimap of its
// workspace's panes, so every host's layout is visible at once. Click a pill
// to bring its host to the front; click a pane in its minimap to bring the
// host to the front with that pane focused; drag a pill sideways to reorder
// the hosts (the order ⌘1…⌘9 follow, and the one a launch restores).
//
// A drag: the pill itself stays in the stack, invisible, and takes its new
// slot as soon as the pointer carries it past a neighbour's middle, while a
// picture of it follows the pointer. The order is the view's own until the
// button comes up; `onReorder` then hands it to the hub.
import AppKit
import WebmuxPanels
import WebmuxWorkspace

/// One switcher entry: a live connection (or the dev host).
struct HostEntry {
    var name: String
    var kind: HostStatusKind
    var active: Bool
    /// The host's workspace view (nil until the connection is up).
    var workspace: WorkspaceView?
    /// False: the pill keeps its place and nothing is dragged past it (the
    /// dev host, which is not one of the engine's connections).
    var movable = true
}

@MainActor
final class HostPillsView: NSStackView {
    /// A pill clicked (host name).
    var onSelectHost: ((String) -> Void)?
    /// A pane in a pill's minimap clicked (host name, pane id).
    var onSelectPane: ((String, String) -> Void)?
    /// A drag ended with the pills in a new order (every host name, in order).
    var onReorder: (([String]) -> Void)?

    private(set) var pills: [HostPill] = []

    /// The pointer travels this far sideways before a press becomes a drag.
    static let dragThreshold: CGFloat = 4
    static let slideDuration: TimeInterval = 0.15

    private struct Drag {
        let pill: HostPill
        /// The picture of the pill that follows the pointer.
        let ghost: NSImageView
        /// Pointer x minus the pill's left edge when the drag began.
        let grab: CGFloat
        /// The order the drag began with.
        let from: [String]
    }
    private var drag: Drag?
    var isDragging: Bool { drag != nil }

    init() {
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 6
        alignment = .centerY
        setHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Rebuild to `entries`, reusing each host's pill (its minimap binding).
    func set(_ entries: [HostEntry]) {
        var entries = entries
        if let d = drag {
            if entries.contains(where: { $0.name == d.pill.name && $0.movable }) {
                // Mid-drag the order is the drag's; a host new to the list
                // goes to the end.
                let order = pills.map(\.name)
                func rank(_ e: HostEntry) -> Int { order.firstIndex(of: e.name) ?? order.count }
                entries = entries.enumerated()
                    .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
                    .map(\.element)
            } else {
                // The dragged host went away.
                endDrag(commit: false)
            }
        }
        var next: [HostPill] = []
        for (i, e) in entries.enumerated() {
            let pill = pills.first { $0.name == e.name } ?? HostPill(name: e.name)
            pill.onSelect = { [weak self] in self?.onSelectHost?(e.name) }
            pill.onSelectPane = { [weak self] id in self?.onSelectPane?(e.name, id) }
            pill.onDrag = { [weak self, weak pill] phase in
                guard let self, let pill else { return }
                switch phase {
                case .began(let at): self.beginDrag(pill, at: at)
                case .moved(let to): self.moveDrag(to: to)
                case .ended: self.endDrag(commit: true)
                }
            }
            pill.update(e, shortcut: i < 9 ? i + 1 : nil)
            next.append(pill)
        }
        for old in pills where !next.contains(where: { $0 === old }) {
            old.minimap.workspace = nil
            removeArrangedSubview(old)
            old.removeFromSuperview()
        }
        for (i, p) in next.enumerated() {
            if p.superview !== self {
                insertArrangedSubview(p, at: i)
            } else if arrangedSubviews.firstIndex(of: p) != i {
                removeArrangedSubview(p)
                insertArrangedSubview(p, at: i)
            }
        }
        pills = next
        invalidateIntrinsicContentSize()
    }

    func pill(named name: String) -> HostPill? { pills.first { $0.name == name } }

    // MARK: Drag to reorder

    /// `at`: where the button went down, in window coordinates.
    private func beginDrag(_ pill: HostPill, at: NSPoint) {
        guard drag == nil, pill.movable, pills.contains(where: { $0 === pill }),
              pills.filter(\.movable).count > 1 else { return }
        layoutSubtreeIfNeeded()
        let ghost = NSImageView(frame: pill.frame)
        ghost.image = pill.snapshot()
        ghost.imageScaling = .scaleNone
        ghost.wantsLayer = true
        ghost.layer?.zPosition = 10
        addSubview(ghost)
        pill.alphaValue = 0
        drag = Drag(pill: pill, ghost: ghost, grab: convert(at, from: nil).x - pill.frame.minX, from: pills.map(\.name))
    }

    /// `to`: the pointer, in window coordinates.
    private func moveDrag(to: NSPoint) {
        guard let d = drag else { return }
        // The picture stays inside the run of movable pills.
        let movable = pills.filter(\.movable)
        guard let lo = movable.map(\.frame.minX).min(), let hi = movable.map(\.frame.maxX).max() else { return }
        var f = d.ghost.frame
        f.origin.x = max(lo, min(hi - f.width, convert(to, from: nil).x - d.grab))
        d.ghost.frame = f
        guard let order = Self.reordered(
            pills.map { (frame: $0.frame, movable: $0.movable) },
            dragged: pills.firstIndex { $0 === d.pill } ?? 0, ghost: f) else { return }
        pills = order.map { pills[$0] }
        for (i, p) in pills.enumerated() where arrangedSubviews.firstIndex(of: p) != i {
            removeArrangedSubview(p)
            insertArrangedSubview(p, at: i)
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Self.slideDuration
            ctx.allowsImplicitAnimation = true
            layoutSubtreeIfNeeded()
        }
    }

    /// The button came up (`commit`), or the drag cannot go on.
    private func endDrag(commit: Bool) {
        guard let d = drag else { return }
        drag = nil
        let done = { [weak self] in
            d.ghost.removeFromSuperview()
            // Unless the same pill is already being dragged again.
            if self?.drag?.pill !== d.pill { d.pill.alphaValue = 1 }
        }
        if commit, d.pill.superview === self {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = Self.slideDuration
                d.ghost.animator().frame = d.pill.frame
            }, completionHandler: { MainActor.assumeIsolated(done) })
        } else {
            done()
        }
        let order = pills.map(\.name)
        if commit, order != d.from { onReorder?(order) }
    }

    /// A press on the middle of `name`'s pill, the pointer carried `dx`
    /// points sideways in small steps, and the release: the events a mouse
    /// drag delivers, given to the view the window finds under the press
    /// (control socket). False for an unknown host, or when that view is
    /// not the pill.
    func simulateDrag(of name: String, dx: CGFloat) -> Bool {
        guard let named = pill(named: name), let window else { return false }
        layoutSubtreeIfNeeded()
        let start = named.convert(NSPoint(x: named.bounds.midX, y: named.bounds.midY), to: nil)
        // The window's frame view has no superview: its `hitTest` takes
        // window coordinates.
        guard let pill = window.contentView?.superview?.hitTest(start) as? HostPill, pill === named else { return false }
        func event(_ type: NSEvent.EventType, _ x: CGFloat) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: start.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
        }
        guard let down = event(.leftMouseDown, start.x), let up = event(.leftMouseUp, start.x + dx) else { return false }
        pill.mouseDown(with: down)
        let steps = max(1, Int((abs(dx) / 3).rounded(.up)))
        for i in 1...steps {
            if let e = event(.leftMouseDragged, start.x + dx * CGFloat(i) / CGFloat(steps)) { pill.mouseDragged(with: e) }
        }
        pill.mouseUp(with: up)
        return true
    }

    /// Where a drag puts the pills: `pills` in their current order, the one
    /// at `dragged` shown by `ghost` (its picture under the pointer). The
    /// dragged pill steps over a neighbour once the picture's leading edge
    /// is past that neighbour's middle, and never over one that is not
    /// movable. Returns the new order as indices into `pills`, nil when
    /// nothing moves.
    static func reordered(_ pills: [(frame: CGRect, movable: Bool)], dragged: Int, ghost: CGRect) -> [Int]? {
        guard pills.indices.contains(dragged) else { return nil }
        var at = dragged
        while at + 1 < pills.count, pills[at + 1].movable, ghost.maxX > pills[at + 1].frame.midX { at += 1 }
        if at == dragged {
            while at > 0, pills[at - 1].movable, ghost.minX < pills[at - 1].frame.midX { at -= 1 }
        }
        guard at != dragged else { return nil }
        var order = Array(pills.indices)
        order.remove(at: dragged)
        order.insert(dragged, at: at)
        return order
    }
}

@MainActor
final class HostPill: NSView {
    static let height: CGFloat = 40
    static let mapHeight: CGFloat = 18

    private(set) var name: String
    private(set) var kind: HostStatusKind = .none
    private(set) var active = false
    private(set) var movable = true
    let minimap = WorkspaceMinimapView(frame: .zero)
    private let label = NSTextField(labelWithString: "")
    private let stack = NSStackView()
    var onSelect: (() -> Void)?
    var onSelectPane: ((String) -> Void)?

    /// A sideways drag of the pill; points in window coordinates.
    enum DragPhase {
        /// The press became a drag; where the button went down.
        case began(NSPoint)
        case moved(NSPoint)
        case ended
    }
    var onDrag: ((DragPhase) -> Void)?
    /// Where the button went down, while it is down.
    private var pressedAt: NSPoint?
    private var dragging = false

    init(name: String) {
        self.name = name
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false

        label.font = .systemFont(ofSize: 9, weight: .medium)
        label.alignment = .center
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        minimap.mapHeight = Self.mapHeight
        minimap.maxMapWidth = 140
        minimap.onSelectPane = { [weak self] id in self?.onSelectPane?(id) }
        minimap.onMapChange = { [weak self] in self?.updateMapShown() }

        // Name above map, centred; the stack sits centred in the pill so a
        // pill without a map shows its name in the middle.
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 3
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(label)
        stack.addArrangedSubview(minimap)
        addSubview(stack)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var mouseDownCanMoveWindow: Bool { false }

    func update(_ e: HostEntry, shortcut: Int?) {
        name = e.name
        kind = e.kind
        active = e.active
        movable = e.movable
        label.stringValue = e.name
        label.font = .systemFont(ofSize: 9, weight: e.active ? .semibold : .medium)
        if minimap.workspace !== e.workspace { minimap.workspace = e.workspace }
        minimap.emphasized = e.active
        let state = e.kind.stateText()
        toolTip = "\(e.name)" + (state.isEmpty ? "" : " — \(state)") + (shortcut.map { " (⌘\($0))" } ?? "")
        setAccessibilityLabel("\(e.name), \(state)")
        setAccessibilitySelected(e.active)
        updateMapShown()
        needsDisplay = true
    }

    private func updateMapShown() {
        let hide = minimap.map.isEmpty
        if minimap.isHidden != hide { minimap.isHidden = hide }
        superview?.invalidateIntrinsicContentSize()
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.75, dy: 0.75)
        let path = NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8)
        kind.color.withAlphaComponent(active ? 0.42 : 0.2).setFill()
        path.fill()
        if active {
            kind.color.withAlphaComponent(0.95).setStroke()
            path.lineWidth = 1.5
            path.stroke()
        }
    }

    /// The pill takes every press itself, the minimap's too, so that a drag
    /// can start anywhere on it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    /// The press acts at once (the host comes to the front, with the pane
    /// under the pointer focused if there is one); moving on from there
    /// drags the pill.
    override func mouseDown(with event: NSEvent) {
        pressedAt = event.locationInWindow
        dragging = false
        if !minimap.isHidden, let id = minimap.paneID(at: minimap.convert(event.locationInWindow, from: nil)), let onSelectPane {
            onSelectPane(id)
        } else {
            onSelect?()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressedAt, movable else { return }
        if !dragging {
            guard abs(event.locationInWindow.x - pressedAt.x) >= HostPillsView.dragThreshold else { return }
            dragging = true
            onDrag?(.began(pressedAt))
        }
        onDrag?(.moved(event.locationInWindow))
    }

    override func mouseUp(with event: NSEvent) {
        if dragging { onDrag?(.ended) }
        pressedAt = nil
        dragging = false
    }

    /// The pill as it is drawn now (the picture a drag carries).
    func snapshot() -> NSImage {
        let image = NSImage(size: bounds.size)
        if let rep = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: rep)
            image.addRepresentation(rep)
        }
        return image
    }

    override func accessibilityPerformPress() -> Bool {
        onSelect?()
        return true
    }
}
