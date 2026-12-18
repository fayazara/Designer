// swiftc -default-isolation MainActor Designer/{Model,Render,Export}/*.swift Scripts/ShadowTests.swift -o /tmp/shadow-tests && /tmp/shadow-tests
import AppKit

@main
struct ShadowTests {
    static func main() {
        let frame = Node(kind: .frame, name: "Frame", rect: CGRect(x: 0, y: 0, width: 128, height: 128))
        var card = Node(kind: .rectangle, name: "Card", rect: CGRect(x: 40, y: 40, width: 48, height: 48))
        card.fills = [Paint(.white)]
        func check(_ dx: Double, _ dy: Double, at x: CGFloat, _ y: CGFloat) {
            card.shadows = [Shadow(color: .black, x: dx, y: dy, blur: 4)]
            var doc = DesignDocument()
            doc.insert(frame, parent: nil, pageIndex: 0)
            doc.insert(card, parent: frame.id, pageIndex: 0)
            for scale: CGFloat in [0.5, 1, 2, 4] {
                let image = Exporter.image(ids: [frame.id], document: doc, scale: scale)!
                let data = image.dataProvider!.data!
                func alpha(_ x: CGFloat, _ y: CGFloat) -> UInt8 {
                    CFDataGetBytePtr(data)[Int(y * scale) * image.bytesPerRow + Int(x * scale) * 4 + 3]
                }
                precondition(alpha(x, y) > 220 && alpha(128 - x, 128 - y) < 10,
                             "Wrong shadow at \(x), \(y) at \(scale)x")
            }
        }
        check(0, 16, at: 64, 96)
        check(0, -16, at: 64, 32)
        card.flipY = true
        check(0, 16, at: 64, 32)
        card.flipX = true
        check(16, 0, at: 32, 64)
        card.flipX = false
        card.flipY = false
        card.rotation = 90
        check(0, 16, at: 32, 64)
        card.rotation = 0
        card.shadows = [Shadow(color: .black, y: 12, blur: 4, isInner: true)]
        var doc = DesignDocument()
        doc.insert(card, parent: nil, pageIndex: 0)
        let image = Exporter.image(ids: [card.id], document: doc, scale: 1)!
        let data = image.dataProvider!.data!
        let pixels = CFDataGetBytePtr(data)!
        precondition(pixels[6 * image.bytesPerRow + 24 * 4] < 20)
        precondition(pixels[42 * image.bytesPerRow + 24 * 4] > 235)

        card.rotation = 45
        card.shadows = [Shadow(x: 16, y: 16, blur: 0)]
        precondition(card.visualOutset >= 22.62)
        print("Shadow checks passed")
    }
}
