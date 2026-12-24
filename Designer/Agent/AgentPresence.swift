import Foundation
import Observation

/// Which agents are working in a document right now, and on what.
@Observable
final class AgentPresence {
    struct Worker: Equatable, Identifiable {
        let id: UUID
        let name: String
    }

    /// Agents think between calls, so one stays for a while after its last. Long enough that it
    /// doesn't blink through a normal run, short enough to be true.
    @ObservationIgnored var linger = Duration.seconds(12)
    /// A closed connection is often reopened at once.
    @ObservationIgnored var farewell = Duration.seconds(2)

    private(set) var workers: [Worker] = []
    /// What agents changed last, topmost layers only.
    @ObservationIgnored private(set) var lastChanged: [UUID] = []
    @ObservationIgnored private var running: [UUID: Int] = [:]
    @ObservationIgnored private var leaving: [UUID: Task<Void, Never>] = [:]

    func began(_ agent: AgentParticipant) {
        leaving.removeValue(forKey: agent.id)?.cancel()
        running[agent.id, default: 0] += 1
        let worker = Worker(id: agent.id, name: agent.name)
        guard !workers.contains(worker) else { return }
        // The same agent over a new connection takes its old place.
        if let i = workers.firstIndex(where: { $0.id == agent.id || $0.name == agent.name && leaving[$0.id] != nil && running[$0.id] == nil }) {
            leaving.removeValue(forKey: workers[i].id)?.cancel()
            workers[i] = worker
        } else {
            workers.append(worker)
        }
    }

    func ended(_ id: UUID) {
        guard let count = running[id] else { return }
        running[id] = count > 1 ? count - 1 : nil
        if count == 1 { remove(id, after: linger) }
    }

    /// It disconnected, or went to wait for the user.
    func left(_ id: UUID) {
        running[id] = nil
        if workers.contains(where: { $0.id == id }) { remove(id, after: farewell) }
    }

    private func remove(_ id: UUID, after delay: Duration) {
        leaving[id]?.cancel()
        leaving[id] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.leaving[id] = nil
            self.workers.removeAll { $0.id == id }
        }
    }

    // MARK: On what

    /// An agent's step landed in the document.
    func changed(from old: DesignDocument, to new: DesignDocument) {
        let ids = Self.subject(from: old, to: new)
        if !ids.isEmpty { lastChanged = ids }
    }

    /// The layers a change is about. New ones, or else those changed in themselves: a frame that
    /// only grew with its contents, or a layer that only moved over, isn't what the agent did.
    static func subject(from old: DesignDocument, to new: DesignDocument) -> [UUID] {
        let changed = new.nodes.changes(since: old.nodes).filter { new.nodes.contains($0) }
        let added = changed.filter { !old.nodes.contains($0) }
        if !added.isEmpty { return topmost(added, in: new) }
        let restyled = changed.filter { id in
            guard var a = old.nodes[id], let b = new.nodes[id] else { return false }
            (a.x, a.y, a.width, a.height, a.childIDs) = (b.x, b.y, b.width, b.height, b.childIDs)
            return a != b
        }
        return topmost(restyled.isEmpty ? Array(changed) : Array(restyled), in: new)
    }

    /// More separate layers than this say less than the frames they are in.
    static let limit = 6

    static func topmost(_ changed: some Sequence<UUID>, in doc: DesignDocument) -> [UUID] {
        let there = Set(changed.filter { doc.nodes.contains($0) })
        let top = there.filter { id in !doc.ancestors(of: id).contains(where: there.contains) }
        guard top.count > limit else { return Array(top) }
        return Array(Set(top.map { doc.ancestors(of: $0).last ?? $0 }).prefix(limit * 2))
    }
}

extension Editor {
    /// Brings what an agent changed last into view, without touching the selection.
    func showAgentWork() {
        let ids = presence.lastChanged.filter { document.nodes.contains($0) }
        guard let first = ids.first, let page = document.pageIndex(containing: first) else { return }
        selectPage(document.pages[page].id)
        let here = ids.filter { document.pageIndex(containing: $0) == page }
        if let target = cameraToFit(CGRect.union(here.map { document.visualBounds($0) }), maxZoom: 2) { setCamera(target, animated: true) }
    }
}
