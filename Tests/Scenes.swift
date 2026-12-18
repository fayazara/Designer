import AppKit
@testable import DesignerRendering

enum Scene: String, CaseIterable {
    case rosette, ribbons, clipping, compositing, image, typography, mosaic, glass, booleans

    func document() -> DesignDocument {
        var doc = DesignDocument()
        let frame = Node(kind: .frame, name: "Artboard", rect: CGRect(x: 0, y: 0, width: 256, height: 256))
        doc.insert(frame, parent: nil, pageIndex: 0)
        func add(_ n: Node, to parent: Node = frame) {
            doc.insert(n, parent: parent.id, pageIndex: 0)
        }
        let navy = RGBA(hex: "172554")!, pink = RGBA(hex: "F72585")!, teal = RGBA(hex: "13CEBC")!
        func shape(_ kind: NodeKind, _ x: Int, _ y: Int, _ w: Int, _ h: Int, _ color: RGBA) -> Node {
            var n = Node(kind: kind, name: kind.displayName, rect: CGRect(x: x, y: y, width: w, height: h))
            n.fills = [Paint(color)]
            return n
        }
        var gradient = Paint(teal)
        gradient.kind = .radial
        gradient.stops = [GradientStop(position: 0, color: teal), GradientStop(position: 0.6, color: navy),
                          GradientStop(position: 1, color: pink)]
        switch self {
        case .rosette:
            var star = shape(.star, 30, 32, 196, 180, navy)
            star.sides = 19
            star.innerRadius = 0.62
            star.rotation = 23
            star.flipX = true
            star.fills = [gradient]
            star.shadows = [Shadow(color: pink.withAlpha(0.6), x: 9, y: 10, blur: 16),
                            Shadow(color: teal.withAlpha(0.7), x: -7, y: -6, blur: 9),
                            Shadow(color: .black, x: 2, y: 4, blur: 10, isInner: true)]
            add(star)
        case .ribbons:
            var loop = shape(.path, 28, 20, 200, 150, navy)
            loop.path = VectorPath(points: [
                PathPoint(CGPoint(x: 0, y: 75), inC: CGPoint(x: 0, y: 165), outC: CGPoint(x: 0, y: -30)),
                PathPoint(CGPoint(x: 200, y: 75), inC: CGPoint(x: 200, y: 180), outC: CGPoint(x: 200, y: -15)),
                PathPoint(CGPoint(x: 100, y: 80), inC: CGPoint(x: 160, y: -10), outC: CGPoint(x: 30, y: 170))
            ], closed: true)
            gradient.kind = .linear
            gradient.angle = 37
            loop.fills = [gradient]
            loop.strokes = [Stroke(color: navy, width: 3, align: .outside)]
            add(loop)
            var arrow = shape(.arrow, 28, 150, 200, 80, navy)
            arrow.fills = []
            arrow.path = VectorPath(points: [PathPoint(CGPoint(x: 0, y: 40), outC: CGPoint(x: 80, y: -70)),
                                            PathPoint(CGPoint(x: 200, y: 40), inC: CGPoint(x: 120, y: 150))])
            arrow.strokes = [Stroke(color: pink, width: 5, align: .center, dash: 10)]
            arrow.startMarker = .circle
            arrow.endMarker = .triangle
            add(arrow)
        case .clipping:
            var clip = shape(.frame, 38, 38, 180, 180, navy)
            clip.rotation = 17
            clip.cornerRadius = 35
            clip.strokes = [Stroke(color: pink, width: 6, align: .inside)]
            add(clip)
            var nested = shape(.frame, 0, 64, 245, 120, teal)
            nested.rotation = -27
            add(nested, to: clip)
            for i in 0..<11 {
                var stripe = shape(.rectangle, i * 25, 0, 12, 256, pink)
                stripe.opacity = 0.7
                add(stripe, to: nested)
            }
        case .compositing:
            var group = shape(.group, 0, 0, 256, 256, navy)
            group.opacity = 0.65
            add(group)
            for (i, color) in [teal, pink, navy].enumerated() {
                var disc = shape(.ellipse, 24 + i * 40, 35 + i * 28, 126, 126, color)
                disc.blendMode = i == 0 ? .normal : .multiply
                add(disc, to: group)
            }
        case .image:
            var source = DesignDocument()
            let tile = shape(.frame, 0, 0, 120, 80, navy)
            source.insert(tile, parent: nil, pageIndex: 0)
            source.insert(shape(.ellipse, 24, 5, 35, 35, teal), parent: tile.id, pageIndex: 0)
            source.insert(shape(.rectangle, 60, 40, 60, 40, pink), parent: tile.id, pageIndex: 0)
            let ref = UUID()
            doc.assets[ref] = Exporter.data(ids: [tile.id], document: source, format: .png, scale: 2)
            var photo = shape(.image, 42, 42, 172, 172, .white)
            photo.imageRef = ref
            photo.fills = [Paint(RGBA(1, 1, 1, 0.22))]
            photo.rotation = -16
            photo.cornerRadius = 34
            photo.flipX = true
            photo.strokes = [Stroke(color: pink, width: 5, align: .inside)]
            add(photo)
        case .typography:
            var title = shape(.text, 18, 68, 220, 120, navy)
            title.text = "Design & type\n<Layers> 0123\nCafé • Ångström"
            title.textStyle = TextStyle(fontSize: 22, weight: 600, align: .center, lineHeight: 1.35,
                                        letterSpacing: 0.5, sizing: .fixedWidth)
            title.rotation = -9
            title.shadows = [Shadow(color: pink.withAlpha(0.5), x: 2, y: 4, blur: 4)]
            add(title)
        case .glass:
            doc.nodes[frame.id]?.fills = [Paint(navy)]
            for i in 0..<16 {
                add(shape(.rectangle, i * 16, 0, 8, 256, i.isMultiple(of: 2) ? teal : pink))
            }
            add(shape(.ellipse, 150, 150, 80, 80, .white))
            var card = shape(.rectangle, 40, 50, 150, 120, .white)
            card.fills = [Paint(RGBA(1, 1, 1, 0.18))]
            card.cornerRadius = 24
            card.rotation = 8
            card.backgroundBlur = Blur(radius: 14)
            card.strokes = [Stroke(color: RGBA(1, 1, 1, 0.5), width: 2, align: .inside)]
            add(card)
            var halo = shape(.ellipse, 170, 20, 60, 60, pink)
            halo.layerBlur = Blur(radius: 10)
            halo.opacity = 0.8
            add(halo)
            var group = shape(.group, 20, 190, 100, 50, navy)
            group.layerBlur = Blur(radius: 5)
            add(group)
            add(shape(.rectangle, 20, 190, 100, 20, .white), to: group)
            add(shape(.ellipse, 60, 205, 60, 35, teal), to: group)
        case .mosaic:
            for i in 0..<1024 {
                var tile = shape(i.isMultiple(of: 2) ? .polygon : .star, i % 32 * 8, i / 32 * 8, 8, 8, [teal, pink, navy][i % 3])
                tile.sides = 3 + i % 9
                tile.rotation = Double(i * 37 % 360)
                tile.isVisible = !i.isMultiple(of: 13)
                add(tile)
            }
        case .booleans:
            // One boolean per operation over a rounded square and a disc, plus a loose star.
            func boolean(_ op: BooleanOp, at origin: CGPoint, _ parts: [Node]) -> Node {
                var group = Node(kind: .group, name: op.title, rect: .zero)
                group.booleanOp = op
                group.fills = [Paint(op == .exclude ? pink : teal)]
                if op == .intersect { group.strokes = [Stroke(color: navy, width: 4, align: .outside)] }
                add(group)
                for var part in parts {
                    part.x += origin.x; part.y += origin.y
                    doc.insert(part, parent: group.id, pageIndex: 0)
                }
                doc.refreshGroups(from: group.id)
                return doc.nodes[group.id]!
            }
            func pair() -> [Node] {
                var square = shape(.rectangle, 0, 0, 70, 70, navy)
                square.cornerRadius = 12
                return [square, shape(.ellipse, 35, 30, 70, 70, pink)]
            }
            for (i, op) in BooleanOp.allCases.enumerated() {
                _ = boolean(op, at: CGPoint(x: 12 + i % 2 * 128, y: 12 + i / 2 * 128), pair())
            }
            var star = shape(.star, 0, 0, 60, 60, navy)
            star.sides = 5
            star.innerRadius = 0.45
            star.x = 95; star.y = 95
            add(star)
        }
        return doc
    }
}
