import AppKit
import SwiftUI
import XCTest
@testable import UsageMac

/// Deliver wheel events only to an offscreen view. Moving an NSClipView
/// programmatically can succeed even when a nested table ignores the wheel.
@MainActor
final class ScrollingTests: XCTestCase {
    func testPlainSwiftUIScrollViewReceivesWheelEvents() async throws {
        try await check(ScrollView { Color.blue.frame(height: 1200) }, width: 400, height: 300, table: false)
    }

    func testPricesScrollIndependentlyOfShortSettingsPage() async throws {
        let book = PriceBook(model: DashboardModel(demo: true), defaults: .standard)
        try await check(PriceSettings(book: book), width: 704, height: 480, table: true)
    }

    func testLongDashboardTableSupportsBothAxes() async throws {
        let items = (0..<60).map {
            TabularRow(id: OccurrenceID(key: String($0), occurrence: 0),
                       cells: Array(repeating: "Example \($0)", count: 8))
        }
        let headers = (1...8).map { "Column \($0)" }
        for axis in [Axis.vertical, .horizontal] {
            try await check(ScrollView { RecordTable(headers: headers, rows: items, language: .en) },
                            width: 520, height: 400, table: true, axis: axis)
        }
    }

    func testRequestPreviewSupportsBothAxes() async throws {
        let text = Array(repeating: String(repeating: "sample", count: 35), count: 45)
        let packet = ReportPacket(route: .reports, headers: [:], body: try JSONEncoder().encode(text))
        let review = ReportReview(registration: nil, report: packet, sample: true)
        for axis in [Axis.vertical, .horizontal] {
            try await check(ReportReviewSheet(review: review, language: .zh),
                            width: 620, height: 542, table: false, axis: axis)
        }
    }

    private func check<Content: View>(_ content: Content, width: CGFloat, height: CGFloat,
                                      table: Bool, axis: Axis = .vertical) async throws {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: content.frame(width: width, height: height))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        func findScroll(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, !table || scroll.documentView is NSTableView { return scroll }
            for child in view.subviews {
                if let found = findScroll(in: child) { return found }
            }
            return nil
        }
        // SwiftUI can finish fitting table columns on a later main-loop pass.
        // Wait for the document to overflow before delivering any input.
        let vertical = axis == .vertical
        let extent: KeyPath<CGSize, CGFloat> = vertical ? \.height : \.width
        var previous: CGSize?
        let limit = ContinuousClock.now.advanced(by: .seconds(2))
        repeat {
            host.layoutSubtreeIfNeeded()
            if let scroll = findScroll(in: host), let size = scroll.documentView?.bounds.size,
               scroll.contentSize[keyPath: extent] > 0, size[keyPath: extent] > scroll.contentSize[keyPath: extent] {
                if previous == size { break }
                previous = size
            } else {
                previous = nil
            }
            try await Task.sleep(for: .milliseconds(50))
        } while ContinuousClock.now < limit
        let scroll = try XCTUnwrap(findScroll(in: host))
        let document = try XCTUnwrap(scroll.documentView)
        XCTAssertGreaterThan(document.bounds.size[keyPath: extent], scroll.contentSize[keyPath: extent])
        try await checkWheel(scroll, axis: axis)
    }
}

// Never post global input or rely on the physical mouse position.
@MainActor
func checkWheel(_ scroll: NSScrollView, axis: Axis) async throws {
    let vertical = axis == .vertical
    let window = try XCTUnwrap(scroll.window)
    let screenHeight = try XCTUnwrap(NSScreen.screens.first?.frame.maxY)
    let document = try XCTUnwrap(scroll.documentView)
    func offset() -> CGFloat {
        let bounds = scroll.contentView.bounds
        return vertical ? bounds.minY : bounds.minX
    }
    let start = offset()
    // Give each axis an independent input source and send a short gesture.
    let source = try XCTUnwrap(CGEventSource(stateID: .privateState))
    for _ in 0..<3 {
        let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: source, units: .pixel,
                                         wheelCount: vertical ? 1 : 2, wheel1: vertical ? -50 : 0,
                                         wheel2: vertical ? 0 : -50, wheel3: 0))
        let visible = document.visibleRect
        let point = document.convert(NSPoint(x: visible.midX, y: visible.midY), to: nil)
        let screen = window.convertPoint(toScreen: point)
        wheel.location = CGPoint(x: screen.x, y: screenHeight - screen.y)
        document.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
        try await Task.sleep(for: .milliseconds(40))
    }
    let end = ContinuousClock.now.advanced(by: .seconds(1))
    while offset() <= start && ContinuousClock.now < end {
        try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertGreaterThan(offset(), start, "No \(axis) scroll in \(scroll.contentSize) for \(document.bounds.size)")
}
