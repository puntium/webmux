import AppKit
import XCTest
@testable import webmux

/// The host switcher's drag to reorder: where a drag puts the pills (plain
/// arithmetic), and the pills view given the events a mouse drag delivers.
@MainActor
final class HostPillsTests: XCTestCase {
    // MARK: The rule

    /// Three pills 100 wide, 6 apart: [0, 100], [106, 206], [212, 312].
    private func row(_ movable: [Bool] = [true, true, true]) -> [(frame: CGRect, movable: Bool)] {
        movable.enumerated().map { (CGRect(x: CGFloat($0.offset) * 106, y: 0, width: 100, height: 40), $0.element) }
    }

    private func ghost(_ x: CGFloat, width: CGFloat = 100) -> CGRect { CGRect(x: x, y: 0, width: width, height: 40) }

    func testAPillStepsOverANeighbourPastItsMiddle() {
        // Right: the picture's right edge passes the next pill's middle (156).
        XCTAssertNil(HostPillsView.reordered(row(), dragged: 0, ghost: ghost(50)))
        XCTAssertEqual(HostPillsView.reordered(row(), dragged: 0, ghost: ghost(57)), [1, 0, 2])
        // Further: over both.
        XCTAssertEqual(HostPillsView.reordered(row(), dragged: 0, ghost: ghost(170)), [1, 2, 0])
        // Left: the picture's left edge passes the previous pill's middle.
        XCTAssertNil(HostPillsView.reordered(row(), dragged: 2, ghost: ghost(160)))
        XCTAssertEqual(HostPillsView.reordered(row(), dragged: 2, ghost: ghost(150)), [0, 2, 1])
        XCTAssertEqual(HostPillsView.reordered(row(), dragged: 2, ghost: ghost(0)), [2, 0, 1])
        // Where it is: nothing moves.
        XCTAssertNil(HostPillsView.reordered(row(), dragged: 1, ghost: ghost(106)))
        XCTAssertNil(HostPillsView.reordered(row(), dragged: 7, ghost: ghost(0)))
    }

    /// After a step the neighbour sits in the dragged pill's old slot, and the
    /// picture that caused the step does not cause the step back.
    func testAStepDoesNotUndoItself() {
        let after: [(frame: CGRect, movable: Bool)] = [
            (CGRect(x: 0, y: 0, width: 60, height: 40), true),   // the neighbour, now first
            (CGRect(x: 66, y: 0, width: 140, height: 40), true), // the dragged pill's new slot
        ]
        // Before: dragged [0, 140], neighbour [146, 206] (middle 176); the
        // picture stepped over at maxX 177, so it is at x 37.
        XCTAssertNil(HostPillsView.reordered(after, dragged: 1, ghost: ghost(37, width: 140)))
    }

    func testNothingStepsOverAPillThatIsNotMovable() {
        XCTAssertNil(HostPillsView.reordered(row([false, true, true]), dragged: 1, ghost: ghost(0)))
        XCTAssertEqual(HostPillsView.reordered(row([false, true, true]), dragged: 2, ghost: ghost(0)), [0, 2, 1])
        XCTAssertNil(HostPillsView.reordered(row([true, true, false]), dragged: 1, ghost: ghost(300)))
    }

    // MARK: The view

    private var window: NSWindow!
    private var pills: HostPillsView!
    private var reorders: [[String]] = []
    private var selected: [String] = []

    private func entries(_ names: [String], pinned: Set<String> = []) -> [HostEntry] {
        names.map { HostEntry(name: $0, kind: .connected, active: $0 == names.first, workspace: nil, movable: !pinned.contains($0)) }
    }

    private func mount(_ names: [String], pinned: Set<String> = []) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        pills = HostPillsView()
        pills.translatesAutoresizingMaskIntoConstraints = false
        window.contentView?.addSubview(pills)
        NSLayoutConstraint.activate([
            pills.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor, constant: 20),
            pills.topAnchor.constraint(equalTo: window.contentView!.topAnchor, constant: 10),
        ])
        reorders = []
        selected = []
        pills.onReorder = { [unowned self] in self.reorders.append($0) }
        pills.onSelectHost = { [unowned self] in self.selected.append($0) }
        pills.set(entries(names, pinned: pinned))
        window.contentView?.layoutSubtreeIfNeeded()
    }

    override func tearDown() async throws {
        await MainActor.run {
            window?.close()
            window = nil
            pills = nil
        }
    }

    private var order: [String] { pills.pills.map(\.name) }
    private var arranged: [String] { pills.arrangedSubviews.compactMap { ($0 as? HostPill)?.name } }
    /// One pill's slot: its width and the gap.
    private var step: CGFloat { pills.pills[1].frame.minX - pills.pills[0].frame.minX }

    func testADragPastANeighbourReordersAndReportsOnce() {
        mount(["alpha", "beta", "gamma"])
        XCTAssertGreaterThan(step, 20)
        XCTAssertTrue(pills.simulateDrag(of: "alpha", dx: step))
        XCTAssertEqual(order, ["beta", "alpha", "gamma"])
        XCTAssertEqual(arranged, order)
        XCTAssertEqual(reorders, [["beta", "alpha", "gamma"]])
        XCTAssertEqual(selected, ["alpha"], "the press still brings the host to the front")
        XCTAssertFalse(pills.isDragging)
        // The frames follow the order.
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(pills.pills.map(\.frame.minX), pills.pills.map(\.frame.minX).sorted())

        // All the way to the left end, from the right end.
        XCTAssertTrue(pills.simulateDrag(of: "gamma", dx: -3 * step))
        XCTAssertEqual(order, ["gamma", "beta", "alpha"])
        XCTAssertEqual(reorders.last, ["gamma", "beta", "alpha"])
        XCTAssertEqual(reorders.count, 2)
    }

    func testAShortDragOrAClickReordersNothing() {
        mount(["alpha", "beta", "gamma"])
        XCTAssertTrue(pills.simulateDrag(of: "beta", dx: 2))
        XCTAssertTrue(pills.simulateDrag(of: "beta", dx: step / 4))
        XCTAssertEqual(order, ["alpha", "beta", "gamma"])
        XCTAssertEqual(reorders, [])
        XCTAssertEqual(selected, ["beta", "beta"])
        XCTAssertFalse(pills.isDragging)
        XCTAssertFalse(pills.simulateDrag(of: "nobody", dx: 50))
    }

    func testAPinnedPillStaysFirstAndIsNotDragged() {
        mount(["dev", "alpha", "beta"], pinned: ["dev"])
        XCTAssertTrue(pills.simulateDrag(of: "beta", dx: -3 * step))
        XCTAssertEqual(order, ["dev", "beta", "alpha"])
        XCTAssertTrue(pills.simulateDrag(of: "dev", dx: 3 * step))
        XCTAssertEqual(order, ["dev", "beta", "alpha"])
        XCTAssertEqual(reorders, [["dev", "beta", "alpha"]])
    }

    /// A refresh that arrives mid-drag (a status change) keeps the drag's
    /// order; one that drops the dragged host ends the drag.
    func testARefreshMidDragKeepsTheDragsOrder() throws {
        mount(["alpha", "beta", "gamma"])
        let alpha = try XCTUnwrap(pills.pill(named: "alpha"))
        let start = alpha.convert(NSPoint(x: alpha.bounds.midX, y: alpha.bounds.midY), to: nil)
        func event(_ type: NSEvent.EventType, _ dx: CGFloat) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: start.x + dx, y: start.y), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        alpha.mouseDown(with: try event(.leftMouseDown, 0))
        alpha.mouseDragged(with: try event(.leftMouseDragged, step))
        XCTAssertTrue(pills.isDragging)
        XCTAssertEqual(order, ["beta", "alpha", "gamma"])
        XCTAssertEqual(alpha.alphaValue, 0, "the picture stands in for the pill")

        pills.set(entries(["alpha", "beta", "gamma", "delta"]))
        XCTAssertEqual(order, ["beta", "alpha", "gamma", "delta"])
        XCTAssertTrue(pills.isDragging)

        pills.set(entries(["beta", "gamma", "delta"]))
        XCTAssertFalse(pills.isDragging)
        XCTAssertEqual(order, ["beta", "gamma", "delta"])
        alpha.mouseUp(with: try event(.leftMouseUp, step))
        XCTAssertEqual(reorders, [], "a drag that could not go on reports nothing")
    }
}
