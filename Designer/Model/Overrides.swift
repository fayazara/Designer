import CoreGraphics
import Foundation

// What an instance changes from its main, property by property, as in Figma. Position, order
// and constraints always come from the main; everything listed here can differ.
//
// `OverrideKey.carry` is the only place that knows what a property is made of. Whether an edit
// changed it, syncing, resetting and pushing to the main are all built on it.

nonisolated enum OverrideKey: String, Codable, CaseIterable, Sendable {
    case name, visible, opacity, blendMode, lockAspect
    case fills
    case strokePaints, strokeWeight, strokeAlign, strokeCap, strokeJoin, strokeDash
    case effects
    case topLeftRadius, topRightRadius, bottomRightRadius, bottomLeftRadius, cornerSmoothing
    case clipsContent
    case characters, textStyle, fontName, fontSize, lineHeight, letterSpacing, paragraphSpacing, paragraphIndent
    case textAlign, textVerticalAlign, textCase, textDecoration, textList, openType, textResizing, textTruncation
    case size, horizontalSizing, verticalSizing, minWidth, maxWidth, minHeight, maxHeight
    case layoutMode, gap, wrapGap, paddingTop, paddingRight, paddingBottom, paddingLeft
    case primaryAlign, counterAlign, canvasStacking, layoutStrokes
    case layoutGrids
    case arc, pointCount, starRatio
    case overflowScroll, variableModes
    /// The component a nested instance was swapped to.
    case component

    static let corners: [OverrideKey] = [.topLeftRadius, .topRightRadius, .bottomRightRadius, .bottomLeftRadius]
    static let typography: [OverrideKey] = [.fontName, .fontSize, .lineHeight, .letterSpacing, .paragraphSpacing, .paragraphIndent, .textCase, .textDecoration]
    /// Everything that changes how much room text takes.
    static let text: Set<OverrideKey> = Set([.characters, .textStyle, .textList, .openType, .textResizing, .textTruncation] + typography)
    private static let strokes: [OverrideKey] = [.strokePaints, .strokeWeight, .strokeAlign, .strokeCap, .strokeJoin, .strokeDash]

    /// Where an instance itself sits, and how large it is there, is never taken from its main, so
    /// it isn't an override either.
    static let placement: Set<OverrideKey> = [.visible, .size, .horizontalSizing, .verticalSizing, .minWidth, .maxWidth, .minHeight, .maxHeight, .variableModes, .component]

    /// Documents from before overrides were kept per property grouped them.
    static func stored(_ name: String) -> [OverrideKey] {
        switch name {
        case "strokes": strokes
        case "text": [.characters, .textStyle, .textAlign, .textVerticalAlign, .textList, .openType, .textResizing, .textTruncation] + typography
        default: OverrideKey(rawValue: name).map { [$0] } ?? []
        }
    }

    /// Its name in menus: "Reset Fill". Properties that read as one share a name.
    var title: String {
        switch self {
        case .name: "Name"
        case .visible: "Visibility"
        case .opacity: "Opacity"
        case .blendMode: "Blend Mode"
        case .lockAspect: "Aspect Ratio"
        case .fills: "Fill"
        case .strokePaints: "Stroke"
        case .strokeWeight: "Stroke Weight"
        case .strokeAlign: "Stroke Position"
        case .strokeCap: "Stroke Ends"
        case .strokeJoin: "Stroke Join"
        case .strokeDash: "Stroke Dash"
        case .effects: "Effects"
        case .topLeftRadius, .topRightRadius, .bottomRightRadius, .bottomLeftRadius: "Corner Radius"
        case .cornerSmoothing: "Corner Smoothing"
        case .clipsContent: "Clip Content"
        case .characters: "Text"
        case .textStyle: "Text Style"
        case .fontName: "Font"
        case .fontSize: "Font Size"
        case .lineHeight: "Line Height"
        case .letterSpacing: "Letter Spacing"
        case .paragraphSpacing: "Paragraph Spacing"
        case .paragraphIndent: "Paragraph Indent"
        case .textAlign, .textVerticalAlign: "Text Alignment"
        case .textCase: "Text Case"
        case .textDecoration: "Text Decoration"
        case .textList: "List Style"
        case .openType: "OpenType Features"
        case .textResizing: "Text Resizing"
        case .textTruncation: "Truncation"
        case .size, .horizontalSizing, .verticalSizing: "Size"
        case .minWidth, .maxWidth, .minHeight, .maxHeight: "Min and Max Size"
        case .layoutMode: "Layout Direction"
        case .gap, .wrapGap: "Gap"
        case .paddingTop, .paddingRight, .paddingBottom, .paddingLeft: "Padding"
        case .primaryAlign, .counterAlign: "Layout Alignment"
        case .canvasStacking: "Canvas Stacking"
        case .layoutStrokes: "Strokes in Layout"
        case .layoutGrids: "Layout Guides"
        case .arc: "Arc"
        case .pointCount: "Point Count"
        case .starRatio: "Star Ratio"
        case .overflowScroll: "Scrolling"
        case .variableModes: "Variable Modes"
        case .component: "Swapped Instance"
        }
    }

    // MARK: What a property is

    /// Copies this property, and the variables it follows, from `a` onto `b`.
    func carry(from a: Node, to b: inout Node) {
        func style<T>(_ p: WritableKeyPath<TextStyle, T>) {
            guard a.textStyle != nil || b.textStyle != nil else { return }
            var s = b.textStyle ?? TextStyle()
            s[keyPath: p] = (a.textStyle ?? TextStyle())[keyPath: p]
            b.textStyle = s
        }
        func layout<T>(_ p: WritableKeyPath<AutoLayout, T>) {
            if let v = a.autoLayout?[keyPath: p] { b.autoLayout?[keyPath: p] = v }
        }
        func sizing<T>(_ p: WritableKeyPath<LayoutSizing, T>) {
            guard a.layoutSizing != nil || b.layoutSizing != nil else { return }
            var s = b.layoutSizing ?? LayoutSizing()
            s[keyPath: p] = (a.layoutSizing ?? LayoutSizing())[keyPath: p]
            b.layoutSizing = b.layoutSizing == nil && s == LayoutSizing() ? nil : s
        }
        func corner(_ p: WritableKeyPath<CornerRadii, Double>) {
            var r = b.radii
            guard r[keyPath: p] != a.radii[keyPath: p] else { return }
            r[keyPath: p] = a.radii[keyPath: p]
            if b.kind.supportsIndependentCorners { b.setCornerRadii(r) } else { b.cornerRadius = a.cornerRadius }
        }
        /// Every stroke of a layer shares its geometry in Figma; ours pair up in order.
        func stroke(_ body: (Stroke, inout Stroke) -> Void) {
            guard let last = a.strokes.last else { return }
            for i in b.strokes.indices { body(i < a.strokes.count ? a.strokes[i] : last, &b.strokes[i]) }
        }
        switch self {
        case .name: b.name = a.name
        case .visible: b.isVisible = a.isVisible
        case .opacity: b.opacity = a.opacity
        case .blendMode: b.blendMode = a.blendMode
        case .lockAspect: b.lockAspect = a.lockAspect
        case .fills:
            b.fills = a.fills
            b.imageRef = a.imageRef
        case .strokePaints:
            // The paints are the property; their weight and shape are others.
            let shape = b.strokes
            b.strokes = a.strokes.enumerated().map { i, paint in
                guard let from = i < shape.count ? shape[i] : shape.last else { return paint }
                var s = paint
                s.width = from.width; s.align = from.align; s.dash = from.dash; s.cap = from.cap; s.join = from.join
                return s
            }
        case .strokeWeight:
            stroke { $1.width = $0.width }
            b.strokeSides = a.strokeSides
        case .strokeAlign: stroke { $1.align = $0.align }
        case .strokeCap:
            stroke { $1.cap = $0.cap }
            b.startMarker = a.startMarker; b.endMarker = a.endMarker
        case .strokeJoin: stroke { $1.join = $0.join }
        case .strokeDash: stroke { $1.dash = $0.dash }
        case .effects:
            b.shadows = a.shadows; b.layerBlur = a.layerBlur; b.backgroundBlur = a.backgroundBlur
            b.surfaceEffects = a.surfaceEffects; b.effectStyleID = a.effectStyleID
        case .topLeftRadius: corner(\.topLeft)
        case .topRightRadius: corner(\.topRight)
        case .bottomRightRadius: corner(\.bottomRight)
        case .bottomLeftRadius: corner(\.bottomLeft)
        case .cornerSmoothing: b.cornerSmoothing = a.cornerSmoothing
        case .clipsContent: b.clipsContent = a.clipsContent
        case .characters: b.text = a.text; b.textRuns = a.textRuns
        case .textStyle: b.textStyleID = a.textStyleID
        case .fontName: style(\.fontFamily); style(\.weight); style(\.italic)
        case .fontSize: style(\.fontSize)
        case .lineHeight: style(\.lineHeight)
        case .letterSpacing: style(\.letterSpacing)
        case .paragraphSpacing: style(\.paragraphSpacing)
        case .paragraphIndent: style(\.paragraphIndent)
        case .textAlign: style(\.align)
        case .textVerticalAlign: style(\.verticalAlign)
        case .textCase: style(\.textCase)
        case .textDecoration: style(\.underline); style(\.strikethrough)
        case .textList: style(\.list)
        case .openType: style(\.openType)
        case .textResizing: style(\.sizing)
        case .textTruncation: style(\.truncate); style(\.maxLines)
        case .size: Self.resize(&b, to: CGSize(width: a.width, height: a.height))
        case .horizontalSizing: sizing(\.horizontal)
        case .verticalSizing: sizing(\.vertical)
        case .minWidth: sizing(\.minWidth)
        case .maxWidth: sizing(\.maxWidth)
        case .minHeight: sizing(\.minHeight)
        case .maxHeight: sizing(\.maxHeight)
        case .layoutMode:
            // Turning auto layout on brings all of it; there is nothing to mix it with.
            if a.autoLayout == nil || b.autoLayout == nil { b.autoLayout = a.autoLayout } else { layout(\.direction); layout(\.wrap) }
        case .gap: layout(\.gap)
        case .wrapGap: layout(\.crossGap)
        case .paddingTop: layout(\.paddingTop)
        case .paddingRight: layout(\.paddingRight)
        case .paddingBottom: layout(\.paddingBottom)
        case .paddingLeft: layout(\.paddingLeft)
        case .primaryAlign: layout(\.primary); layout(\.spaceBetween)
        case .counterAlign: layout(\.counter); layout(\.alignBaseline)
        case .canvasStacking: layout(\.firstOnTop)
        case .layoutStrokes: layout(\.includeStrokes)
        case .layoutGrids: b.layoutGrids = a.layoutGrids
        case .arc: b.arc = a.arc
        case .pointCount: b.sides = a.sides
        case .starRatio: b.innerRadius = a.innerRadius
        case .overflowScroll: b.overflowScroll = a.overflowScroll
        case .variableModes: b.variableModes = a.variableModes
        case .component: b.swapID = a.swapID
        }
        b.takeBindings(coveredBy: self, from: a)
    }

    /// Whether both layers have the same value for this property.
    func matches(_ a: Node, _ b: Node) -> Bool {
        var c = b
        carry(from: a, to: &c)
        if c == b { return true }
        return self.isList && c.withoutItemIDs == b.withoutItemIDs
    }

    /// Lists whose items carry ids of their own, which say nothing about how they look.
    private var isList: Bool { [.fills, .strokePaints, .effects, .layoutGrids].contains(self) }

    /// A new size about the centre; an outline stretches with its box.
    static func resize(_ n: inout Node, to size: CGSize) {
        guard n.width != size.width || n.height != size.height else { return }
        if n.isPathBased, let path = n.path {
            let sx = n.width > 0.0001 ? size.width / n.width : 1, sy = n.height > 0.0001 ? size.height / n.height : 1
            var p = path
            p.points = p.points.map { $0.scaled(sx: sx, sy: sy) }
            n.path = p
        }
        let c = n.center
        n.width = size.width
        n.height = size.height
        n.setCenter(c)
    }
}

/// The properties a layer of an instance overrides, stored as a sorted list of names.
nonisolated struct OverrideSet: Equatable, Sendable, Codable, Sequence, ExpressibleByArrayLiteral {
    private(set) var keys: Set<OverrideKey>

    init(_ keys: some Sequence<OverrideKey>) { self.keys = Set(keys) }
    init(arrayLiteral elements: OverrideKey...) { keys = Set(elements) }

    init(from decoder: Decoder) throws {
        let names = try decoder.singleValueContainer().decode([String].self)
        keys = Set(names.flatMap(OverrideKey.stored))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(ordered.map(\.rawValue))
    }

    /// In the order the properties are declared.
    var ordered: [OverrideKey] { OverrideKey.allCases.filter(keys.contains) }
    var isEmpty: Bool { keys.isEmpty }
    func contains(_ key: OverrideKey) -> Bool { keys.contains(key) }
    func makeIterator() -> Array<OverrideKey>.Iterator { ordered.makeIterator() }
}

nonisolated extension Node {
    func hasOverride(_ key: OverrideKey) -> Bool { overrides?.contains(key) == true }
    var hasOverrides: Bool { overrides?.isEmpty == false }
    /// Text that can take a different amount of room than the main's.
    var hasOwnText: Bool { overrides?.keys.isDisjoint(with: OverrideKey.text) == false }

    mutating func setOverrides(_ keys: Set<OverrideKey>) { overrides = keys.isEmpty ? nil : OverrideSet(keys) }

    mutating func setOverride(_ key: OverrideKey, _ on: Bool) {
        var keys = overrides?.keys ?? []
        if on { keys.insert(key) } else { keys.remove(key) }
        setOverrides(keys)
    }

    /// Puts back what `old`, the same layer before it was refreshed from its main, overrides.
    /// Size is left to `Components.sync`, which also has to place what is inside.
    mutating func takeOverrides(from old: Node) {
        guard let kept = old.overrides else { return }
        for key in kept where key != .size { key.carry(from: old, to: &self) }
        // A shared style sets the whole of the type, so it can't stand next to a value of our own.
        if !kept.contains(.textStyle), OverrideKey.typography.contains(where: kept.contains) { textStyleID = nil }
    }

    /// The same layer without the ids of its paints, effects and guides.
    fileprivate var withoutItemIDs: Node {
        let none = UUID(uuid: UUID_NULL)
        var n = self
        for i in n.fills.indices { n.fills[i].id = none }
        for i in n.strokes.indices { n.strokes[i].id = none; n.strokes[i].paint?.id = none }
        for i in n.shadows.indices { n.shadows[i].id = none }
        for i in (n.layoutGrids ?? []).indices { n.layoutGrids?[i].id = none }
        return n
    }
}

nonisolated extension Components {
    // MARK: Following the main

    /// A layer as it would look without overrides of its own: its main's (or main layer's) look at
    /// the instance's scale. Its place and its size there aren't worked out.
    static func reference(for id: UUID, in doc: DesignDocument) -> Node? {
        guard let n = doc.nodes[id] else { return nil }
        if let mainID = n.componentID {
            guard var r = doc.nodes[mainID] else { return nil }
            r.name = displayName(ofMain: mainID, in: doc)
            r.scaleUniformly(by: n.componentScale ?? 1)
            return r
        }
        guard let s = n.sourceID, let source = doc.nodes[s] else { return nil }
        var r = look(of: source, for: n, in: doc)
        var scale = 1.0
        var cur = n.parentID
        var steps = 0
        while let c = cur, let p = doc.nodes[c], steps < 1024 {
            steps += 1
            if p.componentID != nil { scale *= p.componentScale ?? 1; break }
            // Inside a swapped-in component, whose slot may be scaled.
            if p.hasOverride(.component), p.swapID != nil { scale *= p.sourceID.flatMap { doc.nodes[$0]?.componentScale } ?? 1 }
            cur = p.parentID
        }
        r.scaleUniformly(by: scale)
        return r
    }

    /// What a layer of an instance looks like in the main. A nested instance swapped to another
    /// component takes that component's look but keeps the slot's place, name and behaviour, what
    /// the main overrides on it, and its size if the slot was given one of its own.
    static func look(of m: Node, for layer: Node, in doc: DesignDocument) -> Node {
        guard layer.hasOverride(.component), let y = layer.swapID, let ym = doc.nodes[y], ym.isMainComponent else { return m }
        var l = ym
        l.scaleUniformly(by: m.componentScale ?? 1)
        l.name = m.name
        l.rotation = m.rotation; l.axisTilt = m.axisTilt; l.flipX = m.flipX; l.flipY = m.flipY
        l.takeOverrides(from: slotOverrides(m, showing: ym, in: doc))
        l.opacity = m.opacity; l.blendMode = m.blendMode; l.isVisible = m.isVisible
        l.constraints = m.constraints; l.layoutSizing = m.layoutSizing
        let size = followsMainSize(m, in: doc) ? l.rect.size : m.rect.size
        l.width = m.width; l.height = m.height
        l.setCenter(m.center)
        AutoLayoutEngine.setSizeKeepingTopLeft(&l, width: size.width, height: size.height)
        return l
    }

    /// `slot` with the overrides that still apply once it shows `shown`: its own, and those of the
    /// layers it mirrors, up to the nested instance itself.
    private static func slotOverrides(_ slot: Node, showing shown: Node, in doc: DesignDocument) -> Node {
        var keys = slot.overrides?.keys ?? []
        var n = slot
        while n.componentID == nil, let s = n.sourceID, let next = doc.nodes[s] {
            n = next
            keys.formUnion(n.overrides?.keys ?? [])
        }
        var out = slot
        out.setOverrides(keys.subtracting(OverrideKey.placement).subtracting([.name]))
        if let mainID = n.componentID, let main = doc.nodes[mainID], let set = setContaining(mainID, in: doc), set == setContaining(shown.id, in: doc) {
            out.setOverrides(overridesKept(out, from: main, to: shown, betweenVariants: true))
        }
        return out
    }

    /// Whether a nested instance (or its copy in another instance) is still as large as the
    /// component it shows.
    private static func followsMainSize(_ slot: Node, in doc: DesignDocument) -> Bool {
        func same(_ a: CGSize, _ b: CGSize) -> Bool { abs(a.width - b.width) < 0.01 && abs(a.height - b.height) < 0.01 }
        var n = slot
        while n.componentID == nil, let s = n.sourceID, let next = doc.nodes[s] { n = next }
        guard let main = n.componentID.flatMap({ doc.nodes[$0] }) else { return false }
        let k = n.componentScale ?? 1
        return same(slot.rect.size, CGSize(width: main.width * k, height: main.height * k))
    }

    // MARK: Recording

    /// Notes which properties an edit changed on layers of instances. `before` holds the edited
    /// layers as they were; only layers that mirror a main (or instance roots) matter. Changing a
    /// value back to the main's ends the override.
    static func recordOverrides(in doc: inout DesignDocument, before: [UUID: Node]) {
        // Cached copies of shared-library components are replaced wholesale, never overridden.
        let cached = doc.libraryUse.items.isEmpty ? Set<UUID>() : doc.cachedLibraryNodeIDs
        for (id, old) in before {
            guard !cached.contains(id), var n = doc.nodes[id], n.sourceID != nil || n.componentID != nil else { continue }
            // Most edits, a drag above all, only move layers.
            var moved = old
            moved.x = n.x; moved.y = n.y; moved.parentID = n.parentID; moved.childIDs = n.childIDs
            guard moved != n else { continue }
            // Scaling an instance changes its layers' values without overriding any of them.
            if let root = instanceRoot(containing: id, in: doc), let was = before[root], was.componentScale != doc.nodes[root]?.componentScale { continue }
            let isRoot = n.componentID != nil
            let main = reference(for: id, in: doc)
            var keys = n.overrides?.keys ?? []
            // Swapping and resetting set their keys themselves.
            for key in OverrideKey.allCases where key != .component && !(isRoot && OverrideKey.placement.contains(key)) {
                guard !key.matches(n, old) else { continue }
                if key == .size {
                    if isSizedByHand(n, was: old, before: before, in: doc) { keys.insert(.size) }
                } else if let main, key.matches(n, main) { keys.remove(key) } else { keys.insert(key) }
            }
            n.setOverrides(keys)
            doc.nodes[id] = n
        }
    }

    /// Whether the layer itself was resized, rather than following its content, its layout or a
    /// frame around it that was.
    private static func isSizedByHand(_ n: Node, was old: Node, before: [UUID: Node], in doc: DesignDocument) -> Bool {
        guard n.kind != .group else { return false }
        let inFlow = AutoLayoutEngine.isInFlow(n.id, in: doc)
        let wide = n.width != old.width && AutoLayoutEngine.mode(of: n, .horizontal, inFlow: inFlow) == .fixed
        let tall = n.height != old.height && AutoLayoutEngine.mode(of: n, .vertical, inFlow: inFlow) == .fixed
        guard wide || tall else { return false }
        var cur = n.parentID
        while let c = cur, let p = doc.nodes[c] {
            if p.kind != .group, let was = before[c], was.width != p.width || was.height != p.height { return false }
            if p.componentID != nil { return true }
            cur = p.parentID
        }
        return true
    }

    // MARK: Sizes

    /// Gives the layers of an instance the sizes they override, outermost first, holding the edge
    /// their constraints pin and placing what is inside each.
    static func applySizes(in root: UUID, from before: [UUID: Node], in doc: inout DesignDocument) {
        func visit(_ parent: UUID, frame: UUID) {
            for id in doc.nodes[parent]?.childIDs ?? [] {
                guard let n = doc.nodes[id] else { continue }
                if n.hasOverride(.size), let want = before[id], n.kind != .group, let f = doc.nodes[frame] {
                    var sized = n
                    if n.kind == .text {
                        sized.width = want.width
                        if n.textStyle?.sizing == .fixedSize { sized.height = want.height } else { TextLayout.fit(&sized) }
                        sized.setCenter(n.center)
                    } else {
                        OverrideKey.resize(&sized, to: want.rect.size)
                    }
                    if sized.width != n.width || sized.height != n.height {
                        hold(&sized, was: n, frame: f, inFlow: AutoLayoutEngine.isInFlow(id, in: doc))
                        doc.nodes[id] = sized
                        if n.kind == .frame { ConstraintEngine.reflow(frame: id, from: n, in: &doc) }
                    }
                }
                visit(id, frame: n.kind == .group ? frame : id)
            }
        }
        visit(root, frame: root)
    }

    /// Moves a resized layer so its pinned edge stays where it was in `frame`.
    private static func hold(_ n: inout Node, was old: Node, frame: Node, inFlow: Bool) {
        let toFrame = frame.transform.inverted()
        let a = CGRect(points: old.pageCorners.map { $0.applying(toFrame) }), b = CGRect(points: n.pageCorners.map { $0.applying(toFrame) })
        let k = inFlow ? NodeConstraints() : n.resolvedConstraints
        func shift(_ kind: ConstraintKind, _ a0: Double, _ a1: Double, _ b0: Double, _ b1: Double) -> Double {
            switch kind {
            case .start, .both, .scale: a0 - b0
            case .end: a1 - b1
            case .center:
                PixelGrid.isWhole(a0) && PixelGrid.isWhole(b1 - b0) ? PixelGrid.round((a0 + a1 - b1 + b0) / 2) - b0 : (a0 + a1 - b0 - b1) / 2
            }
        }
        let c = n.center.applying(toFrame)
        n.setCenter(CGPoint(x: c.x + shift(k.horizontal, a.minX, a.maxX, b.minX, b.maxX),
                            y: c.y + shift(k.vertical, a.minY, a.maxY, b.minY, b.maxY)).applying(frame.transform))
    }

    // MARK: Switching component

    /// The overrides a layer keeps when what it mirrors changes from `old` to `new`. Between
    /// variants, as in Figma, a change only carries over where both started out the same: a
    /// recoloured button stays recoloured on hover if the two variants had the same colour. The
    /// text itself, and what a component property sets, always carry over.
    static func overridesKept(_ n: Node, from old: Node, to new: Node, betweenVariants: Bool) -> Set<OverrideKey> {
        let keys = n.overrides?.keys ?? []
        guard betweenVariants else { return keys }
        let bound = Set((new.boundProps ?? [:]).keys.compactMap(PropertyBinding.init(rawValue:)).map(\.overrideKey))
        return keys.filter { key in
            if key == .characters || bound.contains(key) { return true }
            if key == .component { return old.componentID == new.componentID }
            return key.matches(old, new)
        }
    }

    // MARK: Resetting and pushing

    /// The layers a reset or a push from `id` covers: the whole instance for its root, else the
    /// layer alone.
    static func overrideScope(of id: UUID, in doc: DesignDocument) -> [UUID] {
        guard let n = doc.nodes[id] else { return [] }
        return n.componentID != nil ? [id] + doc.descendants(of: id) : [id]
    }

    /// Everything overridden in `ids`, each once, in the order properties are declared.
    static func overrides(of ids: [UUID], in doc: DesignDocument) -> [OverrideKey] {
        let all = ids.flatMap { overrideScope(of: $0, in: doc) }.reduce(into: Set<OverrideKey>()) { $0.formUnion(doc.nodes[$1]?.overrides?.keys ?? []) }
        return OverrideKey.allCases.filter(all.contains)
    }

    /// Gives up the overrides of `keys`. Run `sync` afterwards.
    static func resetOverrides(_ id: UUID, keys: Set<OverrideKey>, in doc: inout DesignDocument) {
        for l in overrideScope(of: id, in: doc) {
            guard let had = doc.nodes[l]?.overrides?.keys, !had.isDisjoint(with: keys) else { continue }
            doc.nodes[l]?.setOverrides(had.subtracting(keys))
            if keys.contains(.component) { doc.nodes[l]?.swapID = nil }
        }
    }

    /// Whether an instance's changes can go into its main: one of this document's own, that isn't
    /// part of another component.
    static func canPushOverrides(_ instance: UUID, in doc: DesignDocument) -> Bool {
        guard let n = doc.nodes[instance], let main = n.componentID, doc.pageIndex(containing: main) != nil,
              doc.libraryUse.items.isEmpty || !doc.cachedLibraryNodeIDs.contains(main),
              !doc.ancestors(of: main).contains(where: { doc.nodes[$0]?.isMainComponent == true || doc.nodes[$0]?.isInstance == true }) else { return false }
        return overrideScope(of: instance, in: doc).contains { doc.nodes[$0]?.hasOverrides == true }
    }

    /// Makes the instance's changes the main's own, so every other instance gets them too. Run
    /// `sync` afterwards.
    static func pushOverrides(_ instance: UUID, in doc: inout DesignDocument) {
        guard canPushOverrides(instance, in: doc), let root = doc.nodes[instance], let mainID = root.componentID else { return }
        let inMain = Set([mainID] + doc.descendants(of: mainID))
        for l in overrideScope(of: instance, in: doc) {
            guard let n = doc.nodes[l], let keys = n.overrides?.keys, let target = n.componentID ?? n.sourceID,
                  // What is inside a swapped-in component belongs to that component.
                  inMain.contains(target), var m = doc.nodes[target] else { continue }
            var value = n
            value.scaleUniformly(by: 1 / (root.componentScale ?? 1))
            // A variant is called after its values, and a set after itself.
            for key in keys where key != .component && !(key == .name && l == instance) {
                key.carry(from: value, to: &m)
            }
            if keys.contains(.component), let y = n.swapID {
                if m.isInstance { m.componentID = y; m.syncedMainSize = nil } else { m.swapID = y; m.setOverride(.component, true) }
                doc.nodes[l]?.swapID = nil
            }
            if m.kind == .text, !keys.isDisjoint(with: OverrideKey.text.union([.size])) { TextLayout.fit(&m) }
            let was = doc.nodes[target]!
            if keys.contains(.size), let frame = doc.ancestors(of: target).compactMap({ doc.nodes[$0] }).first(where: { $0.kind == .frame }) {
                hold(&m, was: was, frame: frame, inFlow: AutoLayoutEngine.isInFlow(target, in: doc))
            }
            doc.nodes[target] = m
            if m.kind == .frame { ConstraintEngine.reflow(frame: target, from: was, in: &doc) }
            doc.nodes[l]?.setOverrides(keys.intersection(l == instance ? [.name] : []))
        }
    }

    // MARK: Older documents

    /// Before version 2, overrides were recorded in groups, and an instance's own opacity, blend
    /// mode and name never followed its main. Works out which properties really differ, so
    /// nothing looks different.
    static func upgradeOverrides(_ doc: inout DesignDocument) {
        guard doc.version < 2 else { return }
        doc.version = 2
        let own: [OverrideKey] = [.opacity, .blendMode, .name]
        for (id, n) in doc.nodes where n.componentID != nil || n.hasOverrides {
            guard let main = reference(for: id, in: doc) else { continue }
            var keys = (n.overrides?.keys ?? []).filter { $0 == .component || !$0.matches(n, main) }
            if n.componentID != nil { keys.formUnion(own.filter { !$0.matches(n, main) }) }
            doc.nodes[id]?.setOverrides(keys)
        }
    }
}
