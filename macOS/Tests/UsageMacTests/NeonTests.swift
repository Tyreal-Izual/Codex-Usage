import XCTest
@testable import UsageMac

final class NeonTests: XCTestCase {
    private func agent(_ id: String, _ speed: Double, _ parent: String = "") -> NeonAgent {
        NeonAgent(id:id, parent:parent, source:"codex", name:id, model:"test", effort:"", tier:"",
                  phase:speed > 0 ? "generating" : "idle", speed:speed, score:nil)
    }

    func testVehicleFitsBetweenReadoutAndGaugeAtAllCockpitSizes() throws {
        let fraction = try VehicleArtwork.load().fraction
        for (width, height, end) in [(162.0, 68.0, 108.0), (202, 80, 124), (265, 90, 137)] {
            let area = CGSize(width: width, height: height)
            let line = CGRect(x: 0, y: 5, width: end, height: height * 0.52)
            let vehicle = NeonVehiclePlacement(area: area, readout: line)
            XCTAssertFalse(vehicle.backdrop)
            XCTAssertEqual(vehicle.center.y, line.midY)
            let radius = vehicle.side * fraction / 2
            XCTAssertGreaterThan(vehicle.center.x - radius, line.maxX)
            XCTAssertLessThan(vehicle.center.x + radius, width)
        }
    }

    func testVehicleReactsToAvailableSpaceIndependentlyOfSpeed() {
        let line = CGRect(x: 0, y: 8, width: 155, height: 42)
        func placement(_ width: CGFloat) -> NeonVehiclePlacement {
            NeonVehiclePlacement(area: CGSize(width: width, height: 80), readout: line)
        }
        let compact = placement(202)
        let noGauge = placement(308)
        XCTAssertTrue(compact.backdrop)
        XCTAssertFalse(noGauge.backdrop)
        XCTAssertGreaterThan(compact.side, noGauge.side)
        XCTAssertTrue(placement(155).backdrop)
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

    func testGroupIncludesOnlyActiveSpeedsAndMarksChildEstimate() throws {
        let root = agent("parent", 0)
        var child = agent("child", 275.49, "parent")
        child.estimated = true
        let group = try XCTUnwrap(NeonReading.groups([root, child]).first)
        XCTAssertEqual(group.speed, child.speed)
        XCTAssertTrue(group.estimated)
        XCTAssertEqual(NeonRankFormat.speed(group.speed, estimated: group.estimated), "≈275")
        XCTAssertEqual(NeonRankFormat.speed(group.speed), "275")
        XCTAssertEqual(NeonRankFormat.speed(0, estimated: true), "—")
        XCTAssertEqual(MenuSpeedBadge(speed: 140, scale: 250, showsValue: true, estimated: true).value, "≈140")
        XCTAssertEqual(MeterPalette.liveSpeed(140, estimated: false), "140")
        XCTAssertEqual(MeterPalette.liveSpeed(0, estimated: true), "0")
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

    func testSSHDisplayNamesMatchAgentIdentityAndRespectPrivacy() throws {
        let rows: [JSONValue] = ["first", "second"].map { id in
            .object(["id": .string(id), "source": .string("codex"), "host": .string("user@lab"),
                     "threadName": .string("Data audit"), "threadHint": .string(id),
                     "model": .string("model"), "phase": .string("generating")])
        }
        let data = JSONValue.object(["board": .object(["source": .string("all"), "agents": .array(rows)])])
        let visible = NeonReading.read(data, selection: "all", showProjects: true, available: true)
        XCTAssertEqual(Set(visible.rows.map(\.name)), ["Data audit · first", "Data audit · second"])
        XCTAssertTrue(visible.rows.allSatisfy { $0.subtitleHost == "lab" && $0.model == "model" })
        let hidden = NeonReading.read(data, selection: "all", showProjects: false, available: true)
        XCTAssertEqual(Set(visible.rows.map(\.id)), Set(hidden.rows.map(\.id)))
        XCTAssertTrue(hidden.rows.allSatisfy { $0.name == "lab" && $0.subtitleHost.isEmpty })
        let fallback = JSONValue.object(["host": .string("user@lab"), "threadHint": .string("abcd1")])
        XCTAssertEqual(AgentDisplayName(fallback, showProjects: true).title, "lab · abcd1")
        let local = JSONValue.object(["project": .string("Project"), "source": .string("codex")])
        XCTAssertEqual(AgentDisplayName(local, showProjects: true).title, "Project")
        XCTAssertEqual(AgentDisplayName(local, showProjects: false).title, "Codex")
    }

    func testHardwareDisplayNamesUseFullTargetAndKeepTheThreadAndMode() throws {
        let target = "alice@lab"
        let names = [target: "  LAB A ", "bob@lab": "LAB B", "desk": "STUDIO"]
        let row = JSONValue.object(["id": .string("opaque"), "source": .string("codex"),
                                    "host": .string(target), "threadName": .string("Rendering"),
                                    "effort": .string("persistent"), "tier": .string("fast")])
        let data = JSONValue.object(["board": .object(["source": .string("all"), "agents": .array([row])])])
        let reading = NeonReading.read(data, selection: "all", showProjects: true, available: true, hardwareNames: names)
        let agent = try XCTUnwrap(reading.rows.first)
        XCTAssertEqual(agent.name, "Rendering")
        XCTAssertEqual(agent.subtitleHost, "LAB A")
        XCTAssertEqual(agent.effort, "persistent")
        XCTAssertEqual(agent.tier, "fast")
        XCTAssertEqual(AgentDisplayName(row, showProjects: false, hardwareNames: names).title, "LAB A")
        XCTAssertEqual(AgentDisplayName(row, showProjects: true, hardwareNames: [target: " "]).subtitleHost, "lab")
        for (host, name) in [("bob@lab", "LAB B"), ("desk", "STUDIO"), ("unknown@lab", "lab")] {
            let unnamed = JSONValue.object(["host": .string(host)])
            XCTAssertEqual(AgentDisplayName(unnamed, showProjects: true, hardwareNames: names).title, name)
        }
    }

    func testRankingKeepsFourDigitsBeforeAbbreviating() {
        XCTAssertEqual(NeonRankFormat.number(nil), "—")
        XCTAssertEqual(NeonRankFormat.number(.infinity), "—")
        XCTAssertEqual(NeonRankFormat.number(1234), "1234")
        XCTAssertEqual(NeonRankFormat.number(9999), "9999")
        XCTAssertEqual(NeonRankFormat.number(9999.5), "10k")
        XCTAssertEqual(NeonRankFormat.speed(0), "—")
        XCTAssertEqual(NeonRankFormat.speed(0, idle: "0"), "0")
        XCTAssertEqual(NeonRankFormat.speed(0.5), "0.5")
        XCTAssertEqual(NeonRankFormat.speed(999.9), "1000")
        XCTAssertEqual(NeonRankFormat.speed(4321), "4321")
        XCTAssertEqual(NeonRankFormat.speed(12345), "12k")
        XCTAssertEqual(NeonRankFormat.speed(999500), "1M")
        XCTAssertEqual(NeonRankFormat.speed(1240000), "1.2M")
        XCTAssertEqual(NeonRankFormat.fullSpeed(12345, .en), "12345 tok/s")
    }

    @MainActor func testRemoteNamesOnlyRequestedForEnabledAgentViews() {
        let monitor = LocalMonitor(model: DashboardModel(demo: true))
        defer { monitor.stop() }
        XCTAssertNil(monitor.sshNameScope)
        monitor.neon.enabled = true
        XCTAssertEqual(monitor.sshNameScope, "board")
        monitor.showPanel(true)
        XCTAssertEqual(monitor.sshNameScope, "all")
        monitor.options.showAgents = false
        XCTAssertEqual(monitor.sshNameScope, "board")
        monitor.options.showProjects = false
        XCTAssertNil(monitor.sshNameScope)
        monitor.options.showAgents = true
        XCTAssertNil(monitor.sshNameScope)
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

    func testRankingUpgradesOldSettingsAndRetainsCustomValues() throws {
        var prior = NeonOptions()
        prior.enabled = true
        prior.size = .large
        prior.source = "claude"
        prior.positions["external"] = CGPoint(x: 123, y: 25)
        let encoded = try JSONEncoder().encode(prior)
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        fields.removeValue(forKey: "rankCount")
        fields.removeValue(forKey: "returnSeconds")
        fields.removeValue(forKey: "liveRange")
        var settings = NeonOptions.load(try JSONSerialization.data(withJSONObject: fields))
        XCTAssertEqual(settings.liveRange.rawValue, 120)
        XCTAssertEqual(settings, prior)
        XCTAssertEqual(settings.visibleRanks, 3)
        XCTAssertEqual(settings.returnSeconds, 5)
        settings.rankCount = 7
        settings.returnSeconds = 13
        settings.liveRange = .fiveMinutes
        settings.size = .small
        XCTAssertEqual(settings.visibleRanks, 3)
        var reopened = NeonOptions.load(try JSONEncoder().encode(settings))
        XCTAssertEqual(reopened, settings)
        reopened.size = .large
        XCTAssertEqual(reopened.visibleRanks, 7)
        fields["rankCount"] = 200
        fields["returnSeconds"] = -1
        fields["liveRange"] = 999
        let bounded = NeonOptions.load(try JSONSerialization.data(withJSONObject: fields))
        XCTAssertEqual(bounded.liveRange, .twoMinutes)
        XCTAssertTrue(bounded.enabled)
        XCTAssertEqual(bounded.visibleRanks, 7)
        XCTAssertEqual(bounded.returnSeconds, 1)
    }

    func testAllRankCountsLeaveSpaceForTheTrace() {
        let rows = (1...8).map { agent(String($0),Double($0)) }
        XCTAssertEqual(NeonSize.allCases.map(\.maxRanks), [3, 5, 7])
        for size in NeonSize.allCases {
            for count in 1...size.maxRanks {
                let list = NeonList(rows: rows, expanded: nil, capacity: count)
                XCTAssertEqual(list.viewportRows, count)
                let height = size.rankRowHeight(count: count)
                XCTAssertGreaterThanOrEqual(height, 25)
                XCTAssertGreaterThanOrEqual(size.bodyHeight - CGFloat(count) * height, 39)
                if count == 3 { XCTAssertEqual(height, size.rowHeight) }
            }
        }
    }

    func testRankViewportReservesTraceSpaceAndKeepsScrolledChildrenAccessible() {
        var rows = (1...10).map { agent(String($0), Double(12 - $0)) }
        rows[7].children = (1...8).map { agent("child-\($0)", 1, "8") }
        let list = NeonList(rows: rows, expanded: "8", capacity: 3)
        XCTAssertEqual(list.viewportRows, 3)
        XCTAssertTrue(list.children.isEmpty)
        XCTAssertEqual(list.overflow, rows[7].children)
        for size in NeonSize.allCases {
            XCTAssertGreaterThanOrEqual(size.bodyHeight - CGFloat(list.viewportRows) * size.rowHeight, 46)
        }
        for count in 0...10 {
            XCTAssertEqual(NeonList(rows: Array(rows.prefix(count)), expanded: nil, capacity: 3).viewportRows, min(3,count))
        }
        rows[0].children = [agent("child",1,"1")]
        let inline = NeonList(rows: Array(rows.prefix(2)), expanded: "1", capacity: 3)
        XCTAssertEqual(inline.viewportRows, 3)
        XCTAssertEqual(inline.children.count, 1)
        XCTAssertTrue(inline.overflow.isEmpty)
        XCTAssertEqual(NeonList(rows: Array(rows.prefix(3)), expanded: "1", capacity: 3).overflow.count, 1)
    }

    func testRankingReturnsFiveSecondsAfterLastInteractionOnlyWhenScrolled() {
        var idle = NeonRankReturn()
        let now = ContinuousClock.now
        idle.interacted(now: now)
        XCTAssertNil(idle.deadline(after: 5))
        idle.scrolled(offset: 34, now: now)
        XCTAssertEqual(idle.deadline(after: 5), now.advanced(by: .seconds(5)))
        XCTAssertEqual(idle.deadline(after: 1), now.advanced(by: .seconds(1)))
        XCTAssertEqual(idle.deadline(after: 60), now.advanced(by: .seconds(60)))
        idle.scrolled(offset: 68, now: now.advanced(by: .seconds(3)))
        XCTAssertEqual(idle.deadline(after: 5), now.advanced(by: .seconds(8)))
        idle.interacted(now: now.advanced(by: .seconds(6)))
        XCTAssertEqual(idle.deadline(after: 5), now.advanced(by: .seconds(11)))
        idle.scrolled(offset: 0)
        XCTAssertNil(idle.deadline(after: 5))
        idle.scrolled(offset: -12)
        XCTAssertNil(idle.deadline(after: 5))
    }

    func testLiveTraceBoundsSamplesAndClearsGaps() {
        var trace = NeonTrace()
        for i in 0...345 { trace.append(NeonReading(speed: 10, tick: Double(i))) }
        XCTAssertEqual(trace.points.count, 301)
        trace.append(NeonReading(speed: 15, tick: 345))
        XCTAssertEqual(trace.points.count, 301)
        XCTAssertEqual(trace.points.last?.y, 15)
        for range in NeonLiveRange.allCases {
            let view = NeonLiveSeries(trace: trace, range: range)
            XCTAssertEqual(view.samples.count, range.rawValue + 1)
            XCTAssertEqual(view.samples.first?.x, 345 - Double(range.rawValue))
            XCTAssertEqual(view.peak, 15)
        }
        trace.append(NeonReading(tick: 351))
        XCTAssertEqual(trace.points.count, 1)
        trace.append(NeonReading(available: false))
        XCTAssertTrue(trace.points.isEmpty)
    }

    func testOnlyPreviewsSeedTheLiveChart() throws {
        let sample = NeonReading.demo(step: 2, source: "all", scale: SpeedScale.standard)
        let live = NeonBoardHistory()
        live.update(sample, scope: nil)
        XCTAssertEqual(live.trace.points.count, 1)
        let preview = NeonBoardHistory()
        preview.update(sample, scope: nil, demo: true)
        let series = NeonLiveSeries(trace: preview.trace, range: .twoMinutes)
        XCTAssertEqual(series.samples.count, 121)
        XCTAssertLessThanOrEqual(try XCTUnwrap(series.peak), sample.peak)
        XCTAssertEqual(series.samples.last?.y, CGFloat(sample.speed))
    }

    func testLiveWindowUsesRecordedTimeAndDoesNotInventWarmupData() throws {
        var trace = NeonTrace()
        for (tick, rate) in [(10.0, 0.0), (11, 20), (14, 20)] {
            trace.append(NeonReading(speed: rate, tick: tick))
        }
        let series = NeonLiveSeries(trace: trace, range: .twoMinutes)
        XCTAssertEqual(try XCTUnwrap(series.average), 17.5, accuracy: 0.001)
        XCTAssertNil(series.nearest(0.5))
        XCTAssertEqual(series.nearest(1)?.y, 20)
        trace.append(NeonReading(speed: 5, tick: 8))
        XCTAssertEqual(trace.points.count, 1)
        XCTAssertNil(NeonLiveSeries(trace: trace, range: .minute).average)
    }

    func testLiveWindowInterpolatesLeftEdgeAndExcludesOlderPeaks() throws {
        var trace = NeonTrace()
        trace.append(NeonReading(speed: 200, tick: 0))
        for i in 1...8 { trace.append(NeonReading(speed: 40, tick: Double(i) * 4)) }
        let short = NeonLiveSeries(trace: trace, range: .halfMinute)
        XCTAssertEqual(short.samples.first, CGPoint(x: 2, y: 120))
        XCTAssertEqual(short.peak, 120)
        XCTAssertEqual(try XCTUnwrap(short.average), 40 + 80.0 / 30, accuracy: 0.001)
        XCTAssertEqual(NeonLiveSeries(trace: trace, range: .twoMinutes).peak, 200)
    }
}
