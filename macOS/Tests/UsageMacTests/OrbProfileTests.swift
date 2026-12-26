import XCTest
@testable import UsageMac

final class OrbProfileTests: XCTestCase {
    func testLegacyPreferencesAndIndependentMetersRoundTrip() throws {
        let raw = Data(#"{"floating":true,"scaleVersion":3,"orbNetwork":false,"opacity":0.83,"diameter":164,"style":"ring","lastDisplay":"A","positions":{"A":[4,15]},"autoFade":false,"autoHide":false,"showProjects":false,"showCost":false}"#.utf8)
        var options = MeterOptions.load(raw)
        XCTAssertEqual(options.primary.auxiliary, .off)
        XCTAssertEqual(options.primary.style, "ring")
        XCTAssertEqual(options.primary.positions["A"], [4,15])
        XCTAssertFalse(options.showProjects || options.showCost || options.autoHide || options.autoFade)
        let id = try XCTUnwrap(options.add(copying: options.primary))
        var copy = try XCTUnwrap(options.profile(id))
        XCTAssertTrue(copy.positions.isEmpty)
        copy.style = "reactor"
        copy.theme = "animals"
        copy.diameter = 240
        copy.ignoreClicks = true
        copy.allSpaces = false
        copy.costUnit = true
        copy.auxiliary = .performance
        options.replace(copy)
        XCTAssertEqual(options.primary.diameter, 164)
        XCTAssertFalse(options.primary.ignoreClicks)
        XCTAssertEqual(MeterOptions.load(try JSONEncoder().encode(options)),options)
        XCTAssertEqual(MeterOptions.load(try options.preferences()),options)
        let legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: options.preferences()) as? [String:Any])
        XCTAssertEqual(legacy["orbNetwork"] as? Bool, false)
        XCTAssertEqual(legacy["diameter"] as? Double, 164)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(options)) as? [String:Any])
        json["additional"] = [["id":"primary"], ["id":"broken", "opacity":"x"]]
        let recovery = MeterOptions.load(try JSONSerialization.data(withJSONObject:json))
        XCTAssertFalse(recovery.showCost)
        XCTAssertEqual(recovery.primary, options.primary)
        XCTAssertTrue(recovery.additional.isEmpty)
    }

    func testSplitPreservesOriginalAndMergeKeepsTargetWithoutMultiplyingDemand() throws {
        var options = MeterOptions()
        options.showBarSpeed = false
        options.rememberPosition(CGPoint(x: 30,y: 60), on: "main")
        options.split(options.primary.id, sources: ["codex","claude","desktop"])
        XCTAssertEqual(options.visibleOrbs.map(\.orbSource), ["codex","code","desktop"])
        XCTAssertEqual(options.primary.positions["main"],[30,60])
        let id = options.additional[1].id
        var selected = try XCTUnwrap(options.profile(id))
        selected.style = "liquid"
        options.replace(selected)
        for _ in 0..<5 { XCTAssertNotNil(options.add()) }
        XCTAssertNil(options.add())
        XCTAssertEqual(options.profiles.count,8)
        options.merge(into:id)
        XCTAssertEqual(options.visibleOrbs.count,1)
        XCTAssertEqual(options.primary.id,id)
        XCTAssertEqual(options.primary.orbSource,"all")
        XCTAssertEqual(options.style,"liquid")
        options.showMeters(false)
        XCTAssertFalse(MeterDemand(options,panel:false,networkPage:false,started:true).activity)
    }

    func testInvalidSecondaryOrAppearanceDoesNotResetSiblingOrPrivacyFlags() {
        let data = Data(#"""
        {"appearance":"newAppearance","effects":"newEffects","showCost":false,"showProjects":false,
         "processTraffic":false,"diameter":180,"additional":[null,{"id":"ok","style":"pilot"}]}
        """#.utf8)
        let migrated = MeterOptions.load(data)
        XCTAssertFalse(migrated.showCost || migrated.showProjects || migrated.processTraffic)
        XCTAssertEqual(migrated.appearance, .system)
        XCTAssertEqual(migrated.effects, .off)
        XCTAssertEqual(migrated.diameter, 180)
        XCTAssertEqual(migrated.additional.map(\.id), ["ok"])
    }

    func testSplittingBeforeDesktopReportsPreservesTheWholeClaudeFamily() {
        var settings = MeterOptions()
        settings.split(settings.primary.id, sources: ["codex", "claude"])
        XCTAssertEqual(settings.visibleOrbs.map(\.orbSource), ["codex", "claude"])
        XCTAssertEqual(settings.profiles.flatMap { OrbSource.ids($0.orbSource) }, ["codex","claude","desktop"])
    }

    func testTrafficAndPerformanceSamplingAreIndependentAndStopWithLastMeter() throws {
        var settings = MeterOptions()
        settings.showBarSpeed = false
        settings.floating = true
        settings.primary.auxiliary = .performance
        func demand() -> MeterDemand { MeterDemand(settings,panel:false,networkPage:false,started:true) }
        XCTAssertEqual(settings.orbQuery.performance, ["all"])
        XCTAssertFalse(demand().interfaces || demand().processes || demand().system)
        var second = OrbProfile()
        second.auxiliary = .machine
        let id = try XCTUnwrap(settings.add(copying:second))
        XCTAssertTrue(demand().interfaces)
        XCTAssertFalse(demand().processes || demand().system)
        settings.remove(id)
        XCTAssertFalse(demand().interfaces)
        settings.primary.auxiliary = .sources
        XCTAssertTrue(demand().processes)
        settings.showNetwork = false
        XCTAssertFalse(demand().processes)
        settings.floating = false
        XCTAssertEqual(settings.orbQuery, OrbQuery())
        XCTAssertFalse(demand().activity)
    }

    func testDuplicateMetersCoalesceAndOnlyVisibleReadoutsRequestWork() throws {
        var options = MeterOptions()
        options.primary.name = "Desk"
        options.primary.orbSource = "codex"
        options.primary.costUnit = true
        let copy = try XCTUnwrap(options.add(copying: options.primary))
        _ = options.add(copying: options.primary)
        XCTAssertEqual(options.profiles.map(\.title), ["Desk", "Desk 2", "Desk 3"])
        XCTAssertEqual(options.orbQuery, OrbQuery(scopes: ["codex"], cost: ["codex"]))
        var profile = try XCTUnwrap(options.profile(copy))
        profile.orbSource = "desktop"
        profile.auxiliary = .performance
        options.replace(profile)
        options.showCost = false
        XCTAssertEqual(options.orbQuery, OrbQuery(scopes: ["codex", "desktop"], performance: ["desktop"]))
        profile.diameter = 64
        options.replace(profile)
        XCTAssertTrue(options.orbQuery.performance.isEmpty)
        profile.visible = false
        options.replace(profile)
        XCTAssertEqual(options.orbQuery.scopes, ["codex"])
    }

    func testAnUnscoredActiveAgentDoesNotInheritAnIdleScoreOrRoundCostsUp() {
        let rows: [JSONValue] = [.object(["working": .bool(true), "spend": .number(0.00195)]),
                                 .object(["restingScore": .integer(912), "unpricedRate": .bool(true)])]
        let info = OrbInformation(rows: rows, speed: 10)
        XCTAssertNil(info.score)
        XCTAssertEqual(info.rateLabel, "≥0.001")
    }

    func testHeldTrafficDoesNotExtendWakeOrWakeAnotherProvider() {
        var samples = TrafficVisibility()
        samples.update(["claude": Transfer(up: 120), "mac": Transfer(down: 10)], now: 0)
        XCTAssertTrue(samples.wakes(.sources, sources: ["desktop"]))
        XCTAssertFalse(samples.wakes(.sources, sources: ["codex"]))
        XCTAssertTrue(samples.wakes(.machine, sources: []))
        samples.update(["claude": Transfer(), "mac": Transfer(down: 10)], now: 1)
        XCTAssertEqual(samples.current["claude"]?.up, 120)
        XCTAssertFalse(samples.wakes(.sources, sources: ["desktop"]))
        XCTAssertFalse(samples.wakes(.performance, sources: ["claude"]))
    }

    func testIndependentLightsPeakAndCostReadouts() throws {
        let json = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
        {"peak":100,"orbPeaks":{"code":34,"claude":65,"desktop":31},
         "sources":{"claude":{"speed":27,"requests":2,"spend":0.002,"runningScore":900,"thinking":3},
                    "desktop":{"speed":31,"requests":1,"unpricedRate":true,"restingScore":1800,"thinking":4}}}
        """#.utf8))
        func read(_ id:String, aux:OrbAuxiliary = .sources) -> OrbReadout {
            OrbReadout(data:json,enabled:["claude","desktop"],selection:id,
                       rates:["mac": Transfer(down:7),"claude":Transfer(up:6)],auxiliary:aux)
        }
        let family = read("claude")
        XCTAssertEqual(family.speed,58)
        XCTAssertEqual(family.peak,65)
        XCTAssertEqual(family.information.rateLabel,"≥0.002")
        XCTAssertEqual(family.information.score,900)
        XCTAssertEqual(family.information.thinking,7)
        XCTAssertEqual(family.transfer.up,6)
        XCTAssertEqual(read("code").speed,27)
        XCTAssertEqual(read("desktop").information.rateLabel,"—")
        XCTAssertEqual(read("all",aux:.machine).transfer.down,7)
        XCTAssertFalse(read("code",aux:.performance).transfer.active)
        XCTAssertFalse(read("codex").available)
    }

    func testPressVersusDragAndProfileSpecificRecords() {
        let press = OrbPress(start:.zero,time:1,unit:true)
        XCTAssertTrue(press.toggles(at:CGPoint(x:3,y:0),time:1.25))
        XCTAssertFalse(press.toggles(at:CGPoint(x:5,y:0),time:1.25))
        XCTAssertFalse(press.toggles(at:.zero,time:1.7))
        let body = OrbPress(start:.zero,time:1,unit:false)
        XCTAssertFalse(body.toggles(at:.zero,time:1.25))
        var events = OrbEvents()
        func sample(_ requests: Int, _ peak: Int) -> OrbReadout {
            let data = JSONValue.object(["sources":.object(["codex":.object(["requests":.integer(requests)])]),
                                         "orbPeaks":.object(["codex":.integer(peak)])])
            return OrbReadout(data:data, enabled:["codex"],selection:"codex")
        }
        XCTAssertFalse(events.update(sample(10,80),now:100).record)
        XCTAssertTrue(events.update(sample(11,96),now:103).record)
        XCTAssertFalse(events.update(sample(12,120),now:108).record)
        XCTAssertTrue(events.update(sample(13,140),now:200).record)
    }

    @MainActor func testPlacementUsesVisibleRimAndNearbyDiscs() {
        var profile = OrbProfile()
        let screen = CGRect(x:-1440,y:22,width:1440,height:800)
        let frame = OrbController.fitted(CGPoint(x:-1500,y:14),profile:profile,screen:screen,snap:true)
        XCTAssertEqual(frame.midX - profile.diameter / 2, screen.minX+12)
        XCTAssertEqual(frame.midY - profile.diameter / 2, screen.minY+12)
        profile.showName = true
        let labeled = OrbController.fitted(frame.origin,profile:profile,screen:screen,snap:true)
        XCTAssertGreaterThanOrEqual(labeled.minY,screen.minY)
        let prior = CGRect(x:-400,y:200,width:140,height:140)
        let near = prior.offsetBy(dx:148,dy:4)
        profile.showName = false
        let attached = OrbController.arrange(center: .init(x: near.midX, y: near.midY),
                                            profile: profile, screen: screen, occupied: [prior], dragging: true)
        let rim = OrbController.footprint(attached, profile: profile)
        XCTAssertEqual(rim.minX - prior.maxX,12)
        XCTAssertEqual(rim.midY,prior.midY)
        let obstacles = [prior, attached, labeled]
        let cockpit = NeonController.fit(center: .init(x: -260, y: 270), side: 340,
                                         screen: screen, obstacles: obstacles, snap: false)
        XCTAssertFalse(obstacles.contains(where: cockpit.intersects))
    }

    @MainActor func testEightLargeMetersReserveLabelsAndStayOnOriginalDisplay() {
        let screen = CGRect(x: -1440, y: 25, width: 1440, height: 850)
        let center = CGPoint(x: -156, y: 734)
        var p = OrbProfile()
        p.showName = true
        p.diameter = 240
        var occupied: [CGRect] = []
        for _ in 0..<MeterOptions.limit {
            let frame = OrbController.arrange(center: center, profile: p, screen: screen, occupied: occupied)
            let area = OrbController.footprint(frame, profile: p)
            XCTAssertTrue(screen.contains(area))
            XCTAssertFalse(occupied.contains(where: area.intersects))
            occupied.append(area)
        }
        p.snap = false
        let drag = OrbController.arrange(center: .init(x: -722, y: 442), profile: p,
                                         screen: screen, occupied: occupied, dragging: true)
        XCTAssertEqual(drag.midX, -722)
        XCTAssertEqual(drag.midY, 442)
    }

    func testTitleAndPresentationFallbacks() {
        XCTAssertEqual(OrbLayout.candidate(speed: 153, scale: 2000, held: .sportsCar), .sportsCar)
        XCTAssertEqual(OrbLayout.candidate(speed: 141, scale: 2000, held: .sportsCar), .car)
        XCTAssertEqual(OrbLayout.candidate(speed: 0, scale: 2000, held: .sportsCar), .idle)
        for theme in OrbTitles.allCases {
            for language in [Language.zh, .en] {
                for tier in SpeedScale.Tier.allCases {
                    XCTAssertFalse(theme.label(tier,language).isEmpty)
                }
            }
        }
        XCTAssertEqual(OrbTitles.custom.label(.idle,.zh,custom:["等待"]), "等待")
        XCTAssertEqual(OrbTitles.custom.label(.walk,.zh,custom:["等待"]), "步行")
        XCTAssertFalse(OrbLayout.fitsAuxiliary(64, style:"led"))
        XCTAssertTrue(OrbLayout.fitsAuxiliary(112, style:"needle"))
    }
}
