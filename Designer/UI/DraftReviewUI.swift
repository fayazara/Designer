import SwiftUI

// How the user sees what a draft would change: a picture cut to the change in the comment it
// answers, and a sheet for what is larger, spread out or worth a closer look.

/// The place before and after, cut to a stage of the size it is given.
struct PlacePictures: View {
    let place: ChangePlace
    let old: DesignDocument, new: DesignDocument
    let arrangement: Arrangement
    /// Changes when the documents do.
    let version: Int
    var radius = DS.radiusMD
    var usesSlider = false
    @State private var shots: Shots?

    private struct Shots { var place: ChangePlace.ID; var before: LayerShot?; var after: LayerShot? }

    /// Two pictures beside each other, or above each other when the change is wide.
    struct Arrangement: Equatable {
        var isStacked: Bool
        /// Of one picture.
        var size: CGSize
        /// How large the design is shown in it.
        var scale: CGFloat

        /// `heights` bounds one picture that has the whole width.
        init(_ place: ChangePlace, width: CGFloat, gap: CGFloat, heights: ClosedRange<CGFloat>, overlaid: Bool = false) {
            let isPair = place.showsBefore && place.showsAfter && !overlaid
            isStacked = isPair && place.aspect > 2.4
            let w = isPair && !isStacked ? (width - gap) / 2 : width
            size = CGSize(width: w, height: min(max(w / place.aspect, heights.lowerBound), heights.upperBound).rounded())
            scale = size.width / place.window(for: size).width
        }
    }

    private struct Key: Equatable { var place: ChangePlace.ID; var version: Int; var size: CGSize }

    var body: some View {
        let shown = shots?.place == place.id ? shots : nil
        let layout = arrangement.isStacked ? AnyLayout(VStackLayout(spacing: DS.md)) : AnyLayout(HStackLayout(spacing: DS.sm))
        Group {
            if usesSlider, let before = shown?.before, let after = shown?.after {
                VStack(spacing: 5) {
                    WipeStage(before: before, after: after, size: after.bounds.size, fills: true).frame(height: arrangement.size.height)
                    HStack { caption("Before"); caption("After") }
                }
            } else {
                layout {
                    if place.showsBefore {
                        stage(shown?.before, mark: place.whole == .removed ? place.before : nil, place.showsAfter ? "Before" : "Removed")
                    }
                    if place.showsAfter { stage(shown?.after, mark: place.whole == .added && place.ids != [place.root] ? place.after : nil, place.showsBefore ? "After" : "New") }
                }
            }
        }
        .task(id: Key(place: place.id, version: version, size: arrangement.size)) { await draw() }
    }

    private func stage(_ shot: LayerShot?, mark: CGRect?, _ text: String) -> some View {
        VStack(spacing: 5) {
            LayerStage(shot: shot, mark: mark, fills: true, radius: radius)
                .frame(width: usesSlider ? nil : arrangement.size.width, height: arrangement.size.height)
            caption(text)
        }
        .accessibilityElement(children: .combine)
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .medium)).foregroundStyle(DS.secondary).frame(maxWidth: .infinity)
    }

    private func draw() async {
        // The user is at work on the design: wait for a pause rather than draw every step.
        if shots?.place == place.id { try? await Task.sleep(for: .milliseconds(200)) }
        guard !Task.isCancelled else { return }
        let window = place.window(for: arrangement.size), width = arrangement.size.width
        let then = window.offsetBy(dx: place.oldRoot?.minX ?? 0, dy: place.oldRoot?.minY ?? 0)
        let now = window.offsetBy(dx: place.newRoot?.minX ?? 0, dy: place.newRoot?.minY ?? 0)
        async let a = place.showsBefore ? LayerPicture.draw(place.root, old, area: then, width: width) : nil
        async let b = place.showsAfter ? LayerPicture.draw(place.root, new, area: now, width: width) : nil
        let (x, y) = await (a, b)
        if !Task.isCancelled { shots = Shots(place: place.id, before: x, after: y) }
    }
}

/// The values behind a picture, where a picture alone may not tell: "Fill ■ → ■".
struct ChangeValues: View {
    let changes: [AgentChange]
    var limit = 2

    /// Values worth words; a path or a list of points isn't.
    static func lines(_ changes: [AgentChange]) -> [ChangeLine] {
        changes.filter { $0.kind == .changed }.flatMap(ChangeLine.lines).filter { $0.from != nil && $0.to != nil && !$0.isLong }
            .reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    var body: some View {
        let lines = Self.lines(changes)
        VStack(alignment: .leading, spacing: DS.sm) {
            ForEach(Array(lines.prefix(limit).enumerated()), id: \.offset) { ChangeLineView(line: $1) }
        }
    }
}

// MARK: - In the comment

/// A draft inside the comment it answers: the change, large enough to judge, and the decision.
struct DraftProposal: View {
    let editor: Editor
    let draft: AgentDraft
    let width: CGFloat
    @Binding var text: String
    @State private var index = 0
    @State private var problem: String?

    /// More places than this are a review of their own.
    static let limit = 6
    /// Smaller than this, a design can't be read.
    static let smallest = 0.3

    /// Whether the comment is too small for a draft, so the sheet has to show it.
    static func needsSheet(_ review: DraftReview, width: CGFloat) -> Bool {
        review.places.isEmpty || review.places.count > limit || review.places.contains { arrangement($0, width).scale < smallest }
    }

    static func arrangement(_ place: ChangePlace, _ width: CGFloat) -> PlacePictures.Arrangement {
        .init(place, width: width, gap: DS.sm, heights: 56...180)
    }

    var body: some View {
        let _ = editor.contentVersion
        let version = editor.contentVersion &+ draft.editor.contentVersion
        let review = draft.review, needsSheet = Self.needsSheet(review, width: width)
        let at = min(index, max(0, review.places.count - 1))
        VStack(alignment: .leading, spacing: DS.lg) {
            if let place = review.places[safe: at] {
                VStack(alignment: .leading, spacing: DS.md) {
                    PlacePictures(place: place, old: draft.base, new: draft.document, arrangement: Self.arrangement(place, width), version: version)
                    if !needsSheet {
                        let changes = review.details[place.id] ?? []
                        footer(place, at, review)
                        if (1...2).contains(ChangeValues.lines(changes).count) { ChangeValues(changes: changes).padding(.horizontal, DS.xxs) }
                    }
                }
            }
            if needsSheet {
                Button { open() } label: { Text(review.count > 1 ? "Review \(review.count) Changes" : "Review") }
                    .buttonStyle(.glassProminent).controlSize(.large).buttonSizing(.flexible)
                Composer(prompt: "Ask for something else", text: $text, help: "Ask for Changes", send: ask)
            } else {
                HStack(alignment: .bottom, spacing: DS.md) {
                    Composer(prompt: "Ask for something else", text: $text, help: "Ask for Changes", send: ask)
                    // Return belongs to the message.
                    Button(review.count > 1 ? "Accept All" : "Accept", action: accept)
                        .buttonStyle(.glassProminent).controlSize(.large).fixedSize()
                        .help(review.count > 1 ? "Accept all \(review.count) changes" : "Put it in the document")
                }
            }
        }
        .onAppear { draft.follow(editor) }
        .onChange(of: editor.contentVersion) { draft.follow(editor) }
        .alert("Couldn’t accept the draft", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {} message: { Text(problem ?? "") }
    }

    /// Which place this is, the way to the others, and to the sheet.
    private func footer(_ place: ChangePlace, _ at: Int, _ review: DraftReview) -> some View {
        HStack(spacing: DS.xxs) {
            VStack(alignment: .leading, spacing: 1) {
                Text(place.title).font(DS.labelFont).lineLimit(1).truncationMode(.middle).help(place.title)
                if !review.rest.isEmpty {
                    Text(Self.rest(review.rest)).font(DS.captionFont).foregroundStyle(DS.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: DS.sm)
            if review.places.count > 1 {
                IconButton(symbol: "chevron.left", help: "Previous Change") { index = (at + review.places.count - 1) % review.places.count }
                Text("\(at + 1) of \(review.places.count)").font(.system(size: 11).monospacedDigit()).foregroundStyle(DS.secondary)
                IconButton(symbol: "chevron.right", help: "Next Change") { index = (at + 1) % review.places.count }
            }
            IconButton(symbol: "arrow.up.left.and.arrow.down.right", help: "Open Large") { open() }
        }
        .padding(.leading, DS.xxs)
    }

    /// "Also changes Primary" or "Also changes 3 styles and variables"
    static func rest(_ changes: [AgentChange]) -> String {
        changes.count == 1 ? "Also changes \(changes[0].name)" : "Also changes \(changes.count) styles, variables or pages"
    }

    private func open() { editor.closeComment(); editor.reviewingDraft = draft }

    private func ask() {
        let said = text
        text = ""
        editor.requestChanges(draft, said)
    }

    private func accept() {
        do {
            try editor.acceptAndTell(draft)
            editor.closeComment()
        } catch { problem = error.localizedDescription }
    }
}

extension Editor {
    /// Accepts a draft and says so where it could not be taken over whole.
    func acceptAndTell(_ draft: AgentDraft) throws {
        let kept = try acceptDraft(draft)
        if !kept.isEmpty { showNotice("Accepted, except where you changed the same thing", detail: kept.prefix(4).joined(separator: "; ")) }
    }
}

// MARK: - Sheet

/// A draft in large: each place it changes, close up or in its whole screen.
struct DraftReviewSheet: View {
    let editor: Editor
    let draft: AgentDraft
    @Environment(\.dismiss) private var dismiss
    @AppStorage("draft.compare") private var compare = Compare.sides
    @State private var review = DraftReview()
    @State private var index = 0
    @State private var isWhole = false
    @State private var before: LayerShot?
    @State private var after: LayerShot?
    @State private var said = ""
    @State private var problem: String?

    enum Compare: String { case sides, wipe }

    static let width: CGFloat = 980
    private static let stage = CGSize(width: width - 40, height: 420)

    private var place: ChangePlace? { review.places[safe: index] }
    private var isPair: Bool { place.map { $0.showsBefore && $0.showsAfter } ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeader(draft.name, subtitle: draft.note ?? "Proposed by \(draft.agentName)") {
                Avatar(agent: draft.agentName, size: 34).help("Proposed by \(draft.agentName)")
            } trailing: {
                if let place, place.ids != [place.root] {
                    TextSegments(options: [(false, "Change"), (true, "Whole Frame")], selection: isWhole) { isWhole = $0 }.frame(width: 190)
                }
            }
            stages.frame(height: Self.stage.height).padding(.horizontal, 20)
            details.padding(.horizontal, 20).padding(.top, DS.lg)
            if review.places.count + (review.rest.isEmpty ? 0 : 1) > 1 { strip.padding(.top, DS.lg) }
            HStack(alignment: .bottom, spacing: 10) {
                Composer(prompt: "Ask for something else", text: $said, help: "Ask for Changes", send: ask).padding(.trailing, DS.lg)
                Button("Discard") { editor.rejectDraft(draft, reason: said); dismiss() }.controlSize(.large).padding(.bottom, 2)
                // Return belongs to the message once there is one.
                Button(review.count > 1 ? "Accept All" : "Accept", action: accept).keyboardShortcut(said.isEmpty ? .defaultAction : nil).buttonStyle(.glassProminent).controlSize(.large).padding(.bottom, 2)
            }
            .padding(20)
        }
        .frame(width: Self.width)
        .onExitCommand { dismiss() }
        .alert("Couldn’t accept the draft", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {} message: { Text(problem ?? "") }
        .onAppear {
            draft.follow(editor)
            review = draft.review
        }
        .task(id: isWhole ? place?.root : nil) { await drawWhole() }
    }

    // MARK: Pictures

    @ViewBuilder private var stages: some View {
        if let place {
            if isWhole { whole(place) } else { closeUp(place) }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.lg) {
                    ForEach(review.rest, id: \.id) { c in
                        VStack(alignment: .leading, spacing: DS.sm) {
                            HStack {
                                Text(c.name).font(DS.sectionFont)
                                Text(c.kind == .added ? "New \(c.type)" : c.kind == .removed ? "Removed \(c.type)" : c.type.prefix(1).uppercased() + c.type.dropFirst())
                                    .font(DS.bodyFont).foregroundStyle(DS.secondary)
                            }
                            ForEach(Array(ChangeLine.lines(c).enumerated()), id: \.offset) { ChangeLineView(line: $1) }
                        }
                    }
                }
                .padding(DS.xl).frame(maxWidth: 520, alignment: .leading).frame(maxWidth: .infinity)
            }
            .sheetTray()
        }
    }

    private func closeUp(_ place: ChangePlace) -> some View {
        let slides = compare == .wipe && isPair
        var a = PlacePictures.Arrangement(place, width: Self.stage.width, gap: DS.sm, heights: 1...10_000, overlaid: slides)
        // Fill the stage, less the captions.
        a.size.height = a.isStacked ? (Self.stage.height - 2 * 19 - DS.md) / 2 : Self.stage.height - 19
        return PlacePictures(place: place, old: draft.base, new: draft.document, arrangement: a, version: 0, radius: DS.radiusLG, usesSlider: slides)
    }

    @ViewBuilder private func whole(_ place: ChangePlace) -> some View {
        let size = CGSize(width: max(before?.bounds.width ?? 0, after?.bounds.width ?? 0), height: max(before?.bounds.height ?? 0, after?.bounds.height ?? 0))
        if compare == .wipe, let before, let after {
            VStack(spacing: 5) {
                WipeStage(before: before, after: after, size: size, marks: (place.before, place.after))
                HStack { caption("Before"); caption("After") }
            }
        } else {
            let layout = size.width > size.height * 1.8 ? AnyLayout(VStackLayout(spacing: DS.md)) : AnyLayout(HStackLayout(spacing: DS.sm))
            layout {
                if place.oldRoot != nil { VStack(spacing: 5) { LayerStage(shot: before, size: size, mark: place.before); caption("Before") } }
                if place.newRoot != nil { VStack(spacing: 5) { LayerStage(shot: after, size: size, mark: place.after); caption("After") } }
            }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .medium)).foregroundStyle(DS.secondary).frame(maxWidth: .infinity)
    }

    private func drawWhole() async {
        before = nil; after = nil
        guard isWhole, let id = place?.root else { return }
        let old = draft.base, new = draft.document
        async let a = LayerPicture.draw(id, old, max: 1400)
        async let b = LayerPicture.draw(id, new, max: 1400)
        let (x, y) = await (a, b)
        if !Task.isCancelled { before = x; after = y }
    }

    // MARK: What and where

    private var details: some View {
        let changes = place.flatMap { review.details[$0.id] } ?? [], lines = ChangeValues.lines(changes)
        return HStack(spacing: DS.xl) {
            Text(place?.title ?? "Styles, variables and pages").font(DS.sectionFont).lineLimit(1).truncationMode(.middle)
            ForEach(Array(lines.prefix(3).enumerated()), id: \.offset) { ChangeLineView(line: $1).fixedSize() }
            if lines.count > 3 { Text("and \(lines.count - 3) more").font(.system(size: 11)).foregroundStyle(DS.secondary).fixedSize() }
            Spacer(minLength: 0)
            if isPair {
                TextSegments(options: [(Compare.sides, "Side by Side"), (.wipe, "Slider")], selection: compare) { compare = $0 }.frame(width: 190)
            }
        }
        .frame(minHeight: DS.fieldHeight)
    }

    private var strip: some View {
        let labels = review.labels
        return ScrollView(.horizontal) {
            LazyHStack(spacing: DS.md) {
                ForEach(Array(review.places.enumerated()), id: \.element.id) { i, p in
                    Thumb(title: labels[i], isSelected: i == index) { index = i } picture: {
                        PlaceThumb(place: p, doc: p.showsAfter ? draft.document : draft.base)
                    }
                }
                if !review.rest.isEmpty {
                    Thumb(title: "Styles and more", isSelected: index == review.places.count) { index = review.places.count } picture: {
                        Image(icon: "swatchpalette").font(.system(size: 18)).foregroundStyle(DS.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(RoundedRectangle(cornerRadius: DS.radiusMD, style: .continuous).fill(DS.fieldFill))
                    }
                }
            }
            .padding(.horizontal, 20)
        }
        .scrollIndicators(.never)
        .frame(height: 96)
    }

    private struct Thumb<Picture: View>: View {
        let title: String, isSelected: Bool
        let action: () -> Void
        @ViewBuilder let picture: () -> Picture
        @State private var hovering = false
        var body: some View {
            Button(action: action) {
                VStack(spacing: DS.xs) {
                    picture().frame(width: PlaceThumb.size.width, height: PlaceThumb.size.height)
                    Text(title).font(DS.captionFont).foregroundStyle(isSelected ? Color.primary : DS.secondary).lineLimit(1).truncationMode(.middle)
                        .frame(width: PlaceThumb.size.width)
                }
                .padding(DS.sm)
                .rowFill(selected: isSelected, hovering: hovering).contentShape(Rectangle())
            }
            .buttonStyle(.plain).onHover { hovering = $0 }.help(title)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
    }

    private struct PlaceThumb: View {
        static let size = CGSize(width: 104, height: 62)
        let place: ChangePlace
        let doc: DesignDocument
        @State private var shot: LayerShot?
        var body: some View {
            LayerStage(shot: shot, fills: true, radius: DS.radiusMD)
                .task(id: place.id) {
                    let screen = (place.showsAfter ? place.newRoot : place.oldRoot) ?? .zero
                    shot = await LayerPicture.draw(place.root, doc, area: place.window(for: Self.size).offsetBy(dx: screen.minX, dy: screen.minY), width: Self.size.width)
                }
        }
    }

    // MARK: Deciding

    private func ask() {
        guard !said.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        editor.requestChanges(draft, said)
        dismiss()
    }

    private func accept() {
        do {
            try editor.acceptAndTell(draft)
            dismiss()
        } catch { problem = error.localizedDescription }
    }
}
