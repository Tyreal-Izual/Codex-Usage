import XCTest
@testable import UsageMac

final class SpeedScaleTests: XCTestCase {
    func testPersonalBestStartsAtZeroAndPreservesAllRelativeTiers() {
        let peaks = SpeedPeaks()
        peaks.observe(["codex": 0])
        XCTAssertEqual(peaks["all"], 0)
        XCTAssertEqual(SpeedScale.tier(0, scale: peaks["all"]), .idle)
        peaks.observe(["codex": 104])
        XCTAssertEqual(peaks["all"], 104)
        XCTAssertEqual(SpeedScale.tier(104, scale: peaks["all"]), .rocket)
        XCTAssertEqual(MeterPalette.heat(104, scale: peaks["all"]), 1)
        peaks.observe(["codex": 200])
        peaks.observe(["codex": 100])
        peaks.observe([:])
        XCTAssertEqual(peaks["all"], 200)
        let rates = [0.0, 1, 4, 6, 8, 12, 16, 24, 34, 48, 68, 100, 140, 200]
        XCTAssertEqual(rates.map { SpeedScale.tier($0, scale: peaks["all"]) }, SpeedScale.Tier.allCases)
        XCTAssertEqual(MeterPalette.heat(100, scale: peaks["all"]), MeterPalette.heat(1000, scale: 2000))
    }

    func testSourcePeaksUseSimultaneousSamplesAndResetIndependently() {
        let peaks = SpeedPeaks()
        peaks.observe(["codex": 100, "claude": 10, "desktop": 20])
        peaks.observe(["codex": 20, "claude": 100, "desktop": 15])
        XCTAssertEqual(peaks["codex"], 100)
        XCTAssertEqual(peaks["claude"], 115)
        XCTAssertEqual(peaks["desktop"], 20)
        XCTAssertEqual(peaks["codex+desktop"], 120)
        XCTAssertEqual(peaks["all"], 135)
        peaks.reset("all")
        peaks.observe(["codex": 30])
        XCTAssertEqual(peaks["all"], 30)
        XCTAssertEqual(peaks["codex"], 100)
    }

    func testPeakRejectsInvalidRatesAndHasNoManualScaleLimits() {
        let peaks = SpeedPeaks(["codex": -.infinity, "all": .nan, "other": 90])
        peaks.observe(["claude": -1, "codex": .infinity, "desktop": 0.49])
        XCTAssertTrue(peaks.values.isEmpty)
        for rate in [0.5, 3.25, 38.5, 2451.5] {
            peaks.observe(["codex": rate])
            XCTAssertEqual(peaks["all"], rate)
            XCTAssertEqual(SpeedScale.tier(rate, scale: peaks["all"]), .rocket)
            XCTAssertEqual(MeterPalette.heat(rate, scale: peaks["all"]), 1)
        }
    }

    private let start = Date(timeIntervalSince1970: 1_770_000_000)
    private func after(_ hours: Double) -> Date { start.addingTimeInterval(hours * 3600) }

    func testFirstDropAtOneHourThenEveryHalfHour() {
        let peaks = SpeedPeaks()
        peaks.observe(["codex": 200], at: start)
        for (seconds, expected) in [(1800,200.0), (3599,200), (3600,195), (3600,195),
                                    (5399,195), (5400,190), (7199,190), (7200,185), (28800,125)] {
            peaks.observe(["codex": 60], at: start.addingTimeInterval(Double(seconds)))
            XCTAssertEqual(peaks["all"], expected, "at \(seconds) seconds")
        }
    }

    func testTouchingCurrentLimitRestartsOnlyThatMix() {
        let peaks = SpeedPeaks()
        peaks.observe(["codex": 100,"claude": 100], at: start)
        peaks.observe(["codex": 100,"claude": 40], at: after(0.75))
        peaks.advance(to: after(1))
        XCTAssertEqual(peaks["codex"], 100)
        XCTAssertEqual(peaks["claude"], 95)
        XCTAssertEqual(peaks["all"], 195)
        peaks.observe(["codex": 50,"claude": 95], at: after(1.25))
        peaks.advance(to: after(2))
        XCTAssertEqual(peaks["codex"], 95)
        XCTAssertEqual(peaks["claude"], 95)
        XCTAssertEqual(peaks["all"], 185)
        peaks.advance(to: after(2.25))
        XCTAssertEqual(peaks["claude"], 90)
    }

    func testLimitNeverFallsBelowCurrentRateAndCanClimbAgain() {
        let peaks = SpeedPeaks(["all": 200], at: start)
        peaks.observe(["codex": 198], at: after(1))
        XCTAssertEqual(peaks["all"], 198)
        peaks.advance(to: after(1.99))
        XCTAssertEqual(peaks["all"], 198)
        peaks.observe(["codex": 215.5], at: after(2))
        peaks.advance(to: after(2.99))
        XCTAssertEqual(peaks["all"], 215.5)
        peaks.advance(to: after(3))
        XCTAssertEqual(peaks["all"], 210.5)
    }

    func testMigrationRestartAndResetKeepTheOriginalSchedule() throws {
        let name = "SpeedPeaksTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(["all":200.0, "codex":109.0, "invalid":500.0], forKey: "liveSpeedPeaks.v1")
        let migrated = SpeedPeaks(defaults: defaults, at: start)
        XCTAssertEqual(migrated.values, ["all":200,"codex":109])
        let relaunched = SpeedPeaks(defaults: defaults, at: after(1.75))
        XCTAssertEqual(relaunched["all"], 190)
        relaunched.advance(to: after(2))
        XCTAssertEqual(relaunched["all"], 185)
        relaunched.reset("all")
        let reset = SpeedPeaks(defaults: defaults, at: after(2.5))
        XCTAssertEqual(reset["all"], 0)
        XCTAssertEqual(reset["codex"], 89)
        reset.observe(["codex":30], at: after(2.5))
        XCTAssertEqual(reset["all"], 30)
        XCTAssertEqual(reset["codex"], 89)
    }

    func testFixedModePausesScheduleIncludingWhileAppIsClosed() throws {
        let name = "SpeedPeaksTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let peaks = SpeedPeaks(defaults: defaults, at: start)
        peaks.observe(["codex": 150], at: start)
        peaks.setAutomatic(false, at: after(0.5))
        peaks.observe(["codex": 300], at: after(2))
        let restored = SpeedPeaks(defaults: defaults, automatic: false, at: after(20))
        XCTAssertEqual(restored["all"], 150)
        restored.setAutomatic(true, at: after(20))
        restored.advance(to: after(20.49))
        XCTAssertEqual(restored["all"], 150)
        restored.advance(to: after(20.5))
        XCTAssertEqual(restored["all"], 145)
    }

    func testV2MigrationKeepsScaleAndStartsNewScheduleOnlyOnce() throws {
        let name = "SpeedPeaksTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let old: [String: Any] = [
            "values": ["all":200.0, "codex":175.0],
            "deadlines": ["all":after(-12).timeIntervalSinceReferenceDate,
                          "codex":after(3).timeIntervalSinceReferenceDate]
        ]
        defaults.set(try JSONSerialization.data(withJSONObject: old), forKey:"liveSpeedPeaks.v2")
        let first = SpeedPeaks(defaults: defaults, at: start)
        XCTAssertEqual(first.values, ["all":200,"codex":175])
        let restart = SpeedPeaks(defaults: defaults, at: after(0.9))
        restart.advance(to: after(1))
        XCTAssertEqual(restart.values, ["all":195,"codex":170])
        restart.reset("all")
        restart.reset("codex")
        XCTAssertTrue(SpeedPeaks(defaults: defaults, at: after(2)).values.isEmpty)
    }

    func testSustainedTouchFlushAndLowRateFloor() throws {
        let name = "SpeedPeaksTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let peaks = SpeedPeaks(defaults: defaults, at: start)
        peaks.observe(["codex": 6.25], at: start)
        peaks.observe(["codex": 6.25], at: start.addingTimeInterval(30))
        peaks.flush(at: start.addingTimeInterval(31))
        let restored = SpeedPeaks(defaults: defaults, at: after(1))
        XCTAssertEqual(restored["all"], 6.25)
        restored.advance(to: after(1).addingTimeInterval(30))
        XCTAssertEqual(restored["all"], 1.25)
        restored.advance(to: after(1000))
        XCTAssertEqual(restored["all"], SpeedScale.minimum)
        XCTAssertEqual(restored["claude"], 0)
        restored.observe(["codex": 43], at: after(1001))
        XCTAssertEqual(restored["all"], 43)
    }

    func testAutomaticModeKeepsFixedPreferenceForSwitchingBack() throws {
        var options = MeterOptions.load(Data(#"{"redline":450,"scaleVersion":3}"#.utf8))
        XCTAssertTrue(options.automaticScale)
        options.automaticScale = false
        let restored = MeterOptions.load(try options.preferences())
        XCTAssertFalse(restored.automaticScale)
        XCTAssertEqual(restored.redline, 450)
    }

    func testLightningFollowsDigitChangesWithoutRequiringHighSpeed() {
        var strike = DigitLightning()
        XCTAssertNil(strike.progress(at: 0))
        strike.update(from: 42, to: 154, scale: 2000, effects: .vivid, now: 1)
        XCTAssertTrue(strike.rising)
        XCTAssertEqual(strike.progress(at: 1), 0)
        XCTAssertEqual(strike.strength, 1)
        XCTAssertNil(strike.progress(at: 1 + DigitLightning.duration))
        strike.update(from: 154, to: 42, scale: 2000, effects: .vivid, now: 2)
        XCTAssertFalse(strike.rising)
        XCTAssertNotNil(strike.progress(at: 2.2))
        strike.update(from: 42, to: 0, scale: 2000, effects: .vivid, now: 2.3)
        XCTAssertNil(strike.progress(at: 2.3))
    }

    func testLightningRejectsJitterAndThrottlesSuccessiveChanges() {
        var strike = DigitLightning()
        strike.update(from: 42, to: 43, scale: 2000, effects: .vivid, now: 1)
        strike.update(from: 43, to: 42, scale: 2000, effects: .vivid, now: 1.5)
        XCTAssertNil(strike.progress(at: 1.5))
        strike.update(from: 42, to: 48, scale: 2000, effects: .vivid, now: 2)
        XCTAssertNotNil(strike.progress(at: 2.1))
        strike.update(from: 48, to: 408, scale: 2000, effects: .vivid, now: 2.5)
        XCTAssertNil(strike.progress(at: 2.5))
        strike.update(from: 408, to: 800, scale: 2000, effects: .full, now: 3)
        XCTAssertNotNil(strike.progress(at: 3.1))
    }

    func testLightningRespectsEffectLevelAndIdleReadings() {
        for effect in [OrbEffects.soft, .off] {
            var strike = DigitLightning()
            strike.update(from: 0, to: 154, scale: 2000, effects: effect, now: 1)
            XCTAssertNil(strike.progress(at: 1.1))
        }
        var strike = DigitLightning()
        strike.update(from: 154, to: 154.1, scale: 2000, effects: .full, now: 1)
        XCTAssertNil(strike.progress(at: 1.1))
        strike.update(from: 2000, to: 2500, scale: 2000, effects: .full, now: 2)
        XCTAssertNotNil(strike.progress(at: 2.1))
    }

    func testEffectsPreviewRespectsCustomScaleAndCompletes() {
        for scale in [50.0, 600.0, SpeedScale.standard] {
            var playback = EffectPlayback()
            playback.start()
            XCTAssertEqual(playback.speed(scale: scale), 0)
            var peak = 0.0
            for tick in 1...10 {
                XCTAssertTrue(playback.playing)
                peak = max(peak, playback.speed(scale: scale))
                if playback.speed(scale: scale) == scale {
                    XCTAssertNotNil(playback.record)
                    XCTAssertEqual(playback.record, playback.completion)
                }
                playback.advance(now: Double(tick))
            }
            XCTAssertEqual(peak, scale)
            XCTAssertFalse(playback.playing)
            XCTAssertNil(playback.record)
            XCTAssertNil(playback.completion)
            XCTAssertEqual(playback.progress, 0)
        }
    }

    func testStoppingEffectsPreviewClearsAnimationAndRestartsFromIdle() {
        var playback = EffectPlayback()
        playback.start()
        playback.advance(now: 1)
        playback.advance(now: 2)
        XCTAssertNotNil(playback.completion)
        playback.stop()
        playback.advance(now: 3)
        XCTAssertFalse(playback.playing)
        XCTAssertNil(playback.completion)
        playback.start()
        XCTAssertEqual(playback.speed(scale: 2000), 0)
        playback.advance(now: 4)
        XCTAssertEqual(playback.speed(scale: 2000), 42)
    }

    func testAppearanceFollowsSystemUnlessOverridden() throws {
        let old = MeterOptions.load(Data(#"{"orbSource":"claude","floating":true}"#.utf8))
        XCTAssertEqual(old.appearance, .system)
        XCTAssertTrue(old.floating)
        XCTAssertEqual(old.orbSource, "claude")
        for light in [true, false] {
            XCTAssertEqual(OrbAppearance.system.isLight(systemIsLight: light), light)
            XCTAssertTrue(OrbAppearance.day.isLight(systemIsLight: light))
            XCTAssertFalse(OrbAppearance.night.isLight(systemIsLight: light))
        }
        for appearance in OrbAppearance.allCases {
            var options = old
            options.appearance = appearance
            XCTAssertEqual(try MeterOptions.load(JSONEncoder().encode(options)), options)
        }
    }

    func testSummaryUsesSelectedSourcesAndAllRecentAgents() {
        let data = JSONValue.object([
            "codex": .object(["output": .integer(119000), "recentAgents": .integer(3), "generating": .integer(1)]),
            "claude": .object(["output": .integer(800), "recentAgents": .integer(1)]),
            "desktop": .object(["output": .integer(300), "recentAgents": .integer(2)])
        ])
        let codex = OrbSummary(sources: ["codex"], data: data)
        XCTAssertEqual(codex.text(.zh), "今日 119k · 3 个 agent")
        XCTAssertEqual(codex.text(.en), "Today 119k · 3 agents")
        XCTAssertEqual(codex.tokens, "119k")
        let both = OrbSummary(sources: ["claude", "desktop"], data: data)
        XCTAssertEqual(both.output, 1100)
        XCTAssertEqual(both.agents, 3)
        XCTAssertEqual(OrbSummary(sources: ["claude"], data: data).text(.en), "Today 800 · 1 agent")
        XCTAssertEqual(OrbSummary(sources: [], data: data).agents, 0)
    }

    func testDialMatchesReferenceAt154() {
        let options = MeterOptions()
        XCTAssertEqual(options.redline, 2000)
        XCTAssertEqual(options.diameter, 140)
        XCTAssertEqual(options.opacity, 1)
        let heat = MeterPalette.heat(154, scale: options.redline)
        XCTAssertEqual(heat * Double(SpeedScale.segments), 7.73, accuracy: 0.03)
        XCTAssertEqual(SpeedScale.tier(154, scale: options.redline).name(.zh), "汽车")
        XCTAssertEqual(MenuSpeedBadge(speed: 154, scale: options.redline, showsValue: true).label, "Usage · 154 tok/s")
        XCTAssertEqual(TransferFormat.compact(1670), "1.67 KB/s")
        XCTAssertEqual(TransferFormat.compact(0), "0 B/s")
    }

    func testFormerDefaultsUpgradeOnlyOnceAndCustomValuesSurvive() throws {
        let old = Data(#"{"diameter":116,"redline":200,"showProjects":false}"#.utf8)
        var options = MeterOptions.load(old)
        XCTAssertEqual(options.redline, 2000)
        XCTAssertEqual(options.diameter, 140)
        XCTAssertEqual(options.opacity, 1)
        XCTAssertFalse(options.showProjects)
        options.redline = 200
        options.diameter = 116
        XCTAssertEqual(try MeterOptions.load(JSONEncoder().encode(options)), options)
        let custom = MeterOptions.load(Data(#"{"redline":600,"diameter":124}"#.utf8))
        XCTAssertEqual(custom.redline, 600)
        XCTAssertEqual(custom.diameter, 124)
    }

    func testMeterDefaultsPreserveCustomPairsAndCanBeChangedBack() throws {
        XCTAssertEqual(MeterOptions.load(nil), MeterOptions())
        let old = Data(#"{"scaleVersion":2,"diameter":148,"opacity":0.96,"showProjects":false}"#.utf8)
        var options = MeterOptions.load(old)
        XCTAssertEqual(options.diameter, 140)
        XCTAssertEqual(options.opacity, 1)
        XCTAssertFalse(options.showProjects)
        options.diameter = 148
        options.opacity = 0.96
        XCTAssertEqual(try MeterOptions.load(JSONEncoder().encode(options)), options)
        for (size, opacity) in [(148.0, 0.75), (132.0, 0.96), (140.0, 1.0)] {
            options.scaleVersion = 2
            options.diameter = size
            options.opacity = opacity
            let saved = try MeterOptions.load(JSONEncoder().encode(options))
            XCTAssertEqual(saved.diameter, size)
            XCTAssertEqual(saved.opacity, opacity)
        }
    }

    func testAllTitleBoundaries() {
        let values = [0.0, 0.5, 40, 60, 80, 120, 160, 240, 340, 480, 680, 1000, 1400, 2000]
        XCTAssertEqual(values.map { SpeedScale.tier($0, scale: 2000) }, SpeedScale.Tier.allCases)
        XCTAssertEqual(SpeedScale.tier(42, scale: 2000), .bicycle)
        XCTAssertEqual(SpeedScale.tier(154, scale: 200), .hypersonic)
        XCTAssertEqual(SpeedScale.tier(5000, scale: 2000), .rocket)
        XCTAssertEqual(MeterPalette.heat(5000, scale: 2000), 1)
    }

    func testPrecisionAndCrossingUnits() {
        XCTAssertEqual([0, 1.25, 9.98, 42, 154, 999.4, 999.7, 1280, 75000, 1700000].map(SpeedScale.format),
                       ["0", "1.3", "10", "42", "154", "999", "1.00k", "1.28k", "75.0k", "1.70M"])
    }

    func testDialContinuesFromExistingPositionAndVelocityWhenRetargeted() {
        var motion = GaugeMotion()
        motion.set(0.08, at: 0, animated: true)
        motion.set(0.9, at: 1, animated: true)
        let before = motion.sample(at: 1.12)
        XCTAssertGreaterThan(before.value, 0.08)
        XCTAssertLessThan(before.value, 0.9)
        motion.set(0.24, at: 1.12, animated: true)
        XCTAssertEqual(motion.sample(at: 1.12).value, before.value, accuracy: 1e-8)
        XCTAssertEqual(motion.sample(at: 1.12).velocity, before.velocity, accuracy: 1e-8)
        XCTAssertEqual(motion.sample(at: 2).value, 0.24)
        motion.set(0.91, at: 3, animated: false)
        XCTAssertEqual(motion.sample(at: 3).value, 0.91)
    }

    func testWheelGoesUpAndDownAndStopsOnCenter() {
        for rising in [true, false] {
            let wheel = WheelRoll(previous: "154", rising: rising, start: 1, duration: 0.3)
            let p = wheel.progress(at: 1.1, column: 0)
            XCTAssertGreaterThan(p, wheel.progress(at: 1.1, column: 2))
            let old = wheel.position(p, incoming: false)
            let new = wheel.position(p, incoming: true)
            XCTAssertEqual(old.offset < 0, rising)
            XCTAssertEqual(new.offset > 0, rising)
            XCTAssertLessThan(new.scale, 1)
            let final = wheel.position(wheel.progress(at: 1.5, column: 2), incoming: true)
            XCTAssertEqual(final.offset, 0)
            XCTAssertEqual(final.scale, 1)
            XCTAssertEqual(final.alpha, 1)
        }
    }
}
