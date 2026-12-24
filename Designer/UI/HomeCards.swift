import SwiftUI

/// Home's picture shape: rounded, with a hairline that keeps light pictures off a light window.
struct HomeTile<Content: View>: View {
    var isSelected = false
    var radius: CGFloat = 12
    @ViewBuilder var content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Color(nsColor: .quaternarySystemFill)
            .aspectRatio(DesignPicture.aspect, contentMode: .fit)
            .overlay { content() }
            .clipShape(shape)
            .overlay { shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 1) }
            .overlay {
                // Drawn 4pt outside the tile (2pt ring, 2pt gap) without changing the layout, with a
                // radius that stays concentric with the tile's corners.
                if isSelected {
                    RoundedRectangle(cornerRadius: radius + 4, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .padding(-4)
                }
            }
    }
}

/// A picture filling whatever space it gets.
struct FillPicture: View {
    let image: CGImage?

    var body: some View {
        Color.clear.overlay {
            if let image {
                Image(decorative: image, scale: 2)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .transition(.opacity)
            }
        }
        .clipped()
    }
}

/// The cover of a design, asked for when it comes on screen.
struct DesignCover: View {
    let item: DesignsLibrary.Item
    @State private var image: CGImage?

    var body: some View {
        // The last one seen stays up while a newer one is drawn, so nothing flashes.
        FillPicture(image: image ?? DesignsLibrary.shared.recentCover(item))
            .task(id: item.key) {
                let new = await DesignsLibrary.shared.cover(item)
                guard !Task.isCancelled, let new else { return }
                withAnimation(.easeOut(duration: 0.15)) { image = new }
            }
    }
}

struct FrameCover: View {
    let entry: RecentFrames.Entry
    let item: DesignsLibrary.Item
    @State private var image: CGImage?

    var body: some View {
        FillPicture(image: image ?? RecentFrames.shared.cached(entry))
            .task(id: entry) {
                let new = await RecentFrames.shared.image(entry, of: item)
                guard !Task.isCancelled, let new else { return }
                withAnimation(.easeOut(duration: 0.15)) { image = new }
            }
    }
}

/// The lines under a tile.
struct HomeCaption: View {
    let title: String
    let detail: Text

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
            detail
                .font(.system(size: 11.5))
                .foregroundStyle(DS.secondary)
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A design: its cover, its name, and when it was last edited.
struct DesignCard: View {
    let item: DesignsLibrary.Item
    var isSelected = false
    var showsProject = true
    let origin: ZoomOrigin

    var body: some View {
        let library = DesignsLibrary.shared
        VStack(alignment: .leading, spacing: 9) {
            HomeTile(isSelected: isSelected) {
                DesignCover(item: item)
                    .overlay(alignment: .bottomLeading) {
                        if let agent = library.agents[item.url.path] { AgentBadge(name: agent).padding(8) }
                    }
                    .overlay { if library.opening == item.url { OpeningVeil() } }
            }
            .background(ZoomAnchor(origin: origin))
            TimelineView(.everyMinute) { context in
                HomeCaption(title: item.name, detail: Text(verbatim: HomeDate.edited(item.modified, now: context.date)
                    + (showsProject && item.project != nil ? "  ·  \(item.projectName)" : "")))
            }
        }
        .contentShape(Rectangle())
        .help(item.url.path)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Shows when a design takes long enough to open that a click could seem lost.
struct OpeningVeil: View {
    @State private var isLate = false

    var body: some View {
        ZStack {
            if isLate {
                Rectangle().fill(.ultraThinMaterial)
                ProgressView().controlSize(.small)
            }
        }
        .task {
            try? await Task.sleep(for: .milliseconds(300))
            withAnimation(.easeOut(duration: 0.15)) { isLate = !Task.isCancelled }
        }
    }
}

struct AgentBadge: View {
    let name: String

    var body: some View {
        HStack(spacing: 5) {
            AgentLogo(agent: name, size: 12)
            Text("\(name) is editing").font(.system(size: 11, weight: .medium))
        }
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(.regularMaterial, in: Capsule())
    }
}

/// A project: its three latest designs side by side.
struct ProjectCard: View {
    let project: DesignsLibrary.Project

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HomeTile {
                GeometryReader { space in
                    let gap: CGFloat = 2, designs = Array(project.designs.prefix(3))
                    let wide = designs.count == 3 ? (space.size.width - gap) * 0.64 : (space.size.width - gap) / 2
                    switch designs.count {
                    case 0:
                        Image(icon: "folder")
                            .font(.system(size: 26, weight: .light))
                            .foregroundStyle(DS.tertiary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    case 1:
                        DesignCover(item: designs[0])
                    default:
                        HStack(spacing: gap) {
                            DesignCover(item: designs[0]).frame(width: wide)
                            VStack(spacing: gap) { ForEach(designs.dropFirst()) { DesignCover(item: $0) } }
                        }
                    }
                }
            }
            TimelineView(.everyMinute) { context in
                HomeCaption(title: project.name, detail: detail(now: context.date))
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func detail(now: Date) -> Text {
        guard let last = project.designs.first else { return Text("No designs yet") }
        return Text("^[\(project.designs.count) design](inflect: true)  ·  \(HomeDate.ago(last.modified, now: now))")
    }
}

enum HomeDate {
    static func edited(_ date: Date, now: Date) -> String { "Edited " + ago(date, now: now) }

    /// "just now", "3m ago", "2h ago", "yesterday", then a date.
    static func ago(_ date: Date, now: Date) -> String {
        let seconds = now.timeIntervalSince(date)
        switch seconds {
        case ..<60: return "just now"
        case ..<3600: return "\(Int(seconds / 60))m ago"
        case ..<86_400: return "\(Int(seconds / 3600))h ago"
        default:
            if Calendar.current.isDateInYesterday(date) { return "yesterday" }
            if seconds < 7 * 86_400 { return "\(Int(seconds / 86_400))d ago" }
            let sameYear = Calendar.current.isDate(date, equalTo: now, toGranularity: .year)
            return date.formatted(sameYear ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year())
        }
    }

    enum Period: String, CaseIterable, Identifiable {
        case week = "This week", month = "This month", quarter = "Last three months", older = "Older"
        var id: String { rawValue }
    }

    /// Items by how long ago they were edited, leaving out periods without any.
    static func periods(_ items: [DesignsLibrary.Item], now: Date = Date()) -> [(period: Period, items: [DesignsLibrary.Item])] {
        let groups = Dictionary(grouping: items) { item -> Period in
            switch now.timeIntervalSince(item.modified) / 86_400 {
            case ..<7: .week
            case ..<30: .month
            case ..<91: .quarter
            default: .older
            }
        }
        return Period.allCases.compactMap { p in groups[p].map { (p, $0) } }
    }
}

/// A quiet dot display in the same footprint as a finished preview. Only the
/// active job animates, so a batch of queued designs costs no animation frames.
struct ImportCard: View {
    let job: DesignsLibrary.ImportJob
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let paused = reduceMotion || job.phase == .queued
        VStack(alignment: .leading, spacing: 9) {
            Color(white: colorScheme == .dark ? 22 / 255 : 248 / 255)
                .aspectRatio(16 / 10, contentMode: .fit)
                .overlay {
                    ImportSweep(paused: paused)
                        .opacity(job.phase == .queued ? 0.45 : 1)
                }
                .clipShape(shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
            VStack(alignment: .leading, spacing: 2) {
                Text(job.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(job.phase.rawValue)
                    .font(.system(size: 11.5))
                    .foregroundStyle(DS.secondary)
            }
            .padding(.horizontal, 2)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(job.name)
        .accessibilityValue(job.phase.rawValue)
    }
}
