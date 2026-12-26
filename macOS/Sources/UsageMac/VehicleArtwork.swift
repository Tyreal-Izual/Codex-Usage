import SwiftUI

// Static vector art from Agent Speed. See macOS/ThirdParty/AgentSpeed.txt.
// Decode once and compile the paths before entering the animation loop.
struct VehicleArtwork {
    enum ArtError: Error { case malformed, missing, incomplete }

    struct Style: Decodable {
        let weight, opacity, glow: Double
        let sprung: Bool
        let color, fill: String?
        let fillOpacity: Double?
    }

    struct Spin: Decodable {
        let pivot: CGPoint
        let radius, symmetry: Double
    }

    struct Nozzle: Decodable {
        let at, dir: CGPoint
    }

    struct Part: Decodable {
        let id, role: String
        let path: Path
        let spin: Spin?
        let nozzle: Nozzle?
        let sprung: Bool?

        private enum Keys: CodingKey { case id, role, d, circle, spin, nozzle, sprung }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            id = try c.decode(String.self, forKey: .id)
            role = try c.decode(String.self, forKey: .role)
            spin = try c.decodeIfPresent(Spin.self, forKey: .spin)
            nozzle = try c.decodeIfPresent(Nozzle.self, forKey: .nozzle)
            sprung = try c.decodeIfPresent(Bool.self, forKey: .sprung)
            if let circle = try c.decodeIfPresent([Double].self, forKey: .circle) {
                guard circle.count == 3, circle[2] > 0 else { throw ArtError.malformed }
                let r = circle[2]
                path = Path(ellipseIn: CGRect(x: circle[0]-r, y: circle[1]-r, width: 2*r, height: 2*r))
            } else {
                path = try VehicleArtwork.path(c.decode(String.self, forKey: .d))
            }
        }
    }

    struct Motion: Decodable {
        let speed: [Double]
        let rest: Double
        let bob, hover, float: Double?
    }

    struct Walk: Decodable {
        let hip, torso: CGPoint
        let head: [Double]
        let thigh, shin, foot, upperArm, forearm, cycle, stance, lift, bob, armSwing, elbow: Double
    }

    struct Rider: Decodable {
        struct Crank: Decodable {
            let pivot: CGPoint
            let length, radius: Double
        }
        let hip: CGPoint
        let crank: Crank
        let thigh, shin, pedal, bob: Double
    }

    enum Rig: Decodable {
        case walk(Walk), pedal(Rider)

        private enum Keys: CodingKey { case type }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            switch try c.decode(String.self, forKey: .type) {
            case "walk": self = .walk(try Walk(from: decoder))
            case "pedal": self = .pedal(try Rider(from: decoder))
            default: throw ArtError.malformed
            }
        }
    }

    struct Emitter: Decodable {
        let type: String
        let at, dir: CGPoint
        let lanes: [Double]?
        let length: Double?
        let weak: Bool?
    }

    enum Scenery: String, Decodable { case road, rail, guideway, sky, stratosphere, space }

    struct Model: Decodable {
        let key: String
        let scenery: Scenery
        let groundY, heading: Double?
        let motion: Motion
        let parts: [Part]
        let emitters: [Emitter]
        let rig: Rig?
    }

    private struct Document: Decodable {
        struct Canvas: Decodable { let orbFraction: Double }
        struct Background: Decodable {
            struct Sky: Decodable { let clouds: [String] }
            let sky: Sky
        }
        let version: Int
        let canvas: Canvas
        let roles: [String: Style]
        let vehicles: [Model]
        let scenery: Background
    }

    let models: [String: Model]
    let styles: [String: Style]
    let clouds: [Path]
    let fraction: Double
    static let shared = try? load()

    static func load() throws -> Self {
        var url = Bundle.main.url(forResource: "vehicles", withExtension: "json")
        #if !USAGE_PACKAGED_RELEASE
        if url == nil {
            url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Resources/vehicles.json")
        }
        #endif
        guard let url else { throw ArtError.missing }
        return try Self(data: Data(contentsOf: url))
    }

    init(data: Data) throws {
        let doc = try JSONDecoder().decode(Document.self, from: data)
        var loaded = [String: Model]()
        for model in doc.vehicles {
            guard loaded[model.key] == nil, model.motion.speed.count == 2,
                  model.parts.allSatisfy({ doc.roles[$0.role] != nil && ($0.spin?.radius ?? 1) > 0 }),
                  !model.parts.isEmpty || model.rig != nil else { throw ArtError.malformed }
            if case .walk(let rig) = model.rig, rig.head.count != 3 { throw ArtError.malformed }
            loaded[model.key] = model
        }
        guard doc.version == 1, SpeedScale.Tier.allCases.allSatisfy({ loaded[$0.artKey] != nil }) else {
            throw ArtError.incomplete
        }
        models = loaded
        styles = doc.roles
        clouds = try doc.scenery.sky.clouds.map(Self.path)
        fraction = doc.canvas.orbFraction
    }

    // The pinned asset uses only absolute moves, lines, cubic Béziers and closes.
    static func path(_ data: String) throws -> Path {
        var tokens = data.split(whereSeparator: \.isWhitespace).makeIterator()
        func number() throws -> CGFloat {
            guard let word = tokens.next(), let value = Double(word), value.isFinite else { throw ArtError.malformed }
            return value
        }
        func point() throws -> CGPoint { try CGPoint(x: number(), y: number()) }
        var path = Path()
        while let command = tokens.next() {
            switch command {
            case "M": path.move(to: try point())
            case "L": path.addLine(to: try point())
            case "C":
                let c1 = try point(), c2 = try point()
                path.addCurve(to: try point(), control1: c1, control2: c2)
            case "Z": path.closeSubpath()
            default: throw ArtError.malformed
            }
        }
        guard !path.isEmpty else { throw ArtError.malformed }
        return path
    }
}
