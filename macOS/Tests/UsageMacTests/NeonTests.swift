import XCTest
@testable import UsageMac

final class NeonTests: XCTestCase {
    private func agent(_ id: String, _ speed: Double, _ parent: String = "") -> NeonAgent {
        NeonAgent(id:id, parent:parent, source:"codex", name:id, model:"test", effort:"", tier:"",
                  phase:speed > 0 ? "generating" : "idle", speed:speed, score:nil)
    }

    func testDefaultOffAndDemandIsIndependentOfSystemTrafficAndAPI() throws {
        XCTAssertFalse(NeonOptions.load(nil).enabled)
        XCTAssertFalse(NeonOptions.load(Data("bad data".utf8)).enabled)
        var old = MeterOptions.load(Data(#"{"showBarSpeed":false,"floating":false}"#.utf8))
        old.showSystem = true
        old.showNetwork = true
        XCTAssertFalse(MeterDemand(old,panel:false,networkPage:false,started:true).activity)
        let demand = MeterDemand(old,panel:false,networkPage:false,started:true,board:true)
        XCTAssertTrue(demand.activity)
        XCTAssertFalse(demand.system)
        XCTAssertFalse(demand.interfaces)
        XCTAssertFalse(demand.processes)
        var settings = NeonOptions()
        XCTAssertEqual(settings.size.side,340)
        settings.enabled = true
        settings.size = .large
        settings.positions["screen"] = CGPoint(x:10,y:20)
        let saved = try JSONEncoder().encode(settings)
        XCTAssertEqual(NeonOptions.load(saved),settings)
    }

    func testGroupingIncludesDescendantsAndMissingParentsWithoutDoubleCounting() {
        let rows = [agent("root",20),agent("child",30,"root"),agent("grandchild",40,"child"),
                    agent("orphan",25,"missing")]
        let grouped = NeonReading.groups(rows)
        XCTAssertEqual(grouped.count,2)
        XCTAssertEqual(grouped.first { $0.id=="root" }?.speed,90)
        XCTAssertEqual(grouped.first { $0.id=="root" }?.children.map(\.id),["grandchild","child"])
        XCTAssertEqual(grouped.reduce(0) { $0+$1.speed },115)
        let cycle = NeonReading.groups([agent("a",10,"b"),agent("b",20,"a")])
        XCTAssertEqual(cycle.reduce(0) { $0+$1.speed },30)
    }

    func testRankingNearTieRequiresSustainedLeadAndNewEntriesDoNotCelebrate() {
        var ranking = NeonRanking()
        let a = agent("a",100)
        XCTAssertEqual(ranking.update([a,agent("b",80)]).first?.id,"a")
        for _ in 0..<4 { XCTAssertEqual(ranking.update([agent("b",109),a]).first?.id,"a") }
        XCTAssertEqual(ranking.update([agent("b",120),a]).first?.id,"a")
        XCTAssertEqual(ranking.update([agent("b",120),a]).first?.id,"b")
        XCTAssertTrue(ranking.newLeader)
        XCTAssertTrue(ranking.passed.contains("b"))
        XCTAssertEqual(ranking.update([a,agent("b",120),agent("c",450)]).first?.id,"c")
        XCTAssertFalse(ranking.newLeader)
        XCTAssertEqual(ranking.update([agent("a",1000),agent("c",450)]).first?.id,"a")
        XCTAssertTrue(ranking.newLeader)
        XCTAssertEqual(ranking.update([]).count,0)
        XCTAssertFalse(ranking.newLeader)
    }

    func testBoardFilterIgnoresOtherProviderAndHidesProject() throws {
        let value = try JSONDecoder().decode(JSONValue.self,from:Data(#"""
        {"sources":{"codex":{"output":55},"claude":{"output":15},"desktop":{"output":10}},
         "board":{"source":"claude","speed":18,"peak":30,"thinking":3,"spend":0.001,
                  "agents":[{"source":"desktop","speed":18,"phase":"generating","project":"hidden","id":"x","score":981}]}}
        """#.utf8))
        let reading = NeonReading.read(value,selection:"claude",showProjects:false,available:true)
        XCTAssertEqual(reading.speed,18)
        XCTAssertEqual(reading.output,25)
        XCTAssertEqual(reading.generating,1)
        XCTAssertEqual(reading.score,981)
        XCTAssertEqual(reading.rows.first?.name,"Claude Desktop")
        XCTAssertFalse(NeonReading.read(value,selection:"codex",showProjects:true,available:true).available)
        XCTAssertFalse(NeonReading.read(value,selection:"claude",showProjects:true,available:false).available)
    }

    @MainActor func testPanelPlacementAvoidsMeterAndClampsToOtherScreen() {
        let display = CGRect(x:-1600,y:22,width:1600,height:920)
        let orb = CGRect(x:-225,y:710,width:190,height:190)
        let position = NeonController.fit(center:.init(x:0,y:980),side:340,screen:display,avoid:orb,snap:true)
        XCTAssertTrue(display.insetBy(dx:12,dy:12).contains(position))
        XCTAssertFalse(position.intersects(orb))
        let edge = NeonController.fit(center:.init(x:-1455,y:175),side:280,screen:display,avoid:nil,snap:true)
        XCTAssertEqual(edge.minX,display.minX+12)
        XCTAssertEqual(edge.minY,display.minY+12)
    }

    @MainActor func testOptionsDoNotChangeExistingMeterOrReporting() {
        let suite = "NeonTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let model = DashboardModel(defaults:defaults,demo:false)
        let monitor = LocalMonitor(model:model,defaults:defaults)
        let initial = monitor.options
        XCTAssertFalse(monitor.neon.enabled)
        monitor.neon.enabled = true
        monitor.neon.source = "claude"
        monitor.neon.appearance = .day
        let restored = LocalMonitor(model:model,defaults:defaults)
        XCTAssertEqual(restored.options,initial)
        XCTAssertEqual(restored.neon,monitor.neon)
        XCTAssertFalse(restored.uploader.enabled)
        XCTAssertFalse(restored.simulation.enabled)
    }

    func testClockCarriesSpeedAcrossSamplesAndStopsAtIdle() {
        var clock = NeonClock()
        clock.set(0.4, time: 11)
        let mid = clock.turns(11.18)
        clock.set(0.8, time: 11.18)
        XCTAssertEqual(clock.turns(11.18), mid, accuracy: 1e-9)
        XCTAssertEqual(clock.turns(11.18001) - mid, 0.2 * 0.00001, accuracy: 1e-8)
        XCTAssertEqual(clock.turns(13) - clock.turns(12), 0.8, accuracy: 1e-8)
        clock.set(0, time: 13)
        XCTAssertEqual(clock.turns(13), clock.turns(70))
    }

    func testRoundedTrackIsContinuousAtAllCornersAndAcrossTheSeam() {
        for size in NeonSize.allCases {
            let rect = CGRect(x: 18, y: 18, width: size.side, height: size.side)
            let track = NeonTrack(rect: rect)
            let step = (4 * (size.side - 2 * track.radius) + 2 * .pi * track.radius) / 1024
            var prior = track.point(-0.25)
            for i in -255...1024 {
                let point = track.point(Double(i) / 1024)
                XCTAssertTrue(rect.insetBy(dx: -0.01, dy: -0.01).contains(point))
                XCTAssertEqual(hypot(point.x - prior.x, point.y - prior.y), step, accuracy: 0.001)
                prior = point
            }
            XCTAssertEqual(prior, track.point(0))
        }
    }

    func testPerformancePrefersWorkingChildrenAndDoesNotBorrowAnIdleScore() {
        var root = agent("parent", 0)
        root.score = 1500
        var child = agent("child", 100, "parent")
        child.score = 810
        let groups = NeonReading.groups([child, root])
        XCTAssertEqual(groups.first?.score, 810)
        XCTAssertEqual(NeonReading(rows: groups).top?.scoreID, "child")
        XCTAssertEqual(NeonReading(rows: groups).score, 810)
        child.score = nil
        XCTAssertNil(NeonReading(rows: NeonReading.groups([root, child])).score)
        XCTAssertEqual(NeonReading(rows: [root]).score, 1500)
    }

    func testOneChallengerCanPassSeveralGroupsAfterTwoSamples() {
        var ranking = NeonRanking()
        let leaders = [agent("a",300), agent("b",200), agent("c",100)]
        _ = ranking.update(leaders + [agent("d",50)])
        let challenge = leaders + [agent("d",360)]
        XCTAssertEqual(ranking.update(challenge).map(\.id), ["a","b","d","c"])
        XCTAssertEqual(ranking.gains["d"], 1)
        XCTAssertEqual(ranking.update(challenge).map(\.id), ["d","a","b","c"])
        XCTAssertEqual(ranking.gains["d"], 2)
        XCTAssertTrue(ranking.newLeader)
        _ = ranking.update([agent("d",360)])
        XCTAssertTrue(ranking.gains.isEmpty)
    }

    func testExpandedListPreservesLeadersAndMakesAllChildrenAccessible() {
        var rows = (1...10).map { agent(String($0), Double(12 - $0)) }
        rows[2].children = (1...8).map { agent("child-\($0)", 1, "3") }
        for size in NeonSize.allCases {
            let list = NeonList(rows: rows, expanded: "3", capacity: size.rows)
            XCTAssertEqual(list.visible.map(\.id), rows.prefix(size.rows-1).map(\.id))
            XCTAssertTrue(list.children.isEmpty)
            XCTAssertEqual(list.overflow.count, 8)
            XCTAssertEqual((list.visible + list.omitted).map(\.speed).reduce(0,+), 65)
        }
        rows[2].children = Array(rows[2].children.prefix(2))
        let inline = NeonList(rows: Array(rows.prefix(3)), expanded: "3", capacity: 5)
        XCTAssertEqual(inline.children.count, 2)
        XCTAssertTrue(inline.overflow.isEmpty)
    }

    func testLiveTraceBoundsSamplesAndClearsGaps() {
        var trace = NeonTrace()
        for i in 0...45 { trace.append(NeonReading(speed: 10, tick: Double(i))) }
        XCTAssertEqual(trace.points.count, 31)
        trace.append(NeonReading(speed: 15, tick: 45))
        XCTAssertEqual(trace.points.count, 31)
        XCTAssertEqual(trace.points.last?.y, 15)
        trace.append(NeonReading(tick: 51))
        XCTAssertEqual(trace.points.count, 1)
        trace.append(NeonReading(available: false))
        XCTAssertTrue(trace.points.isEmpty)
    }
}
