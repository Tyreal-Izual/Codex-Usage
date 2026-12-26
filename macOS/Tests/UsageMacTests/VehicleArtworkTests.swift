import SwiftUI
import XCTest
@testable import UsageMac

final class VehicleArtworkTests: XCTestCase {
    func testEachMovingTierHasItsOwnModelAndPreview() throws {
        let art = try VehicleArtwork.load()
        let tiers = SpeedScale.Tier.allCases.dropFirst()
        XCTAssertEqual(tiers.count, 13)
        XCTAssertEqual(Set(tiers.map(\.artKey)), Set(art.models.keys))
        XCTAssertEqual(art.models.count, tiers.count)
        for scale in [50.0, 200, 600, 2000] {
            for tier in SpeedScale.Tier.allCases {
                let speed = tier.previewRate(scale: scale)
                XCTAssertEqual(SpeedScale.tier(speed, scale: scale), tier)
            }
        }
        XCTAssertEqual(SpeedScale.Tier.idle.artKey, SpeedScale.Tier.walk.artKey)
        XCTAssertLessThan(try XCTUnwrap(art.models["rocket"]?.heading), 0)
    }

    func testCarsFaceForwardWithIndependentSilhouettes() throws {
        let art = try VehicleArtwork.load()
        func bounds(_ key: String, _ part: String) throws -> CGRect {
            try XCTUnwrap(art.models[key]?.parts.first { $0.id == part }).path.boundingRect
        }
        for key in ["car", "sportsCar", "raceCar"] {
            XCTAssertGreaterThan(try bounds(key, "frontTire").midX, try bounds(key, "rearTire").midX)
            let emitters = try XCTUnwrap(art.models[key]?.emitters)
            XCTAssertFalse(emitters.isEmpty)
            XCTAssertTrue(emitters.allSatisfy { $0.dir.x < 0 })
        }
        for key in ["car", "sportsCar"] {
            XCTAssertGreaterThan(try bounds(key, "headlight").midX, try bounds(key, "taillight").midX)
        }
        XCTAssertLessThan(try bounds("sportsCar", "body").height, try bounds("car", "body").height)
        XCTAssertGreaterThan(try bounds("raceCar", "frontWing").midX, try bounds("raceCar", "rearWing").midX)
    }

    func testGroundCannotAppearToReverseAtTwentyFramesPerSecond() throws {
        let art = try VehicleArtwork.load()
        for tier in SpeedScale.Tier.allCases {
            let model = try XCTUnwrap(art.models[tier.artKey])
            let spacing: Double
            switch model.scenery {
            case .road: spacing = 12
            case .rail: spacing = 9
            case .guideway: spacing = 38
            default: continue
            }
            let velocity = VehicleMotion.speed(tier: tier, rate: 2000, scale: 2000, range: model.motion.speed)
            XCTAssertLessThan(velocity / 20, spacing / 2)
            XCTAssertEqual(velocity > 0, tier != .idle)
        }
    }

    func testDistanceRemainsContinuousAcrossSpeedChangesAndStopsAtRest() {
        var motion = VehicleMotion()
        motion.setSpeed(50, at: 10, rest: 3)
        XCTAssertEqual(motion.distance(at: 11), 53)
        motion.setSpeed(75, at: 11, rest: 3)
        XCTAssertEqual(motion.distance(at: 11), 53)
        XCTAssertEqual(motion.distance(at: 12), 128)
        motion.setSpeed(0, at: 12, rest: 3)
        XCTAssertEqual(motion.distance(at: 30), 3)
    }

    func testKneeBendsForwardAndFollowsThePedal() throws {
        let knee = VehicleMotion.knee(hip: .zero, foot: CGPoint(x: 0, y: 8), thigh: 5, shin: 5)
        XCTAssertEqual(knee, CGPoint(x: 3, y: 4))
        let art = try VehicleArtwork.load()
        for key in ["bicycle", "ebike"] {
            guard case .pedal(let rig) = art.models[key]?.rig else { return XCTFail("Missing pedal rig") }
            for step in 0..<24 {
                let angle = Double(step) * .pi / 12
                let hip = CGPoint(x: rig.hip.x, y: rig.hip.y + cos(2 * angle) * rig.bob)
                let foot = CGPoint(x: rig.crank.pivot.x - rig.crank.length * sin(angle),
                                   y: rig.crank.pivot.y + rig.crank.length * cos(angle))
                let joint = VehicleMotion.knee(hip: hip, foot: foot, thigh: rig.thigh, shin: rig.shin)
                XCTAssertEqual(hypot(joint.x - hip.x, joint.y - hip.y), rig.thigh, accuracy: 0.001)
                XCTAssertEqual(hypot(joint.x - foot.x, joint.y - foot.y), rig.shin, accuracy: 0.001)
            }
        }
    }

    func testMalformedArtworkFailsToLoad() {
        for data in ["", "M 0 1 C 3 4", "M 1 2 L 3 nan", "M 0 0 Q 1 1 2 2"] {
            XCTAssertThrowsError(try VehicleArtwork.path(data))
        }
    }
}
