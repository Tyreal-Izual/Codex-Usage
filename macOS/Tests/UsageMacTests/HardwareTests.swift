import AppKit
import SwiftUI
import XCTest
@testable import UsageMac

final class HardwareTests: XCTestCase {
    func testHardwareRowShowsOneToThreeWholeCards() {
        for (width,count) in [(220.0,1), (495,1), (496,2), (749,2), (750,3), (1252,3)] {
            XCTAssertEqual(HardwareRow.columns(in:width),count)
            let card = HardwareRow.cardWidth(in:width)
            XCTAssertEqual(CGFloat(count) * card + CGFloat(count-1) * HardwareRow.spacing, width, accuracy:0.01)
            XCTAssertGreaterThanOrEqual(card,min(width,HardwareRow.minimumWidth))
        }
    }

    @MainActor func testDisabledHardwareLeavesNoHeaderAndFourthHostScrollsHorizontally() async throws {
        _ = NSApplication.shared
        let name = "HardwareScrollTest." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let hosts = (1...16).map { "fixture-\($0)" }
        defaults.set(hosts, forKey:"sshHosts")
        let model = DashboardModel(defaults:defaults, demo:false)
        let view = NSHostingView(rootView: VStack(spacing:14) {
            Color.clear.frame(height:10)
            HardwarePanel(model:model)
            Color.clear.frame(height:10)
        }.frame(width:856))
        let w = NSWindow(contentRect:NSRect(x:0,y:0,width:856,height:380), styleMask:.borderless,
                         backing:.buffered, defer:false)
        w.isReleasedWhenClosed = false
        w.contentView = view
        defer { w.close() }
        func scroller(_ root: NSView) -> NSScrollView? {
            if let scroll = root as? NSScrollView { return scroll }
            for child in root.subviews {
                if let scroll = scroller(child) { return scroll }
            }
            return nil
        }
        for count in [0,3,4,16,2,0] {
            model.hardwarePlatforms = Dictionary(uniqueKeysWithValues: hosts.prefix(count).map { ($0,"linux") })
            try await Task.sleep(for:.milliseconds(130))
            view.layoutSubtreeIfNeeded()
            if count == 0 { XCTAssertEqual(view.fittingSize.height, 34, accuracy:1) }
            if count <= 3 {
                XCTAssertNil(scroller(view))
            } else {
                let scroll = try XCTUnwrap(scroller(view))
                let document = try XCTUnwrap(scroll.documentView)
                let expected = CGFloat(count) * (HardwareRow.cardWidth(in:scroll.contentSize.width) + 12) - 12
                XCTAssertEqual(document.frame.width,expected,accuracy:2)
                XCTAssertGreaterThan(scroll.contentSize.height,100)
                XCTAssertLessThan(view.fittingSize.height,360)
                let before = scroll.contentView.bounds.minX
                let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:2,
                                                  wheel1:0,wheel2:-70,wheel3:0))
                document.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent:event)))
                try await Task.sleep(for:.milliseconds(140))
                XCTAssertGreaterThan(scroll.contentView.bounds.minX,before)
            }
        }
        XCTAssertEqual(model.sshHosts,hosts)
    }
    @MainActor
    func testCardOrderSurvivesReloadWithoutChangingTheSSHConfiguration() throws {
        let id = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        let hosts = ["lab-a", "pc", "lab-b"]
        defaults.set(hosts, forKey: "sshHosts")
        let model = DashboardModel(defaults: defaults, demo: false)
        model.hardwarePlatforms = ["pc": "windows", "lab-a": "linux", "lab-b": "linux"]
        model.hardwareNames = ["pc": "Personal", "lab-b": "Lab 2"]
        model.setLiveDevice(.remote("pc"), enabled: false)
        model.selectedUsageScope = .remote("pc")
        let devices = model.liveDevices
        let query = HistoryBook()
        let queryID = query.queryID(model)
        XCTAssertEqual(model.hardwareOrder, hosts)
        model.moveHardwareHost("lab-b", to: 1)
        XCTAssertEqual(model.hardwareHosts, ["lab-a", "lab-b", "pc"])
        model.moveHardwareHost("lab-a", to: 2)
        model.moveHardwareHost("lab-b", to: -1)
        model.moveHardwareHost("pc", to: 3)
        model.moveHardwareHost("unknown", to: 0)
        XCTAssertEqual(model.hardwareOrder, ["lab-b", "pc", "lab-a"])
        XCTAssertEqual(model.liveDevices, devices)
        XCTAssertEqual(model.selectedUsageScope, .remote("pc"))
        XCTAssertEqual(query.queryID(model), queryID)
        let reopened = DashboardModel(defaults: defaults, demo: false)
        XCTAssertEqual(reopened.sshHosts, hosts)
        XCTAssertEqual(reopened.hardwareHosts, model.hardwareOrder)
        XCTAssertEqual(reopened.hardwareNames, model.hardwareNames)
        XCTAssertEqual(reopened.hardwarePlatforms, model.hardwarePlatforms)
        reopened.hardwarePlatforms["pc"] = nil
        XCTAssertEqual(reopened.hardwareHosts, ["lab-b", "lab-a"])
        reopened.hardwarePlatforms["pc"] = "windows"
        XCTAssertEqual(reopened.hardwareHosts, model.hardwareOrder)
        reopened.sshHosts = ["lab-a", "lab-b", "new"]
        XCTAssertEqual(reopened.hardwareOrder, ["lab-b", "lab-a", "new"])
        XCTAssertNil(reopened.hardwareNames["pc"])
        XCTAssertNil(reopened.hardwarePlatforms["new"])
        defaults.set(["new", "gone", "new"], forKey: "sshHardwareOrder")
        XCTAssertEqual(DashboardModel(defaults: defaults, demo: false).hardwareOrder, ["new", "lab-a", "lab-b"])
    }

    func testHardwareFieldsKeepMissingAndZeroDistinct() {
        XCTAssertEqual(HardwareFormat.reading(.null, " W"), "—")
        XCTAssertEqual(HardwareFormat.reading(.integer(0), " W"), "0 W")
        XCTAssertNil(HardwareFormat.fraction(.null))
        XCTAssertNil(HardwareFormat.fraction(.integer(1), .integer(0)))
        XCTAssertEqual(HardwareFormat.fraction(.integer(0)), 0)
        XCTAssertEqual(HardwareFormat.fraction(.integer(125)), 1)
        XCTAssertEqual(HardwareFormat.fraction(.integer(12288), .integer(24576)), 0.5)
        XCTAssertEqual(HardwareFormat.memory(.integer(12288), .integer(24576), scale: 1024), "12.0/24.0 GiB")
        XCTAssertEqual(HardwareFormat.rate(.integer(1024)), "1.0 KiB/s")
    }

    @MainActor
    func testHardwareSelectionIsOptInPerHostAndDoesNotEditUsageDevices() throws {
        let id = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        defaults.set(["lab", "pc"], forKey: "sshHosts")
        let model = DashboardModel(defaults: defaults, demo: false)
        XCTAssertTrue(model.hardwareHosts.isEmpty)
        let original = model.liveDevices
        model.hardwarePlatforms["pc"] = "windows"
        model.hardwareNames["pc"] = "Desktop"
        XCTAssertEqual(model.liveDevices, original)
        model.setLiveDevice(.remote("pc"), enabled: false)
        XCTAssertEqual(model.hardwareHosts, ["pc"])
        let restored = DashboardModel(defaults: defaults, demo: false)
        XCTAssertEqual(restored.hardwarePlatforms, ["pc": "windows"])
        XCTAssertEqual(restored.hardwareNames["pc"], "Desktop")
        let demo = DashboardModel(defaults: defaults, demo: true)
        XCTAssertTrue(demo.hardwareHosts.isEmpty)
        XCTAssertTrue(demo.hardwareNames.isEmpty)
        restored.sshHosts = ["lab"]
        XCTAssertTrue(restored.hardwareNames.isEmpty)
        restored.sshHosts.append("pc")
        XCTAssertTrue(restored.hardwareHosts.isEmpty)
    }

    @MainActor
    func testHardwareBoardAdaptsWithoutTouchingReports() async throws {
        let model = DashboardModel(demo: true)
        await model.start()
        defer { model.stop() }
        let reports = model.reports
        let monitor = LocalMonitor(model: model)
        func height(_ width: CGFloat) throws -> Int {
            let renderer = ImageRenderer(content: HardwarePanel(model: model, monitor: monitor).frame(width: width))
            return try XCTUnwrap(renderer.cgImage).height
        }
        for l in Language.allCases {
            model.language = l
            let wide = try height(862)
            XCTAssertGreaterThan(wide, 180)
            XCTAssertLessThan(wide, 290)
            XCTAssertGreaterThan(try height(450), wide * 2)
        }
        XCTAssertEqual(model.reports, reports)
        XCTAssertFalse(String(decoding: try model.exportData(), as: UTF8.self).contains("Studio PC"))
    }
}
