import SwiftUI

/// Opens Home from anywhere (the Dock, closing the last design). SwiftUI hands out
/// `openWindow` only to views, so the windows that have one leave it here.
@MainActor
enum HomeWindow {
    static let id = "home"
    static var openAction: OpenWindowAction?

    static func show() {
        openAction?(id: id)
    }
}

/// Where Designer opens: what you last worked on, your projects, and every design in
/// ~/Documents/Designer.
struct HomeView: View {
    enum Place: Hashable {
        case home, all
        /// By its folder's path.
        case project(String)
    }

    enum Layout: String { case grid, list }

    /// What a name is being asked for.
    private enum Naming {
        case design(DesignsLibrary.Item)
        case project(DesignsLibrary.Project)
        /// A new project, and what to put in it.
        case newProject(moving: [URL])

        var title: String {
            switch self {
            case .design: "Rename Design"
            case .project: "Rename Project"
            case .newProject: "New Project"
            }
        }
    }

    @State private var library = DesignsLibrary.shared
    @State private var recents = RecentFrames.shared
    @State private var place: Place? = .home
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var query = ""
    @State private var selection: URL?
    @State private var naming: Naming?
    @State private var name = ""
    @State private var trashing: DesignsLibrary.Project?
    @State private var origins = ZoomOrigins()
    @AppStorage("homeLayout") private var layout = Layout.grid
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    private var project: DesignsLibrary.Project? {
        guard case .project(let id) = place else { return nil }
        return library.projects.first { $0.id == id }
    }

    private var search: String { query.trimmingCharacters(in: .whitespaces) }
    /// Home itself is always pictures.
    private var showsLayoutPicker: Bool { place != .home || !search.isEmpty }

    private var title: String {
        if !search.isEmpty { return "Search" }
        return switch place {
        case .all: "All Designs"
        case .project: project?.name ?? "Designer"
        default: "Home"
        }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            sidebar
                // Our own toggle, so it draws a Hugeicon; see ContentView for why it's set up this way.
                .toolbar(removing: .sidebarToggle)
                .toolbar {
                    ToolbarSpacer(.flexible)
                    ToolbarItem(placement: .automatic) { sidebarToggle }
                }
                .navigationSplitViewColumnWidth(min: 170, ideal: 200, max: 300)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
                .navigationTitle(title)
                .toolbar { toolbar }
        }
        .frame(minWidth: 780, minHeight: 460)
        .searchable(text: $query, placement: .toolbar, prompt: "Search")
        .onAppear {
            HomeWindow.openAction = openWindow
            library.start()
        }
        .onDisappear { library.pause() }
        .task { await library.followAgents() }
        .onChange(of: place) { selection = nil; query = "" }
        .onChange(of: library.projects) {
            // The project on show was thrown away or renamed in the Finder.
            if case .project = place, project == nil { place = .home }
        }
        .alert(naming?.title ?? "", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $name)
            Button(isNaming ? "Rename" : "Create") { finishNaming() }
            Button("Cancel", role: .cancel) { naming = nil }
        }
        .confirmationDialog("Move “\(trashing?.name ?? "")” to the Trash?",
                            isPresented: Binding(get: { trashing != nil }, set: { if !$0 { trashing = nil } }), presenting: trashing) { project in
            Button("Move to Trash", role: .destructive) { library.moveToTrash(project) }
        } message: { project in
            Text(project.designs.isEmpty ? "The project is empty." : "^[\(project.designs.count) design](inflect: true) will go with it.")
        }
    }

    private var sidebarToggle: some View {
        Button {
            withAnimation(.snappy) { columns = columns == .detailOnly ? .all : .detailOnly }
        } label: {
            Label("Sidebar", icon: "sidebar.leading")
        }
        .help("Toggle Sidebar (⌃⌘S)")
        .keyboardShortcut("s", modifiers: [.control, .command])
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if showsLayoutPicker {
            ToolbarItem(placement: .primaryAction) {
                Picker("Layout", selection: $layout) {
                    Label("Grid", icon: "square.grid.2x2").tag(Layout.grid)
                    Label("List", icon: "list.bullet").tag(Layout.list)
                }
                .pickerStyle(.segmented)
                .help("Show as grid or list")
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { FigmaImport.chooseAndOpen(into: project?.url) } label: {
                Label("Import Figma File", icon: "square.and.arrow.down")
            }
            .help("Import a Figma file (.fig)")
            Button { newDesign() } label: {
                Label("New Design", icon: "plus")
            }
            .help(project.map { "New design in \($0.name)" } ?? "New Design (⌘N)")
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        List(selection: $place) {
            Label("Home", icon: "house").tag(Place.home)
            Label("All Designs", icon: "square.grid.2x2")
                .badge(library.items.count)
                .tag(Place.all)
                .dropDestination(for: URL.self) { urls, _ in library.move(urls, to: nil) }
            Section {
                ForEach(library.projects) { project in
                    Label(project.name, icon: "folder")
                        .badge(project.designs.count)
                        .tag(Place.project(project.id))
                        .contextMenu { menu(for: project) }
                        .dropDestination(for: URL.self) { urls, _ in library.move(urls, to: project) }
                }
            } header: {
                HStack {
                    Text("Projects")
                    Spacer()
                    Button { ask(.newProject(moving: [])) } label: {
                        Image(icon: "plus").frame(width: 20, height: 20).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("New Project")
                    .accessibilityLabel("New Project")
                }
            }
        }
        .listStyle(.sidebar)
    }

    // MARK: Pages

    @ViewBuilder
    private var detail: some View {
        if !search.isEmpty {
            results
        } else if let project {
            if project.designs.isEmpty && library.imports.isEmpty {
                ContentUnavailableView {
                    Label("No designs in \(project.name)", icon: "folder")
                } description: {
                    Text("Start one here, or drag designs onto the project in the sidebar.")
                } actions: {
                    Button("New Design") { newDesign() }.buttonStyle(.borderedProminent)
                }
            } else {
                designs(project.designs, showsProject: false)
            }
        } else if library.didLoad && library.items.isEmpty && library.imports.isEmpty {
            empty
        } else if place == .all {
            designs(library.items, byDate: true)
        } else {
            home
        }
    }

    private var empty: some View {
        VStack(spacing: 28) {
            ContentUnavailableView("No designs yet", image: AppIcon.hugeicon(for: "square.dashed") ?? "",
                                   description: Text("Designs are saved in Documents ▸ Designer as you work."))
                .fixedSize(horizontal: false, vertical: true)
            NewDesignRow { newDesign($0) }.frame(maxWidth: 720)
        }
        .padding(32)
    }

    private var home: some View {
        let frames = recents.resolved(in: library.items)
        // An open design may have been edited since its file was saved.
        let unsaved = frames.first.flatMap { f in f.entry.edited > (library.items.first?.modified ?? .distantPast) ? f.item : nil }
        let latest = unsaved ?? library.items.first
        let latestFrame = frames.first { $0.item == latest }?.entry
        let others = frames.filter { $0.entry != latestFrame }.prefix(5)
        return page {
            if let latest {
                HeroCard(item: latest, edited: max(latest.modified, latestFrame?.edited ?? .distantPast), frame: latestFrame, origin: origins["hero"]) { open(latest, frame: latestFrame, from: "hero") }
                    .contextMenu { menu(for: latest) }
            }
            if !others.isEmpty {
                section("Last edited frames") {
                    FrameRow(frames: Array(others), origins: origins) { entry, item in open(item, frame: entry, from: entry.id) }
                }
            }
            section("New") { NewDesignRow { newDesign($0) } }
            if !library.projects.isEmpty {
                section("Projects") { projectGrid(library.projects.sorted { ($0.designs.first?.modified ?? .distantPast) > ($1.designs.first?.modified ?? .distantPast) }) }
            }
            section("Recent designs") {
                grid(Array(library.items.prefix(8)), imports: true)
            } accessory: {
                if library.items.count > 8 {
                    Button("Show all \(library.items.count)") { place = .all }.buttonStyle(.link).font(DS.bodyFont)
                }
            }
        }
    }

    @ViewBuilder
    private var results: some View {
        let projects = library.projects.filter { $0.name.localizedStandardContains(search) }
        let found = library.items.filter { $0.name.localizedStandardContains(search) || $0.projectName.localizedStandardContains(search) }
        if projects.isEmpty && found.isEmpty {
            ContentUnavailableView.search(text: search)
        } else if layout == .list {
            table(found)
        } else {
            page {
                if !projects.isEmpty { section("Projects") { projectGrid(projects) } }
                if !found.isEmpty { section("Designs", count: found.count) { grid(found) } }
            }
        }
    }

    @ViewBuilder
    private func designs(_ items: [DesignsLibrary.Item], byDate: Bool = false, showsProject: Bool = true) -> some View {
        if layout == .list && library.imports.isEmpty {
            table(items, showsProject: showsProject)
        } else {
            page {
                if !library.imports.isEmpty { grid([], imports: true) }
                if byDate {
                    ForEach(HomeDate.periods(items), id: \.period) { group in
                        section(group.period.rawValue, count: group.items.count) { grid(group.items, showsProject: showsProject) }
                    }
                } else {
                    grid(items, showsProject: showsProject)
                }
            }
        }
    }

    private func page<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 32, content: content)
                .padding(.horizontal, 32)
                .padding(.top, 20)
                .padding(.bottom, 44)
                .background {
                    // Clicking beside the cards lets go of the selection.
                    Color.clear.contentShape(Rectangle()).onTapGesture { selection = nil }
                }
        }
        // A page of its own, so each starts at the top.
        .id(search.isEmpty ? place : nil)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.return) {
            guard let item = selected else { return .ignored }
            open(item, from: item.id)
            return .handled
        }
        .onDeleteCommand {
            guard let item = selected else { return }
            library.moveToTrash(item)
            selection = nil
        }
    }

    private var selected: DesignsLibrary.Item? { selection.flatMap { url in library.items.first { $0.url == url } } }

    private func section<Content: View, Accessory: View>(_ title: String, count: Int? = nil, @ViewBuilder content: () -> Content,
                                                         @ViewBuilder accessory: () -> Accessory = { EmptyView() }) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(title).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                if let count { Text("\(count)").font(.system(size: 13)).foregroundStyle(DS.secondary).monospacedDigit() }
                Spacer()
                accessory()
            }
            content()
        }
    }

    // MARK: Designs

    private static let columns = [GridItem(.adaptive(minimum: 210, maximum: 340), spacing: 20, alignment: .top)]

    private func grid(_ items: [DesignsLibrary.Item], imports: Bool = false, showsProject: Bool = true) -> some View {
        LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 24) {
            if imports { ForEach(library.imports) { ImportCard(job: $0) } }
            ForEach(items) { item in
                DesignCard(item: item, isSelected: selection == item.url, showsProject: showsProject, origin: origins[item.id])
                    .onTapGesture(count: 2) { open(item, from: item.id) }
                    .simultaneousGesture(TapGesture().onEnded { selection = item.url })
                    .draggable(item.url)
                    .contextMenu { menu(for: item) }
                    .accessibilityAction { open(item, from: item.id) }
            }
        }
    }

    private func projectGrid(_ projects: [DesignsLibrary.Project]) -> some View {
        LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 24) {
            ForEach(projects) { project in
                Button { query = ""; place = .project(project.id) } label: { ProjectCard(project: project) }
                    .buttonStyle(.plain)
                    .contextMenu { menu(for: project) }
                    .dropDestination(for: URL.self) { urls, _ in library.move(urls, to: project) }
            }
        }
    }

    private func table(_ items: [DesignsLibrary.Item], showsProject: Bool = true) -> some View {
        Table(items, selection: $selection) {
            TableColumn("Name") { item in
                HStack(spacing: 10) {
                    HomeTile(radius: 5) { DesignCover(item: item) }.frame(width: 48)
                    Text(item.name).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    if library.opening == item.url { ProgressView().controlSize(.mini) }
                    if let agent = library.agents[item.url.path] { AgentLogo(agent: agent, size: 13).help("\(agent) is editing") }
                }
                .padding(.vertical, 3)
                .draggable(item.url)
            }
            .width(min: 200, ideal: 380)
            if showsProject {
                TableColumn("Project") { item in Text(item.project == nil ? "–" : item.projectName).foregroundStyle(DS.secondary).lineLimit(1) }
                    .width(min: 80, ideal: 160)
            }
            TableColumn("Edited") { item in
                TimelineView(.everyMinute) { Text(HomeDate.ago(item.modified, now: $0.date)).foregroundStyle(DS.secondary).monospacedDigit() }
            }
            .width(min: 80, ideal: 110)
        }
        .contextMenu(forSelectionType: URL.self) { urls in
            if let item = items.first(where: { urls.contains($0.url) }) { menu(for: item) }
        } primaryAction: { urls in
            if let item = items.first(where: { urls.contains($0.url) }) { open(item, from: item.id) }
        }
        .onDeleteCommand {
            guard let item = selected else { return }
            library.moveToTrash(item)
            selection = nil
        }
    }

    // MARK: Menus

    @ViewBuilder
    private func menu(for item: DesignsLibrary.Item) -> some View {
        Button("Open") { open(item, from: item.id) }
        Divider()
        Menu("Move to Project") {
            ForEach(library.projects) { project in
                Button(project.name) { library.move([item.url], to: project) }.disabled(project.id == item.project?.path)
            }
            if !library.projects.isEmpty { Divider() }
            Button("New Project…") { ask(.newProject(moving: [item.url])) }
            if item.project != nil { Button("Remove from \(item.projectName)") { library.move([item.url], to: nil) } }
        }
        Button("Rename…") { ask(.design(item)) }
        Button("Duplicate") { library.duplicate(item) }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
        Divider()
        Button("Move to Trash", role: .destructive) { library.moveToTrash(item) }
    }

    @ViewBuilder
    private func menu(for project: DesignsLibrary.Project) -> some View {
        Button("New Design") { newDesign(in: project) }
        Divider()
        Button("Rename…") { ask(.project(project)) }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([project.url]) }
        Divider()
        Button("Move to Trash…", role: .destructive) { trashing = project }
    }

    // MARK: Naming

    private var isNaming: Bool { if case .newProject = naming { false } else { true } }

    private func ask(_ what: Naming) {
        name = switch what {
        case .design(let item): item.name
        case .project(let project): project.name
        case .newProject: ""
        }
        naming = what
    }

    private func finishNaming() {
        switch naming {
        case .design(let item): library.rename(item, to: name)
        case .project(let project):
            let isShown = place == .project(project.id)
            if let renamed = library.rename(project, to: name), isShown { place = .project(renamed.id) }
        case .newProject(let urls):
            guard let project = library.newProject(named: name) else { break }
            if urls.isEmpty { place = .project(project.id) } else { library.move(urls, to: project) }
        case nil: break
        }
        naming = nil
    }

    // MARK: Opening

    /// Opening a design hands over to its window; Home comes back when the last design closes.
    private func open(_ item: DesignsLibrary.Item, frame: RecentFrames.Entry? = nil, from origin: AnyHashable) {
        let picture = frame.flatMap { recents.cached($0) } ?? library.recentCover(item)
        Task {
            guard let window = await library.open(item, frame: frame?.frame) else { return }
            HomeZoom.run(picture, from: origins[origin].rect, into: window)
            dismissWindow(id: HomeWindow.id)
        }
    }

    private func newDesign(_ preset: FramePreset? = nil, in other: DesignsLibrary.Project? = nil) {
        let project = other ?? project
        Task {
            await library.newDesign(in: project, with: preset)
            dismissWindow(id: HomeWindow.id)
        }
    }
}

/// Where each card on show is, by what it stands for.
@MainActor
final class ZoomOrigins {
    private var all: [AnyHashable: ZoomOrigin] = [:]

    subscript(id: some Hashable) -> ZoomOrigin {
        if let known = all[AnyHashable(id)] { return known }
        let new = ZoomOrigin()
        all[AnyHashable(id)] = new
        return new
    }
}

/// The design to go on with, at the frame it was left at.
private struct HeroCard: View {
    let item: DesignsLibrary.Item
    let edited: Date
    let frame: RecentFrames.Entry?
    /// The picture is never wider than its own shape, which would cut off its top.
    private static let height: CGFloat = 320
    let origin: ZoomOrigin
    let action: () -> Void

    var body: some View {
        let library = DesignsLibrary.shared
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        Button(action: action) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Continue").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Text(item.name).font(.system(size: 28, weight: .semibold)).lineLimit(2).padding(.bottom, 6)
                    if let frame {
                        Text("\(frame.page), \(frame.name)").font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    TimelineView(.everyMinute) { context in
                        Text(library.agents[item.url.path].map { "\($0) is editing now" } ?? HomeDate.edited(edited, now: context.date))
                            .font(.system(size: 13)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .padding(.top, 2)
                    Text("Open Design")
                        .font(.system(size: 12.5, weight: .medium))
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background(Color.primary.opacity(0.1), in: Capsule())
                        .padding(.top, 18)
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
                picture
                    .overlay { if library.opening == item.url { OpeningVeil() } }
                    .background(ZoomAnchor(origin: origin))
                    .containerRelativeFrame(.horizontal) { width, _ in min(width * 0.48, Self.height * DesignPicture.aspect) }
            }
            .frame(height: Self.height)
            .background {
                // The picture's own colours, far out of focus, under the text.
                picture.overlay(.thickMaterial)
            }
            .clipShape(shape)
            .overlay { shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 1) }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Continue \(item.name)")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, action)
    }

    @ViewBuilder
    private var picture: some View {
        if let frame { FrameCover(entry: frame, item: item).id(frame.id) } else { DesignCover(item: item).id(item.id) }
    }
}

/// One row, however wide the window: five frames, or as many as fit.
private struct FrameRow: View {
    let frames: [(entry: RecentFrames.Entry, item: DesignsLibrary.Item)]
    let origins: ZoomOrigins
    let open: (RecentFrames.Entry, DesignsLibrary.Item) -> Void
    @State private var width: CGFloat = 0

    var body: some View {
        let fit = width < 640 ? 3 : width < 820 ? 4 : 5
        HStack(alignment: .top, spacing: 16) {
            ForEach(frames.prefix(fit), id: \.entry.id) { frame in
                Button { open(frame.entry, frame.item) } label: {
                    VStack(alignment: .leading, spacing: 9) {
                        HomeTile { FrameCover(entry: frame.entry, item: frame.item) }
                            .background(ZoomAnchor(origin: origins[frame.entry.id]))
                        HomeCaption(title: frame.entry.name, detail: Text(frame.item.name))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(frame.entry.name) in \(frame.item.name)")
            }
            // The tiles keep the size they have in a full row.
            ForEach(0..<max(0, fit - frames.count), id: \.self) { _ in Color.clear.frame(height: 1) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

/// Starts a design with nothing, or with a frame of a common size.
private struct NewDesignRow: View {
    let start: (FramePreset?) -> Void

    private struct Choice: Identifiable {
        let title: String
        let size: CGSize
        var radius: CGFloat = 3
        var preset: FramePreset?
        var id: String { title }
    }

    private static let choices = [
        Choice(title: "Blank", size: CGSize(width: 22, height: 22)),
        Choice(title: "Phone", size: CGSize(width: 13, height: 27), radius: 3.5, preset: named("iPhone 17 Pro")),
        Choice(title: "Desktop", size: CGSize(width: 34, height: 23), preset: named("Desktop")),
        Choice(title: "Tablet", size: CGSize(width: 20, height: 28), preset: named("iPad Pro 11\"")),
        Choice(title: "Icon", size: CGSize(width: 23, height: 23), radius: 6, preset: FramePreset(name: "Icon", size: CGSize(width: 1024, height: 1024), symbol: "app")),
        Choice(title: "Social", size: CGSize(width: 21, height: 26), preset: named("Instagram Post")),
    ]

    private static func named(_ name: String) -> FramePreset? { framePresets.flatMap(\.1).first { $0.name == name } }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { ForEach(Self.choices) { button($0) } }
            Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow { ForEach(Self.choices.prefix(3)) { button($0) } }
                GridRow { ForEach(Self.choices.suffix(3)) { button($0) } }
            }
        }
    }

    private func button(_ choice: Choice) -> some View {
        Button { start(choice.preset) } label: {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: choice.radius, style: .continuous)
                    .strokeBorder(DS.secondary, style: StrokeStyle(lineWidth: 1.25, dash: choice.preset == nil ? [3, 2.5] : []))
                    .frame(width: choice.size.width, height: choice.size.height)
                Text(choice.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1).fixedSize()
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(DS.fieldFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(choice.preset.map { "New design with a \($0.name) frame, \(Int($0.size.width)) × \(Int($0.size.height))" } ?? "New empty design")
    }
}
