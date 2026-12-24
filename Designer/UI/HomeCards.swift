import SwiftUI

/// A design as Home shows it: with the frames last worked on in it.
struct HomeDesign: Identifiable {
    let item: DesignsLibrary.Item
    /// Newest first; empty when it hasn't been edited here.
    var frames: [RecentFrames.Entry] = []
    var id: URL { item.url }
}

// MARK: - Pictures

/// The ground pictures lie on: the export sheet's stage.
struct HomeStage<Content: View>: View {
    var radius: CGFloat = DS.radiusLG
    var isSelected = false
    var isHovered = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape.fill(isHovered ? DS.fieldFillHover : DS.fieldFill)
            .overlay { content() }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.07), lineWidth: isSelected ? 2 : 1)
            }
            .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

/// The frame a design was left at, or its cover: whole, and centred on whatever it lies on.
struct HomePicture: View {
    let design: HomeDesign
    var frame: RecentFrames.Entry?
    var size = DesignPicture.Size.tile
    @State private var image: CGImage?

    private struct Key: Hashable { var cover: DesignCovers.Key?, picture: UUID?, frame: String? }
    /// A frame's picture doesn't change when its design is saved again.
    private var key: Key { frame.map { Key(cover: nil, picture: $0.picture, frame: $0.id) } ?? Key(cover: design.item.key) }

    private func known(_ size: DesignPicture.Size) -> CGImage? {
        frame.map { RecentFrames.shared.cached($0, size) } ?? DesignsLibrary.shared.recentCover(design.item, size)
    }

    var body: some View {
        GeometryReader { space in
            // The last one seen, or a smaller one, stays up while a better one is on its way.
            if let image = image ?? known(size) ?? known(.tile) {
                let fit = Self.fit(CGSize(width: image.width, height: image.height), in: space.size, size)
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .clipShape(RoundedRectangle(cornerRadius: size == .large ? 6 : fit.height < 60 ? 2 : 3, style: .continuous))
                    // A hairline that follows the frame's own corners, for white on near-white.
                    .shadow(color: .black.opacity(0.22), radius: 0.5)
                    .frame(width: fit.width, height: fit.height)
                    .position(x: space.size.width / 2, y: space.size.height / 2)
                    .transition(.opacity)
            }
        }
        .task(id: key) {
            let new = if let frame { await RecentFrames.shared.image(frame, of: design.item, size) }
                      else { await DesignsLibrary.shared.cover(design.item, size) }
            guard !Task.isCancelled, let new else { return }
            withAnimation(.easeOut(duration: known(.tile) == nil ? 0.15 : 0)) { image = new }
        }
        .accessibilityHidden(true)
    }

    /// Wide, tall and square pictures get about the same weight, not the same width.
    static func fit(_ picture: CGSize, in space: CGSize, _ size: DesignPicture.Size) -> CGSize {
        guard picture.width > 0, picture.height > 0, space.width > 0, space.height > 0 else { return .zero }
        let ratio = picture.width / picture.height
        var height: CGFloat
        if size == .large {
            height = min(space.height - 64, 760, min(space.width - 72, 960) / ratio)
        } else {
            height = min(space.height * 0.78, space.width * 0.8 / ratio)
            if ratio > 0.8, ratio < 1.25 { height = min(height, space.height * 0.67) }
        }
        height = max(1, height)
        return CGSize(width: max(1, height * ratio), height: height)
    }
}

// MARK: - Words

/// "Header 22 · 4m ago", or who is at work in it.
struct HomeDetail: View {
    let design: HomeDesign
    var frame: RecentFrames.Entry?
    var showsDate = true

    var body: some View {
        TimelineView(.everyMinute) { context in
            HStack(spacing: 5) {
                if DesignsLibrary.shared.opening == design.id {
                    Text("Opening…")
                } else if let agent = DesignsLibrary.shared.agents[design.item.url.path] {
                    AgentLogo(agent: agent, size: 11)
                    Text("\(agent) is editing")
                } else {
                    let ago = HomeDate.ago(design.item.modified, now: context.date)
                    let parts = [frame?.name, showsDate ? ago : nil].compactMap(\.self)
                    if !parts.isEmpty { Text(parts.joined(separator: " · ")) }
                }
            }
        }
        .font(.system(size: 12).monospacedDigit())
        .foregroundStyle(DS.secondary)
        .lineLimit(1)
        .truncationMode(.middle)
    }
}

enum HomeDate {
    /// "Just now", "3m ago", "2h ago", "Yesterday", then a date.
    static func ago(_ date: Date, now: Date) -> String {
        let seconds = now.timeIntervalSince(date)
        switch seconds {
        case ..<60: return "Just now"
        case ..<3600: return "\(Int(seconds / 60))m ago"
        case ..<86_400 where Calendar.current.isDate(date, inSameDayAs: now) || seconds < 6 * 3600: return "\(Int(seconds / 3600))h ago"
        default: return isYesterday(date, now) ? "Yesterday" : day(date, now: now)
        }
    }

    static func day(_ date: Date, now: Date) -> String {
        date.formatted(Calendar.current.isDate(date, equalTo: now, toGranularity: .year)
            ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year())
    }

    private static func isYesterday(_ date: Date, _ now: Date) -> Bool {
        Calendar.current.date(byAdding: .day, value: -1, to: now).map { Calendar.current.isDate(date, inSameDayAs: $0) } ?? false
    }

    /// "Today", "Yesterday", "Earlier in December", "November", "August 2025".
    static func period(_ date: Date, now: Date) -> String {
        let calendar = Calendar.current
        if date > now || calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if isYesterday(date, now) { return "Yesterday" }
        if calendar.isDate(date, equalTo: now, toGranularity: .month) { return "Earlier in " + date.formatted(.dateTime.month(.wide)) }
        return date.formatted(calendar.isDate(date, equalTo: now, toGranularity: .year) ? .dateTime.month(.wide) : .dateTime.month(.wide).year())
    }

    /// Those titles, by the first of the designs under each. The designs come newest first.
    static func headings(_ designs: [HomeDesign], now: Date = Date()) -> [URL: String] {
        var titles: [URL: String] = [:], last = ""
        for design in designs {
            let title = period(design.item.modified, now: now)
            if title != last { titles[design.id] = title }
            last = title
        }
        return titles
    }
}

// MARK: - Grid

struct DesignCard: View {
    let design: HomeDesign
    let isSelected: Bool
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HomeStage(isSelected: isSelected, isHovered: hovering) {
                HomePicture(design: design, frame: design.frames.first)
            }
            .aspectRatio(4 / 3, contentMode: .fit)
            VStack(alignment: .leading, spacing: 1) {
                Text(design.item.name).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                HomeDetail(design: design, frame: design.frames.first)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// A Figma file on its way in. Only the active job animates, so a batch of queued ones costs
/// no animation frames.
struct ImportCard: View {
    let job: DesignsLibrary.ImportJob
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HomeStage {
                ImportSweep(paused: reduceMotion || job.phase == .queued).opacity(job.phase == .queued ? 0.45 : 1)
            }
            .aspectRatio(4 / 3, contentMode: .fit)
            VStack(alignment: .leading, spacing: 1) {
                Text(job.name).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Text(job.phase.rawValue).font(.system(size: 12)).foregroundStyle(DS.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Rows

/// A name in the list beside the preview.
struct DesignListRow: View {
    let design: HomeDesign
    let isSelected: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: DS.md) {
            Text(design.item.name).font(.system(size: 13, weight: isSelected ? .medium : .regular)).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            if let agent = DesignsLibrary.shared.agents[design.item.url.path] {
                AgentLogo(agent: agent, size: 12).help("\(agent) is editing")
            } else {
                TimelineView(.everyMinute) { context in
                    Text(HomeDate.ago(design.item.modified, now: context.date).replacingOccurrences(of: " ago", with: ""))
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(isSelected ? DS.secondary : DS.tertiary)
                        .fixedSize()
                }
            }
        }
        .padding(.horizontal, DS.md)
        .frame(height: 32)
        .rowFill(selected: isSelected, hovering: hovering)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// A line of the index: a small picture, two lines of words, and something at the end.
struct IndexRow<Picture: View, Detail: View>: View {
    let title: String
    var date: Date?
    /// Under a heading with the day.
    var isGrouped = false
    var isSelected = false
    @ViewBuilder var picture: () -> Picture
    @ViewBuilder var detail: () -> Detail
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 14) {
            HomeStage(radius: DS.radiusMD) { picture() }.frame(width: 64, height: 48)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                detail()
            }
            Spacer(minLength: DS.lg)
            if let date {
                TimelineView(.everyMinute) { context in
                    let ago = HomeDate.ago(date, now: context.date)
                    Text(isGrouped && ago == "Yesterday" ? date.formatted(date: .omitted, time: .shortened) : ago)
                }
                .font(.system(size: 12).monospacedDigit()).foregroundStyle(DS.tertiary).fixedSize()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, DS.md)
        .background(RoundedRectangle(cornerRadius: DS.radiusLG, style: .continuous)
            .fill(isSelected ? Color.accentColor.opacity(0.14) : hovering ? Color.primary.opacity(0.04) : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Toolbar

enum HomeLayout: String, CaseIterable {
    case grid, preview, index

    var title: String {
        switch self {
        case .grid: "Grid"
        case .preview: "List and Preview"
        case .index: "Index"
        }
    }

    var icon: String {
        switch self {
        case .grid: "square.grid.2x2"
        case .preview: "sidebar.squares.leading"
        case .index: "list.bullet.rectangle"
        }
    }
}

/// The export sheet's sliding picker, with icons.
struct HomeLayoutPicker: View {
    @Binding var layout: HomeLayout
    @Namespace private var thumb

    var body: some View {
        HStack(spacing: 0) {
            ForEach(HomeLayout.allCases, id: \.self) { choice in
                let isOn = choice == layout
                Button { withAnimation(.snappy(duration: 0.22)) { layout = choice } } label: {
                    Image(icon: choice.icon)
                        .font(.system(size: 13))
                        .foregroundStyle(isOn ? Color.primary : DS.secondary)
                        .frame(width: 32, height: 26)
                        .background {
                            if isOn {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(DS.panel)
                                    .shadow(color: .black.opacity(0.1), radius: 1.5, y: 0.5)
                                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
                                    .matchedGeometryEffect(id: "thumb", in: thumb)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(choice.title)
                .accessibilityLabel(choice.title)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(DS.fieldFill))
    }
}
