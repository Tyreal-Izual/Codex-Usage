import AppKit
import SwiftUI
import XCTest
@testable import UsageMac

/// Deliver wheel events only to an offscreen view. Moving an NSClipView
/// programmatically can succeed even when a nested table ignores the wheel.
@MainActor
final class ScrollingTests: XCTestCase {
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
        host.layoutSubtreeIfNeeded()
        let scroll = try XCTUnwrap(findScroll(in: host))
        let document = try XCTUnwrap(scroll.documentView)
        let vertical = axis == .vertical
        let extent: KeyPath<CGSize, CGFloat> = vertical ? \.height : \.width
        XCTAssertGreaterThan(document.bounds.size[keyPath: extent], scroll.contentSize[keyPath: extent])
        func offset() -> CGFloat {
            let bounds = scroll.contentView.bounds
            return vertical ? bounds.minY : bounds.minX
        }
        let start = offset()
        let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                         wheelCount: vertical ? 1 : 2, wheel1: vertical ? -150 : 0,
                                         wheel2: vertical ? 0 : -150, wheel3: 0))
        document.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
        for _ in 0..<30 where offset() <= start {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertGreaterThan(offset(), start, "The \(axis) wheel event did not move the document.")
    }
}
