import AppKit
import CoreGraphics
import Foundation

/// Lays a screenshot of the running app over the design it was built from and finds where they
/// part ways. Works in small cells, so antialiasing and a stray pixel don't count.
nonisolated enum DesignCompare {
    struct Region {
        /// In the design's points.
        var rect: CGRect
        var layer: UUID?
        /// Average colours of the area.
        var design: RGBA
        var actual: RGBA
    }

    struct Report {
        /// Share of the area that matches, 0…1.
        var match: Double
        var regions: [Region]
        /// Design and screenshot side by side, with the regions numbered.
        var picture: CGImage?
        var notes: [String]
    }

    private static let cell = 8

    private struct Bitmap {
        var width: Int, height: Int
        var bytes: [UInt8]

        init?(_ image: CGImage, width: Int, height: Int, drawing rect: CGRect) {
            self.width = width; self.height = height
            bytes = [UInt8](repeating: 0, count: width * height * 4)
            let ok = bytes.withUnsafeMutableBytes { raw -> Bool in
                guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                ctx.setFillColor(.white)
                ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
                ctx.interpolationQuality = .high
                ctx.draw(image, in: rect)
                return true
            }
            if !ok { return nil }
        }
    }

    static func run(_ id: UUID, in doc: DesignDocument, screenshot data: Data, scale given: Double? = nil) throws -> Report {
        guard let n = doc.nodes[id], n.width >= 1, n.height >= 1 else { throw AgentError("Nothing to compare with.") }
        guard let source = NSBitmapImageRep(data: data)?.cgImage else { throw AgentError("The screenshot isn't a picture Designer can read (use PNG or JPEG).") }
        let s = min(2, 1600 / max(n.width, n.height))
        let w = Int((n.width * s).rounded()), h = Int((n.height * s).rounded())
        guard w > cell, h > cell, let drawn = Exporter.image(ids: [id], document: doc, scale: s, background: .white),
              let bounds = Exporter.bounds([id], in: doc) else { throw AgentError("Couldn't draw the design.") }
        // The layer itself, without shadows that reach past it.
        let design = Bitmap(drawn, width: w, height: h, drawing: CGRect(x: (bounds.minX - n.x) * s, y: Double(h) - (bounds.maxY - n.y) * s, width: bounds.width * s, height: bounds.height * s))

        var notes: [String] = []
        // A screenshot is as wide as the design unless told otherwise; what is taller hangs over the bottom.
        let k = given.map { s / $0 } ?? Double(w) / Double(source.width)
        let shotSize = CGSize(width: Double(source.width) * k, height: Double(source.height) * k)
        if abs(shotSize.height - Double(h)) > Double(h) * 0.02 || abs(shotSize.width - Double(w)) > Double(w) * 0.02 {
            notes.append("The screenshot is \(Int(shotSize.width / s))×\(Int(shotSize.height / s)) pt at the design's width, the design \(Int(n.width))×\(Int(n.height)). They are lined up at the top left; only the shared area is compared.")
        }
        guard let design, let actual = Bitmap(source, width: w, height: h, drawing: CGRect(x: 0, y: Double(h) - shotSize.height, width: shotSize.width, height: shotSize.height)) else {
            throw AgentError("Not enough memory to compare.")
        }

        let across = min(w, Int(shotSize.width)) / cell, down = min(h, Int(shotSize.height)) / cell
        guard across > 0, down > 0 else { throw AgentError("The screenshot is too small.") }
        var differs = [Bool](repeating: false, count: across * down)
        for cy in 0..<down {
            for cx in 0..<across {
                var off = 0, sumA = [0, 0, 0], sumB = [0, 0, 0]
                for y in cy * cell..<(cy + 1) * cell {
                    for x in cx * cell..<(cx + 1) * cell {
                        let i = (y * w + x) * 4
                        var worst = 0
                        for c in 0..<3 {
                            let a = Int(design.bytes[i + c]), b = Int(actual.bytes[i + c])
                            sumA[c] += a; sumB[c] += b
                            worst = max(worst, abs(a - b))
                        }
                        if worst > 40 { off += 1 }
                    }
                }
                let count = cell * cell
                let average = (0..<3).map { abs(sumA[$0] - sumB[$0]) }.max()! / count
                differs[cy * across + cx] = average > 8 || off * 5 > count
            }
        }

        // Cells that touch (or nearly) are one difference.
        var seen = differs.map { !$0 }
        var boxes: [(rect: CGRect, cells: Int)] = []
        for start in differs.indices where !seen[start] {
            seen[start] = true
            var queue = [start], minX = Int.max, minY = Int.max, maxX = 0, maxY = 0, cells = 0
            while let i = queue.popLast() {
                let x = i % across, y = i / across
                minX = min(minX, x); minY = min(minY, y); maxX = max(maxX, x); maxY = max(maxY, y); cells += 1
                for dy in -2...2 { for dx in -2...2 {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, ny >= 0, nx < across, ny < down, !seen[ny * across + nx] else { continue }
                    seen[ny * across + nx] = true
                    queue.append(ny * across + nx)
                } }
            }
            let size = Double(cell) / s
            boxes.append((CGRect(x: Double(minX) * size, y: Double(minY) * size, width: Double(maxX - minX + 1) * size, height: Double(maxY - minY + 1) * size), cells))
        }
        boxes.sort { $0.cells > $1.cells }
        func average(_ b: Bitmap, _ r: CGRect) -> RGBA {
            var sum = [0.0, 0.0, 0.0], count = 0.0
            for y in stride(from: Int(r.minY * s), to: min(h, Int(r.maxY * s)), by: 2) { for x in stride(from: Int(r.minX * s), to: min(w, Int(r.maxX * s)), by: 2) {
                let i = (y * w + x) * 4
                for c in 0..<3 { sum[c] += Double(b.bytes[i + c]) }
                count += 1
            } }
            return count == 0 ? .white : RGBA(sum[0] / count / 255, sum[1] / count / 255, sum[2] / count / 255)
        }
        let regions = boxes.prefix(12).map { box in
            Region(rect: box.rect.offsetBy(dx: n.x, dy: n.y), layer: layer(at: box.rect.offsetBy(dx: n.x, dy: n.y), in: id, doc),
                   design: average(design, box.rect), actual: average(actual, box.rect))
        }
        if boxes.count > regions.count { notes.append("\(boxes.count - regions.count) smaller differences aren't listed.") }
        let wrong = differs.reduce(0) { $0 + ($1 ? 1 : 0) }
        return Report(match: 1 - Double(wrong) / Double(differs.count), regions: Array(regions),
                      picture: picture(drawn: design, actual: actual, boxes: regions.map { $0.rect.offsetBy(dx: -n.x, dy: -n.y) }, scale: s), notes: notes)
    }

    /// The layer a difference is most about: the one whose box is closest to it.
    private static func layer(at rect: CGRect, in root: UUID, _ doc: DesignDocument) -> UUID? {
        var best: (UUID, Double)?
        for id in [root] + doc.descendants(of: root) where doc.isEffectivelyVisible(id) {
            guard let b = doc.nodes[id]?.aabb else { continue }
            let both = b.intersection(rect)
            guard !both.isNull, both.width > 0, both.height > 0 else { continue }
            let shared = both.width * both.height
            let score = shared / (b.width * b.height + rect.width * rect.height - shared)
            if score >= best?.1 ?? 0 { best = (id, score) }
        }
        return best?.0
    }

    private static func picture(drawn: Bitmap, actual: Bitmap, boxes: [CGRect], scale s: Double) -> CGImage? {
        func image(_ b: Bitmap) -> CGImage? {
            guard let provider = CGDataProvider(data: Data(b.bytes) as CFData) else { return nil }
            return CGImage(width: b.width, height: b.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: b.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
        let gap = 24.0, w = Double(drawn.width), h = Double(drawn.height)
        let k = min(1, 1568 / max(w * 2 + gap, h))
        guard let a = image(drawn), let b = image(actual),
              let ctx = CGContext(data: nil, width: Int((w * 2 + gap) * k), height: Int(h * k), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 0.55, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: k, y: k)
        for (i, picture) in [a, b].enumerated() {
            let x = Double(i) * (w + gap)
            ctx.draw(picture, in: CGRect(x: x, y: 0, width: w, height: h))
            for (j, r) in boxes.enumerated() {
                let box = CGRect(x: x + r.minX * s, y: h - r.maxY * s, width: r.width * s, height: r.height * s)
                ctx.setStrokeColor(CGColor(srgbRed: 1, green: 0.15, blue: 0.3, alpha: 1))
                ctx.setLineWidth(2 / k)
                ctx.stroke(box.insetBy(dx: -2, dy: -2))
                let label = NSAttributedString(string: " \(j + 1) ", attributes: [.font: NSFont.boldSystemFont(ofSize: 13 / k), .foregroundColor: NSColor.white, .backgroundColor: NSColor(srgbRed: 1, green: 0.15, blue: 0.3, alpha: 1)])
                ctx.textPosition = CGPoint(x: box.minX, y: min(box.maxY + 4, h - 16 / k))
                CTLineDraw(CTLineCreateWithAttributedString(label), ctx)
            }
        }
        return ctx.makeImage()
    }
}
