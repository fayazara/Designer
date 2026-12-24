import AppKit
import SwiftUI

/// Remembers where a picture is on screen, for the zoom into the window it opens.
@MainActor
final class ZoomOrigin {
    fileprivate weak var view: NSView?

    var rect: CGRect? {
        guard let view, let window = view.window else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }
}

struct ZoomAnchor: NSViewRepresentable {
    let origin: ZoomOrigin

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        origin.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { origin.view = view }
}

/// A picture on Home grows into the window of the design it stands for, and fades into it.
@MainActor
enum HomeZoom {
    private static let duration = 0.38

    static func run(_ image: CGImage?, from start: CGRect?, into window: NSWindow) {
        guard let image, let start, let screen = window.screen, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let area = window.contentView.map { window.convertToScreen($0.convert($0.safeAreaRect, to: nil)) } ?? window.frame
        let scale = min(area.width * 0.8 / start.width, area.height * 0.8 / start.height)
        let size = CGSize(width: start.width * scale, height: start.height * scale)
        let end = CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height)

        let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.animationBehavior = .none
        let view = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
        view.wantsLayer = true
        panel.contentView = view

        let layer = CALayer()
        layer.contents = image
        layer.contentsGravity = .resizeAspectFill
        layer.masksToBounds = true
        layer.cornerCurve = .continuous
        func place(_ r: CGRect) { layer.frame = r.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        place(start)
        let from = (position: layer.position, bounds: layer.bounds)
        place(end)
        layer.cornerRadius = 8
        layer.opacity = 0
        view.layer?.addSublayer(layer)
        CATransaction.commit()
        panel.orderFront(nil)

        func animate(_ key: String, _ a: Any, _ b: Any) -> CABasicAnimation {
            let animation = CABasicAnimation(keyPath: key)
            animation.fromValue = a
            animation.toValue = b
            animation.duration = duration
            animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.32, 0.72, 0, 1)
            return animation
        }
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        // On its own clock: with the movement's easing it would be gone before the picture gets there.
        fade.duration = duration
        fade.values = [1, 1, 0]
        fade.keyTimes = [0, 0.55, 1]
        let group = CAAnimationGroup()
        group.animations = [animate("position", from.position, layer.position), animate("bounds", from.bounds, layer.bounds),
                            animate("cornerRadius", 12, 8), fade]
        group.duration = duration
        layer.add(group, forKey: "zoom")
        Task {
            try? await Task.sleep(for: .seconds(duration))
            panel.close()
        }
    }
}
