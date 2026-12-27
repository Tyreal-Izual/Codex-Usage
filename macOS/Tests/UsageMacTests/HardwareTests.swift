import SwiftUI
import XCTest
@testable import UsageMac

final class HardwareTests: XCTestCase {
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
