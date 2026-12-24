import AppKit
import SwiftUI

/// Everything about agents in this file, in one place over the canvas: who is working, and the
/// draft waiting for the user. It changes shape with what there is to say.
struct AgentPill: View {
    let editor: Editor
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let workers = editor.presence.workers, drafts = editor.readyDrafts
        ZStack {
            if !workers.isEmpty || !drafts.isEmpty, !editor.chrome.isUIHidden {
                HStack(spacing: DS.md) {
                    Button { workers.isEmpty ? (editor.reviewingDraft = drafts.first) : editor.showAgentWork() } label: {
                        HStack(spacing: DS.md) {
                            HStack(spacing: 4) {
                                ForEach(Self.logos(workers.isEmpty ? drafts.prefix(1).map(\.agentName) : workers.map(\.name)), id: \.self) { AgentLogo(agent: $0) }
                            }
                            if !workers.isEmpty {
                                ShineText(text: Self.text(workers), isShining: !reduceMotion).fixedSize()
                                    .accessibilityLabel(Self.text(workers))
                                    .transition(.opacity)
                            } else if let draft = drafts.first {
                                HStack(spacing: DS.sm) {
                                    Text(draft.name).fontWeight(.medium)
                                    Text(drafts.count > 1 ? "and \(drafts.count - 1) more" : "from \(draft.agentName)").foregroundStyle(DS.secondary).layoutPriority(-1)
                                }
                                .font(.system(size: 12.5)).lineLimit(1)
                                .transition(.opacity)
                            }
                        }
                        .frame(height: 28)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help(workers.isEmpty ? "Review the draft" : "Show the latest change")
                    if let draft = drafts.first {
                        review(draft, named: !workers.isEmpty, count: drafts.count).transition(.opacity)
                    }
                }
                .padding(.leading, 14).padding(.trailing, drafts.isEmpty ? 16 : 5).padding(.vertical, 5)
                .glassEffect(.regular, in: .capsule)
                .frame(maxWidth: 480)
                .padding(.top, DS.lg)
                .transition(.modifier(active: Veil(amount: 1, still: reduceMotion), identity: Veil(amount: 0, still: reduceMotion)))
            }
        }
        .animation(.smooth(duration: 0.45), value: workers)
        .animation(.smooth(duration: 0.45), value: drafts.map(\.id))
    }

    private func review(_ draft: AgentDraft, named: Bool, count: Int) -> some View {
        Button { editor.reviewingDraft = draft } label: {
            Text(!named ? "Review" : count > 1 ? "Review \(count) drafts" : "Review draft").font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(scheme == .dark ? Color.white : .accentColor)
                .padding(.horizontal, 14).frame(height: 28)
                // The same tinted bead as the dock's active tool.
                .glassEffect(.clear.tint(Color.accentColor.opacity(scheme == .dark ? 0.62 : 0.14)).interactive(), in: .capsule)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain).fixedSize()
        .help(draft.name)
    }

    /// The way in and out: barely more than a fade.
    private struct Veil: ViewModifier {
        var amount: Double
        var still: Bool
        func body(content: Content) -> some View {
            content.opacity(1 - amount).blur(radius: still ? 0 : 4 * amount).scaleEffect(still ? 1 : 1 - 0.03 * amount)
        }
    }

    private static func unique(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.filter { seen.insert($0).inserted }
    }

    static func logos(_ names: [String]) -> [String] { Array(unique(names).filter { AgentBrand($0) != nil }.prefix(3)) }

    static func text(_ workers: [AgentPresence.Worker]) -> String {
        let names = unique(workers.map(\.name)).map { $0.count > 24 ? $0.prefix(23) + "…" : $0 }
        switch (names.count, workers.count) {
        case (0, _): return ""
        case (1, 1): return "\(names[0]) is working"
        case (2, 2): return "\(names[0]) and \(names[1]) are working"
        default: return "\(workers.count) agents are working"
        }
    }
}

/// Quiet text with a soft light passing over it. Core Animation runs it, so it costs the app
/// nothing while it plays.
struct ShineText: NSViewRepresentable {
    let text: String
    var isShining = true

    func makeNSView(context: Context) -> ShineLabel { ShineLabel() }
    func updateNSView(_ view: ShineLabel, context: Context) { view.set(text, shining: isShining) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ShineLabel, context: Context) -> CGSize? { nsView.intrinsicContentSize }
}

final class ShineLabel: NSView {
    private let base = CATextLayer(), bright = CATextLayer(), light = CAGradientLayer()
    private var text = "", shining = false
    private static let font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
    /// One pass and the rest before the next.
    private static let pass = 1.8, period = 3.4

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        light.startPoint = CGPoint(x: 0, y: 0.5)
        light.endPoint = CGPoint(x: 1, y: 0.5)
        light.colors = [0, 1, 0].map { CGColor(gray: 0, alpha: $0) }
        bright.mask = light
        for l in [base, bright] { layer?.addSublayer(l) }
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    func set(_ text: String, shining: Bool) {
        guard text != self.text || shining != self.shining else { return }
        self.text = text
        self.shining = shining
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    override var intrinsicContentSize: NSSize {
        let size = (text as NSString).size(withAttributes: [.font: Self.font])
        return NSSize(width: ceil(size.width), height: ceil(size.height))
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsLayout = true }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); needsLayout = true }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); needsLayout = true }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            for (l, color) in [(base, shining ? NSColor.secondaryLabelColor : .labelColor), (bright, .labelColor)] {
                // A text layer would look a dynamic colour up later, in the wrong appearance.
                l.string = NSAttributedString(string: text, attributes: [.font: Self.font, .foregroundColor: color.cgColor])
                l.contentsScale = window?.backingScaleFactor ?? 2
                l.frame = bounds
            }
        }
        bright.isHidden = !shining
        let width = max(50, bounds.width * 0.45)
        light.frame = CGRect(x: -width, y: 0, width: width, height: bounds.height)
        CATransaction.commit()

        light.removeAnimation(forKey: "shine")
        guard shining, window != nil else { return }
        let move = CABasicAnimation(keyPath: "transform.translation.x")
        move.fromValue = 0
        move.toValue = bounds.width + width
        move.duration = Self.pass
        move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        let cycle = CAAnimationGroup()
        cycle.animations = [move]
        cycle.duration = Self.period
        cycle.repeatCount = .infinity
        cycle.isRemovedOnCompletion = false
        light.add(cycle, forKey: "shine")
    }
}
