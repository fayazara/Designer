#if DEBUG
import CoreGraphics
import Foundation

/// Sample content for visual checks: `DESIGNER_DEMO=1` (or a number for N extra shapes).
enum DemoContent {
    static func make(stress: Int) -> DesignDocument {
        var doc = DesignDocument()
        let e = Editor(document: doc)
        func add(_ n: Node, parent: UUID? = nil) {
            doc.insert(n, parent: parent, pageIndex: 0)
        }

        var phone = e.makeNode(.frame, rect: CGRect(x: 0, y: 0, width: 402, height: 874))
        phone.name = "iPhone — Home"
        phone.cornerRadius = 0
        add(phone)

        var hero = e.makeNode(.rectangle, rect: CGRect(x: 20, y: 72, width: 362, height: 220))
        hero.name = "Hero Card"
        hero.cornerRadius = 28
        var g = Paint(RGBA(hex: "6E5BFF")!)
        g.kind = .linear
        g.angle = 120
        g.stops = [GradientStop(position: 0, color: RGBA(hex: "7B61FF")!), GradientStop(position: 1, color: RGBA(hex: "FF5FA2")!)]
        hero.fills = [g]
        hero.shadows = [Shadow(color: RGBA(0.36, 0.2, 1, 0.35), x: 0, y: 16, blur: 32)]
        add(hero, parent: phone.id)

        var title = e.makeNode(.text, rect: CGRect(x: 44, y: 100, width: 10, height: 10))
        title.text = "Good morning"
        title.name = "Title"
        title.textStyle = TextStyle(fontSize: 30, weight: 700)
        title.fills = [Paint(.white)]
        TextLayout.fit(&title)
        add(title, parent: phone.id)

        var sub = e.makeNode(.text, rect: CGRect(x: 44, y: 146, width: 300, height: 10))
        sub.text = "Your design system is ready.\nPress ⇧1 to zoom to fit."
        sub.name = "Subtitle"
        sub.textStyle = TextStyle(fontSize: 15, weight: 500, lineHeight: 1.4, sizing: .fixedWidth)
        sub.fills = [Paint(RGBA(1, 1, 1, 0.85))]
        TextLayout.fit(&sub)
        add(sub, parent: phone.id)

        let colors = ["FFB020", "22C55E", "0EA5E9", "F43F5E"]
        for (i, hex) in colors.enumerated() {
            var tile = e.makeNode(.rectangle, rect: CGRect(x: 20 + Double(i) * 93, y: 320, width: 80, height: 80))
            tile.name = "Tile \(i + 1)"
            tile.cornerRadius = 20
            tile.fills = [Paint(RGBA(hex: hex)!)]
            add(tile, parent: phone.id)
        }

        var star = e.makeNode(.star, rect: CGRect(x: 40, y: 440, width: 90, height: 90))
        star.fills = [Paint(RGBA(hex: "FACC15")!)]
        star.strokes = [Stroke(color: RGBA(hex: "CA8A04")!, width: 2, align: .inside)]
        add(star, parent: phone.id)

        var circle = e.makeNode(.ellipse, rect: CGRect(x: 160, y: 440, width: 90, height: 90))
        var radial = Paint(.white)
        radial.kind = .radial
        radial.stops = [GradientStop(position: 0, color: RGBA(hex: "A7F3D0")!), GradientStop(position: 1, color: RGBA(hex: "059669")!)]
        circle.fills = [radial]
        circle.shadows = [Shadow(color: RGBA(0, 0, 0, 0.2), x: 0, y: 2, blur: 6, isInner: true)]
        add(circle, parent: phone.id)

        var poly = e.makeNode(.polygon, rect: CGRect(x: 280, y: 440, width: 90, height: 84))
        poly.sides = 6
        poly.fills = [Paint(RGBA(hex: "1E293B")!)]
        poly.rotation = 12
        add(poly, parent: phone.id)

        var arrow = e.makeNode(.arrow, rect: CGRect(x: 40, y: 580, width: 320, height: 60))
        arrow.path = VectorPath(points: [PathPoint(CGPoint(x: 0, y: 60), outC: CGPoint(x: 120, y: 60)), PathPoint(CGPoint(x: 320, y: 0), inC: CGPoint(x: 200, y: 0))])
        arrow.strokes = [Stroke(color: RGBA(hex: "7B61FF")!, width: 3, align: .center)]
        add(arrow, parent: phone.id)

        var button = e.makeNode(.rectangle, rect: CGRect(x: 20, y: 770, width: 362, height: 56))
        button.name = "Button"
        button.cornerRadius = 28
        button.fills = [Paint(RGBA(hex: "111827")!)]
        add(button, parent: phone.id)
        var label = e.makeNode(.text, rect: CGRect(x: 20, y: 786, width: 362, height: 10))
        label.text = "Get Started"
        label.name = "Button Label"
        label.textStyle = TextStyle(fontSize: 17, weight: 600, align: .center, sizing: .fixedWidth)
        label.fills = [Paint(.white)]
        TextLayout.fit(&label)
        add(label, parent: phone.id)

        var board = e.makeNode(.frame, rect: CGRect(x: 480, y: 0, width: 640, height: 420))
        board.name = "Marketing"
        board.fills = [Paint(RGBA(hex: "0B0B12")!)]
        board.cornerRadius = 24
        add(board)
        var big = e.makeNode(.text, rect: CGRect(x: 520, y: 60, width: 10, height: 10))
        big.text = "Designer"
        big.textStyle = TextStyle(fontSize: 72, weight: 800, letterSpacing: -2)
        big.fills = [Paint(.white)]
        TextLayout.fit(&big)
        add(big, parent: board.id)

        if stress > 0 {
            var stressFrame = e.makeNode(.frame, rect: CGRect(x: 0, y: 1000, width: 2400, height: 2400))
            stressFrame.name = "Stress"
            add(stressFrame)
            for i in 0..<stress {
                let kind: NodeKind = [.rectangle, .ellipse, .star, .polygon][i % 4]
                var n = e.makeNode(kind, rect: CGRect(x: Double((i * 37) % 2350), y: 1000 + Double((i * 53) % 2350), width: 40, height: 40))
                n.fills = [Paint(RGBA(Double(i % 7) / 7, Double(i % 11) / 11, Double(i % 13) / 13))]
                n.rotation = Double(i % 45)
                add(n, parent: stressFrame.id)
            }
        }
        return doc
    }
}
#endif
