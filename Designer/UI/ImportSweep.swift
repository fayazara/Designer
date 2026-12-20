import SwiftUI

/// Sweep reveals a new two-octave noise field on each downward pass.
/// The slow timeline builds the two patterns, the fast one only blends them.
struct ImportSweep: View {
    let paused: Bool
    @State private var start = Date()
    private static let period = 3.2

    var body: some View {
        GeometryReader { geometry in
            if paused {
                SweepGrid(size: geometry.size, pass: 0).frame(time: 1.6, phase: 0.5)
            } else {
                TimelineView(.periodic(from: start, by: Self.period)) { tick in
                    let pass = Int(max(0, tick.date.timeIntervalSince(start)) / Self.period + 0.001)
                    let grid = SweepGrid(size: geometry.size, pass: pass)
                    TimelineView(.animation(minimumInterval: 1 / 60)) { frame in
                        let time = max(0, frame.date.timeIntervalSince(start))
                        grid.frame(time: time, phase: min(1, max(0, time / Self.period - Double(pass))))
                    }
                }
            }
        }
    }
}

private struct SweepGrid {
    struct Dot {
        let x, y, seed, speed: Double
        let previous, current: SIMD2<Double>
    }
    let dots: [Dot]

    init(size: CGSize, pass: Int) {
        let columns = Int(size.width / 9), rows = Int(size.height / 9)
        var grid = [Dot]()
        func hash(_ n: Double) -> Double {
            let s = sin(n) * 43758.5453
            return s - floor(s)
        }
        for j in 0..<rows {
            for i in 0..<columns {
                let x = (size.width - Double(columns - 1) * 9) / 2 + Double(i * 9)
                let y = (size.height - Double(rows - 1) * 9) / 2 + Double(j * 9)
                let h = hash(Double(i) * 12.9898 + Double(j) * 78.233)
                func pattern(_ k: Int) -> SIMD2<Double> {
                    let u = x / size.width, v = y / size.height, z = Double(k) * 0.35
                    return SIMD2(Self.noise(u * 3, v * 1.8, z) * 0.8, Self.noise(u * 9, v * 6, z + 9) * 0.3)
                }
                grid.append(Dot(x: x, y: y, seed: h, speed: 0.6 + hash(h * 91.7) * 1.8,
                                previous: pattern(pass - 1), current: pattern(pass)))
            }
        }
        dots = grid
    }

    func frame(time: Double, phase: Double) -> some View {
        Canvas { context, size in
            guard size.height > 0 else { return }
            let t = min(phase, 1 - phase)
            let eased = phase < 0.5 ? 4 * t * t * t : 1 - 4 * t * t * t
            let position = -0.12 + 1.24 * eased
            // Increase detail during a long import without inventing a completion percentage.
            let detail = 1 - 0.65 * pow(max(0, 1 - time / 16), 1.7)
            func smooth(_ value: Double) -> Double {
                let v = max(0, min(1, value))
                return v * v * (3 - 2 * v)
            }
            func field(_ pair: SIMD2<Double>) -> Double { smooth((pair.x + pair.y * detail + 0.3) / 0.9) }
            let ink: CGFloat = context.environment.colorScheme == .dark ? 1 : 0
            context.withCGContext { cg in
                for dot in dots {
                    let dy = (dot.y / size.height - position) / 0.14
                    let band = exp(-dy * dy)
                    let behind = smooth((0.3 - dy) / 0.8)
                    let f = field(dot.previous) * (1 - behind) + field(dot.current) * behind
                    let twinkle = max(0, sin(time * dot.speed + dot.seed * 2 * .pi))
                    let rest = 0.06 + 0.05 * pow(twinkle, 4)
                    let alpha = rest + (0.04 + 0.36 * f) * detail + band * (0.2 + 0.42 * f)
                    let r = 0.85 + 0.45 * f * detail + 0.5 * band * f
                    cg.setFillColor(gray: ink, alpha: min(1, alpha))
                    cg.fillEllipse(in: CGRect(x: dot.x - r, y: dot.y - r, width: 2 * r, height: 2 * r))
                }
            }
        }
    }

    private static let permutation: [Int] = {
        var values = Array(0..<256), seed = 31
        for i in (1...255).reversed() {
            seed = seed * 16807 % 2147483647
            values.swapAt(i, seed * (i + 1) / 2147483647)
        }
        return values + values
    }()

    private static func noise(_ x: Double, _ y: Double, _ z: Double) -> Double {
        let p = permutation
        let ix = Int(floor(x)) & 255, iy = Int(floor(y)) & 255, iz = Int(floor(z)) & 255
        let a = x - floor(x), b = y - floor(y), c = z - floor(z)
        func fade(_ t: Double) -> Double { t * t * t * (t * (t * 6 - 15) + 10) }
        func mix(_ lo: Double, _ hi: Double, _ t: Double) -> Double { lo + (hi - lo) * t }
        func corner(_ i: Int, _ j: Int, _ k: Int) -> Double {
            let h = p[p[p[ix + i] + iy + j] + iz + k] & 15
            let dx = a - Double(i), dy = b - Double(j), dz = c - Double(k)
            let u = h < 8 ? dx : dy
            let v = h < 4 ? dy : (h == 12 || h == 14 ? dx : dz)
            return (h & 1 == 0 ? u : -u) + (h & 2 == 0 ? v : -v)
        }
        func slice(_ k: Int) -> Double {
            mix(mix(corner(0, 0, k), corner(1, 0, k), fade(a)),
                mix(corner(0, 1, k), corner(1, 1, k), fade(a)), fade(b))
        }
        return mix(slice(0), slice(1), fade(c))
    }
}
