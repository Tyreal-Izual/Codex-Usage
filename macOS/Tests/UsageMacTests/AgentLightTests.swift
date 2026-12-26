import XCTest
@testable import UsageMac

final class AgentLightTests: XCTestCase {
    @MainActor
    func testAgentIndicatorDistinguishesIdleChildrenFromIdleParents() {
        for source in ["codex", "claude", "desktop"] {
            for phase in ["idle", "generating", "tools", "unknown"] {
                let running = phase == "generating" || phase == "tools"
                for child in [false, true] {
                    let indicator = AgentStatusIndicator(source: source, phase: phase, isChild: child, effects: .vivid)
                    XCTAssertEqual(indicator.state, running ? .running : (child ? .idleChild : .idleParent))
                }
            }
        }
    }

    private func read(_ selection: String, enabled: [String] = ["codex", "claude", "desktop"]) -> OrbReadout {
        let data: JSONValue = .object(["sources": .object([
            "codex": .object(["speed": .number(30), "output": .integer(90), "requests": .integer(1),
                              "generating": .integer(7), "recentAgents": .integer(8)]),
            "claude": .object(["speed": .number(20), "output": .integer(60), "requests": .integer(1),
                               "generating": .integer(1), "recentAgents": .integer(1)]),
            "desktop": .object(["speed": .number(10), "output": .integer(30), "requests": .integer(1),
                                "generating": .integer(1), "recentAgents": .integer(2)])
        ])])
        let rates = ["codex": Transfer(down: 1000, up: 300), "claude": Transfer(down: 500, up: 100),
                     "mac": Transfer(down: 90000, up: 8000)]
        return OrbReadout(data: data, enabled: enabled, selection: selection, rates: rates)
    }

    func testCombinedSpeedAndOneLightPerProduct() {
        let all = read(MeterOptions().orbSource)
        XCTAssertEqual(all.lights, [.codex, .claude])
        XCTAssertEqual(all.speed, 60)
        XCTAssertEqual(all.requests, 3)
        XCTAssertEqual(all.summary?.output, 180)
        XCTAssertEqual(all.summary?.agents, 11)
        XCTAssertEqual(all.transfer, Transfer(down: 1500, up: 400))
        XCTAssertEqual(read("all", enabled: ["codex"]).lights, [.codex])
        XCTAssertEqual(read("all", enabled: ["desktop"]).lights, [.claude])
        XCTAssertEqual(read("all", enabled: []).lights, [])
    }

    func testSourceFilterKeepsDesktopButNeverAddsClaudeTrafficTwice() {
        let claude = read("claude")
        XCTAssertEqual(claude.lights, [.claude])
        XCTAssertEqual(claude.speed, 30)
        XCTAssertEqual(claude.summary?.output, 90)
        XCTAssertEqual(claude.transfer, Transfer(down: 500, up: 100))
        let codex = read("codex")
        XCTAssertEqual(codex.lights, [.codex])
        XCTAssertEqual(codex.speed, 30)
        XCTAssertEqual(codex.requests, 1)
        XCTAssertEqual(codex.transfer, Transfer(down: 1000, up: 300))
        XCTAssertEqual(read("claude", enabled: ["codex"]).speed, 0)
    }

    func testLightWorksBeforeFirstSpeedAndThroughTheMeasuredTail() {
        func lights(generating: Int, rate: Double) -> [MeterAgent] {
            let row: JSONValue = .object(["generating": .integer(generating), "speed": .number(rate)])
            return OrbReadout(data: .object(["sources": .object(["desktop": row])]),
                              enabled: ["claude", "desktop"], selection: "all").lights
        }
        XCTAssertEqual(lights(generating: 1, rate: 0), [.claude])
        XCTAssertEqual(lights(generating: 0, rate: 19), [.claude])
        XCTAssertTrue(lights(generating: 0, rate: 0).isEmpty)
    }

    func testIndependentPulsesAndDistinctColorsInBothAppearances() {
        XCTAssertEqual(MeterAgent.codex.pulse(at: 0), 1, accuracy: 1e-8)
        XCTAssertLessThan(MeterAgent.claude.pulse(at: 0), 0.1)
        XCTAssertLessThan(MeterAgent.codex.pulse(at: 0.59), 0.1)
        XCTAssertGreaterThan(MeterAgent.claude.pulse(at: 0.59), 0.8)
        for light in [true, false] {
            XCTAssertNotEqual(MeterAgent.codex.ink(light: light), MeterAgent.claude.ink(light: light))
        }
    }
}
