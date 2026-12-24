import AppKit
import Foundation
import Testing
@testable import DesignerRendering

@Suite(.serialized)
struct HomeTests {
    /// A folder of its own for each test, removed afterwards.
    private final class Place {
        let root = FileManager.default.temporaryDirectory.appending(path: "DesignerHome-\(UUID().uuidString)", directoryHint: .isDirectory).standardizedFileURL
        var designs: URL { root.appending(path: "Designs", directoryHint: .isDirectory) }
        let recents: RecentFrames
        let library: DesignsLibrary

        init() throws {
            recents = RecentFrames(folder: root.appending(path: "Recent"))
            library = DesignsLibrary(root: root.appending(path: "Designs", directoryHint: .isDirectory),
                                     covers: DesignCovers(folder: root.appending(path: "Covers")), recents: recents)
            try FileManager.default.createDirectory(at: designs, withIntermediateDirectories: true)
        }

        @discardableResult
        func add(_ path: String, _ doc: DesignDocument = DesignDocument(), age: TimeInterval = 0) throws -> URL {
            let url = designs.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try DesignPackage(doc).writeNew(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: url.path)
            return url
        }

        func item(_ name: String) throws -> DesignsLibrary.Item { try #require(library.items.first { $0.name == name }) }
        deinit { try? FileManager.default.removeItem(at: root) }
    }

    private func document(_ rects: [CGRect], color: RGBA = RGBA(hex: "FF0000")!) -> (doc: DesignDocument, ids: [UUID]) {
        var doc = DesignDocument()
        var ids: [UUID] = []
        for rect in rects {
            var n = Node(kind: .frame, name: "Frame \(ids.count + 1)", rect: rect)
            n.fills = [Paint(color)]
            doc.insert(n, parent: nil, pageIndex: 0)
            ids.append(n.id)
        }
        return (doc, ids)
    }

    private func pixel(_ image: CGImage, _ x: CGFloat, _ y: CGFloat) -> (r: Double, g: Double, b: Double) {
        let c = NSBitmapImageRep(cgImage: image).colorAt(x: Int(x * CGFloat(image.width - 1)), y: Int(y * CGFloat(image.height - 1)))!.usingColorSpace(.sRGB)!
        return (c.redComponent, c.greenComponent, c.blueComponent)
    }

    // MARK: Folder

    @Test func everyDesignIsListedNewestFirst() async throws {
        let place = try Place()
        try place.add("Loose.design", age: 50)
        try place.add("Work/Landing.design", age: 10)
        try place.add("Work/Old/Archive.design", age: 90)
        try Data([1]).write(to: place.designs.appending(path: "a.png"))
        await place.library.refresh()
        #expect(place.library.items.map(\.name) == ["Landing", "Loose", "Archive"])
    }

    @Test func renamingKeepsTheFrameItWasLeftAt() async throws {
        let place = try Place()
        let url = try place.add("Work/Card.design")
        try place.add("Work/Shop.design", age: 5)
        await place.library.refresh()
        place.recents.record(.init(frame: UUID(), name: "A", page: "P", path: url.path, edited: Date()), image: nil)
        place.library.rename(try place.item("Card"), to: " Shop ")
        await place.library.refresh()
        // Nothing is overwritten, and it stays in its folder.
        #expect(Set(place.library.items.map(\.name)) == ["Shop", "Shop 2"])
        let renamed = try place.item("Shop 2")
        #expect(renamed.url.path == place.designs.appending(path: "Work/Shop 2.design").path)
        #expect(place.recents.byDesign(place.library.items)[renamed.url]?.map(\.name) == ["A"])
        place.library.rename(renamed, to: " .. ")
        await place.library.refresh()
        #expect(try place.item("Shop 2") == renamed)
    }

    @Test func designsAreGroupedByDay() throws {
        let now = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 1)))
        func design(_ hours: Double) -> HomeDesign {
            HomeDesign(item: .init(url: URL(filePath: "/\(hours).design"), name: "\(hours)", modified: now.addingTimeInterval(-hours * 3600)))
        }
        let designs = [0.5, 3, 4, 30, 24 * 40, 24 * 400].map(design)
        let headings = HomeDate.headings(designs, now: now)
        #expect(designs.map { headings[$0.id] } == ["Today", "Yesterday", nil, "Earlier in December", "November", "November 2025"])
        #expect(HomeDate.ago(now.addingTimeInterval(-3 * 3600), now: now) == "3h ago")
        #expect(HomeDate.ago(now.addingTimeInterval(-10 * 3600), now: now) == "Yesterday")
    }

    @Test func theWatcherSeesInsideFolders() async throws {
        let place = try Place()
        try place.add("Work/One.design")
        var bursts = 0
        let watcher = try #require(FolderWatcher(place.designs) { bursts += 1 })
        try await Task.sleep(for: .milliseconds(700))
        bursts = 0
        try place.add("Work/Two.design")
        for _ in 0..<50 where bursts == 0 { try await Task.sleep(for: .milliseconds(100)) }
        #expect(bursts > 0)
        withExtendedLifetime(watcher) {}
    }

    // MARK: Pictures

    @Test func coversFollowTheDesignAndStayBounded() async throws {
        let place = try Place()
        let url = try place.add("A.design", document([CGRect(x: 0, y: 0, width: 800, height: 500)]).doc, age: 100)
        await place.library.refresh()
        let first = try #require(await place.library.cover(try place.item("A"), .tile))
        #expect(first.width == 560 && first.height == 350)
        #expect(pixel(first, 0.5, 0.5).r > 0.9 && pixel(first, 0.5, 0.5).g < 0.3)
        try FileManager.default.removeItem(at: url)
        try place.add("A.design", document([CGRect(x: 0, y: 0, width: 800, height: 500)], color: RGBA(hex: "0000FF")!).doc)
        await place.library.refresh()
        let second = try #require(await place.library.cover(try place.item("A"), .tile))
        #expect(pixel(second, 0.5, 0.5).b > 0.9)

        // Room for two: going through ten keeps no more than that.
        let small = DesignCovers(folder: place.root.appending(path: "Covers"), memoryLimit: first.bytesPerRow * first.height * 2)
        var paths: [String] = []
        for i in 0..<10 {
            let url = try place.add("Many/\(i).design", document([CGRect(x: 0, y: 0, width: 400, height: 250)]).doc)
            paths.append(url.path)
            let key = DesignCovers.Key(path: url.path, modified: Date(timeIntervalSince1970: 1))
            let made = await small.cover(key, .tile) { nil }
            #expect(made != nil)
        }
        #expect(paths.filter { small.recent($0, .tile) != nil }.count <= 2)
    }

    @Test func picturesAreTheFrameAndNothingElse() throws {
        // Red above, blue below the first screenful.
        var (doc, ids) = document([CGRect(x: 100, y: 100, width: 400, height: 4000), CGRect(x: 5000, y: 0, width: 24, height: 24), CGRect(x: 6000, y: 0, width: 300, height: 600)])
        var low = Node(kind: .rectangle, name: "Low", rect: CGRect(x: 100, y: 1200, width: 400, height: 2800))
        low.fills = [Paint(RGBA(hex: "0000FF")!)]
        doc.insert(low, parent: ids[0], pageIndex: 0)
        let tall = try #require(DesignPicture.frame(ids[0], on: doc.pages[0], in: doc))
        #expect(tall.height == 1400 && abs(CGFloat(tall.height) / CGFloat(tall.width) - DesignPicture.tallest) < 0.01)
        for y in [0.01, 0.5, 0.98] { #expect(pixel(tall, 0.5, y).r > 0.9 && pixel(tall, 0.5, y).b < 0.3) }
        let icon = try #require(DesignPicture.frame(ids[1], on: doc.pages[0], in: doc))
        #expect(icon.width == icon.height && icon.width == 960)
        for at in [0.02, 0.98] { #expect(pixel(icon, at, at).g < 0.3) }
        // Round corners stay clear, also in the file.
        doc.nodes[ids[2]]?.cornerRadius = 60
        let phone = try #require(DesignPicture.frame(ids[2], on: doc.pages[0], in: doc))
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).heic")
        defer { try? FileManager.default.removeItem(at: url) }
        DesignPicture.write(phone, to: url)
        let read = try #require(DesignPicture.read(url, .tile))
        #expect(read.width == 280 && read.height == 560)
        let bitmap = NSBitmapImageRep(cgImage: read)
        #expect(try #require(bitmap.colorAt(x: 1, y: 1)).alphaComponent < 0.1)
        #expect(try #require(bitmap.colorAt(x: 140, y: 280)).alphaComponent > 0.9)
        // Without a fill, it is seen on its page.
        doc.nodes[ids[2]]?.fills = []
        #expect(pixel(try #require(DesignPicture.frame(ids[2], on: doc.pages[0], in: doc)), 0.5, 0.5).g > 0.9)
    }

    @Test func aDesignIsShownByItsFirstProperFrame() throws {
        let many = document([CGRect(x: 0, y: -900, width: 210, height: 210)] + (0..<200).map { CGRect(x: CGFloat($0 % 20) * 900, y: CGFloat($0 / 20) * 600, width: 800, height: 500) }).doc
        let image = try #require(DesignPicture.cover(of: many))
        #expect(image.width == 1400 && image.height == 875)
        #expect(pixel(image, 0.02, 0.02).g < 0.3)
        // Only small things: all of them together.
        let icons = document([CGRect(x: 0, y: 0, width: 24, height: 24), CGRect(x: 48, y: 0, width: 24, height: 24)]).doc
        let both = try #require(DesignPicture.cover(of: icons))
        #expect(pixel(both, 0.5, 0.5).g > 0.9 && pixel(both, 0.2, 0.5).g < 0.3 && pixel(both, 0.8, 0.5).g < 0.3)
        #expect(DesignPicture.cover(of: DesignDocument()) == nil)
    }

    // MARK: Recent frames

    @Test func editsAreTracedToTheirFrames() throws {
        let (doc, ids) = document([CGRect(x: 0, y: 0, width: 400, height: 400), CGRect(x: 600, y: 0, width: 400, height: 400)])
        var new = doc
        var child = Node(kind: .rectangle, name: "In", rect: CGRect(x: 10, y: 10, width: 20, height: 20))
        new.insert(child, parent: ids[1], pageIndex: 0)
        #expect(FrameTracker.frames(changedFrom: doc, to: new) == [ids[1]])
        #expect(FrameTracker.frames(changedFrom: new, to: doc) == [ids[1]])
        #expect(FrameTracker.frames(changedFrom: doc, to: doc).isEmpty)
        // Loose layers aren't in a frame.
        child.id = UUID()
        var loose = doc
        loose.insert(child, parent: nil, pageIndex: 0)
        #expect(FrameTracker.frames(changedFrom: doc, to: loose).isEmpty)
    }

    @Test func recentFramesAreFewAndSurviveARestart() async throws {
        let place = try Place()
        let made = document([CGRect(x: 0, y: 0, width: 400, height: 400)])
        let url = try place.add("Work/A.design", made.doc)
        await place.library.refresh()
        for i in 0..<30 {
            place.recents.record(.init(frame: UUID(), name: "\(i)", page: "P", path: url.path, edited: Date(timeIntervalSinceNow: Double(i) - 100)), image: nil)
        }
        #expect(place.recents.entries.map(\.name) == ["29", "28", "27", "26"])

        // Noted while quitting, so without a picture: drawn when Home asks.
        place.recents.record(.init(frame: made.ids[0], name: "Real", page: "P", path: url.path, edited: Date()), image: nil)
        let again = RecentFrames(folder: place.recents.folder)
        let item = try place.item("A")
        let entry = try #require(again.byDesign(place.library.items)[item.url]?.first)
        #expect(entry.name == "Real" && entry.picture == nil)
        #expect(await again.image(entry, of: item, .tile) != nil)
        #expect(again.entries.first?.picture != nil)

        // Moved in the Finder.
        try FileManager.default.moveItem(at: url, to: place.designs.appending(path: "A.design"))
        await place.library.refresh()
        #expect(again.byDesign(place.library.items)[try place.item("A").url]?.count == 4)
        // Only the real frame is in the design.
        again.keep(only: { made.doc.nodes.contains($0) }, in: url)
        #expect(again.entries.map(\.name) == ["Real"])
        again.forget(url)
        #expect(again.entries.isEmpty)
        for i in 0..<700 {
            again.record(.init(frame: UUID(), name: "", page: "", path: "/\(i).design", edited: Date(timeIntervalSinceNow: Double(i))), image: nil)
        }
        #expect(again.entries.count == RecentFrames.limit)
    }

    // MARK: Deep designs

    /// Three nested background blurs a dozen groups apart used to end the app when drawn on a
    /// background thread, as exports and an agent's screenshots are.
    @Test func deeplyNestedBlursDrawInTheBackground() async throws {
        var doc = DesignDocument()
        var parent: UUID?
        for i in 0..<120 {
            var n = Node(kind: i % 3 == 0 ? .frame : .group, name: "\(i)", rect: CGRect(x: 0, y: 0, width: 300, height: 300))
            if i % 3 == 0 { n.fills = [Paint(RGBA(hex: "FF0000")!)] }
            if [20, 50, 80].contains(i) { n.backgroundBlur = Blur(radius: 4) }
            doc.insert(n, parent: parent, pageIndex: 0)
            parent = n.id
        }
        let root = doc.pages[0].rootIDs
        let image = await Task.detached { [doc] in Exporter.image(ids: root, document: doc, scale: 0.5) }.value
        #expect(image?.width == 150)
        let pdf = await Task.detached { [doc] in Exporter.data(ids: root, document: doc, format: .pdf, scale: 1) }.value
        #expect(pdf != nil)
        let cover = await Task.detached { [doc] in DesignPicture.cover(of: doc) }.value
        #expect(cover != nil)
    }
}
