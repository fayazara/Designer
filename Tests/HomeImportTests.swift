import Foundation
import Testing
@testable import DesignerRendering

struct HomeImportTests {
    @Test func pendingCardsFollowQueueAndUseDestinationNames() throws {
        let library = DesignsLibrary()
        let a = URL(fileURLWithPath: "/tmp/First.fig")
        let b = URL(fileURLWithPath: "/tmp/Second.fig")
        #expect(library.enqueueImport(a))
        #expect(!library.enqueueImport(a))
        #expect(library.enqueueImport(b))
        #expect(library.imports.map(\.name) == ["First", "Second"])
        library.updateImport(a, phase: .importing, target: URL(fileURLWithPath: "/tmp/First 2.design"))
        #expect(library.imports.map(\.phase) == [.importing, .queued])
        library.updateImport(a, phase: .saving)
        library.updateImport(a, phase: .opening)
        #expect(library.imports.first?.name == "First 2")
        library.finishImport(a)
        #expect(library.imports.map(\.id) == [b])
        library.finishImport(b)
        #expect(library.imports.isEmpty)
        #expect(library.enqueueImport(b))
    }
}
