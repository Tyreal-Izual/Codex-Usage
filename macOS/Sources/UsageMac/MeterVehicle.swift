import SwiftUI

/// A small line drawing on a 100-unit dial. The crank drives both pedals;
/// the knee is the forward intersection of the thigh and shin circles.
struct MeterVehicle: View {
    let symbol: String
    let color: Color
    let phase: Double
    let moving: Bool

    private var cycle: Double { moving ? phase * 4 * .pi : 0.85 }

    var body: some View {
        Canvas { canvas, size in
            let scale = min(size.width, size.height) / 100
            canvas.scaleBy(x: scale, y: scale)
            if moving {
                for i in 0..<5 {
                    let x = 33 - (phase * 78 + Double(i) * 10.5).truncatingRemainder(dividingBy: 13)
                    let y = 46 + 5 * Double(i)
                    line(&canvas, [.init(x: x - 7, y: y), .init(x: x, y: y)], 0.7, 0.4)
                }
            }
            switch symbol {
            case "bicycle": bicycle(&canvas)
            case "figure.walk.motion", "figure.stand": walker(&canvas)
            default:
                let y = 51 + (moving ? sin(cycle) * 0.92 : 0)
                if let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage(systemSymbolName: "bicycle", accessibilityDescription: nil) {
                    let variant = icon.withSymbolConfiguration(.init(pointSize: 30, weight: .light)) ?? icon
                    let image = canvas.resolve(Image(nsImage: variant))
                    let k = min(44 / image.size.width, 32 / image.size.height)
                    let w = k * image.size.width, h = k * image.size.height
                    let rect = CGRect(x: 50 - w/2, y: y - h/2, width: w, height: h)
                    // NSImage symbols may inherit the dark window's white tint even on a day dial.
                    canvas.drawLayer { layer in
                        layer.draw(image, in: rect)
                        layer.blendMode = .sourceIn
                        layer.fill(Path(rect), with: .color(color))
                    }
                }
            }
            if symbol != "airplane" && symbol != "bolt.fill" {
                line(&canvas, [.init(x: 25, y: 70.5), .init(x: 75, y: 70.5)], 0.7, 0.33)
            }
        }
        .shadow(color: color.opacity(moving ? 0.43 : 0), radius: 3)
        .accessibilityHidden(true)
    }

    private func line(_ c: inout GraphicsContext, _ p: [CGPoint], _ width: Double, _ opacity: Double = 1) {
        var path = Path()
        path.addLines(p)
        c.stroke(path, with: .color(color.opacity(opacity)),
                 style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }

    private func ring(_ c: inout GraphicsContext, _ p: CGPoint, _ r: Double, _ width: Double) {
        c.stroke(Path(ellipseIn: CGRect(x: p.x-r, y: p.y-r, width: 2*r, height: 2*r)),
                 with: .color(color), lineWidth: width)
    }

    private func bicycle(_ c: inout GraphicsContext) {
        let back = CGPoint(x: 32, y: 60), front = CGPoint(x: 68, y: 60)
        let crank = CGPoint(x: 47, y: 59), seat = CGPoint(x: 43, y: 43)
        let fork = CGPoint(x: 61, y: 45)
        let bob = sin(cycle * 2) * 0.55
        let hip = CGPoint(x: 43.2, y: 42 + bob)
        for hub in [back, front] {
            ring(&c, hub, 8.9, 1.35)
            ring(&c, hub, 7.2, 0.44)
            for spoke in 0..<7 {
                let a = cycle * 2 + Double(spoke) * .pi * 2 / 7
                line(&c, [hub, .init(x: hub.x + 7.2 * cos(a), y: hub.y + 7.2 * sin(a))], 0.44, 0.68)
            }
        }
        for side in [1.0, 0.0] {
            let a = cycle + side * .pi
            let foot = CGPoint(x: crank.x + 4.1*cos(a), y: crank.y + 4.1*sin(a))
            let dx = foot.x - hip.x, dy = foot.y - hip.y
            let distance = hypot(dx, dy)
            let k = sqrt(max(0, 11.6 * 11.6 - distance*distance/4)) / max(1, distance)
            let knee = CGPoint(x: hip.x + dx/2 + k*dy, y: hip.y + dy/2 - k*dx)
            let alpha = side > 0 ? 0.45 : 1.0
            line(&c, [crank, foot], 1.0, alpha)
            line(&c, [hip, knee, foot, .init(x: foot.x+2, y: foot.y)], 1.5, alpha)
            if side > 0 {
                line(&c, [back, seat, crank, back], 1, 0.76)
                line(&c, [seat, fork, crank], 1.15, 0.9)
                line(&c, [front, fork, .init(x: 60, y: 42), .init(x: 66, y: 43), .init(x: 65, y: 46)], 1.2)
                line(&c, [.init(x: 39, y: 43), .init(x: 46, y: 43)], 1.45)
            }
        }
        ring(&c, crank, 1.45, 0.9)
        let shoulder = CGPoint(x: 54, y: 34 + bob)
        line(&c, [hip, .init(x: 47, y: 37 + bob), shoulder, .init(x: 56.5, y: 32.5 + bob)], 1.6)
        ring(&c, .init(x: 58.5, y: 29.3 + bob), 3.4, 1.5)
        line(&c, [shoulder, .init(x: 58, y: 40 + bob), .init(x: 65, y: 43.4)], 1.45)
    }

    private func walker(_ c: inout GraphicsContext) {
        let stride = symbol == "figure.stand" ? 0 : sin(cycle)
        let hip = CGPoint(x: 49, y: 54 + abs(stride))
        ring(&c, .init(x: 51, y: 33), 4.0, 1.6)
        line(&c, [.init(x: 51, y: 39), .init(x: 48, y: 47), hip], 1.65)
        for side in [-1.0, 1.0] {
            let reach = stride * side
            let x = 49 + 10 * reach + 2 * side
            let y = 69 - (symbol == "figure.stand" ? 0 : max(0, cos(cycle) * side) * 4)
            line(&c, [hip, .init(x: 51 + reach*5, y: 61), .init(x: x, y: y), .init(x: x+2.6, y: y)],
                 1.65, side > 0 ? 1 : 0.55)
            line(&c, [.init(x: 50, y: 40), .init(x: 49 - 6*reach, y: 47), .init(x: 53 - 9*reach, y: 52)],
                 1.4, side > 0 ? 1 : 0.55)
        }
    }
}
