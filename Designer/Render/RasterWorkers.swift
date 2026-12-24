import Foundation
import Synchronization

/// Tells a queued job that nobody needs its result any more.
nonisolated final class RasterToken: Sendable {
    private let flag = Atomic<Bool>(false)
    var isCancelled: Bool { flag.load(ordering: .relaxed) }
    func cancel() { flag.store(true, ordering: .relaxed) }
}

/// Nested groups with backdrop effects can re-enter the layer renderer several
/// times. Give these jobs main-thread-sized stacks and bound concurrency across
/// documents. A separate lane keeps pointer feedback ahead of queued tiles.
nonisolated final class RasterWorkers: @unchecked Sendable {
    /// Leaves two fast cores to the main thread and the rest of the system.
    static let tiles = RasterWorkers(count: min(max(performanceCores - 2, 3), 8), name: "Designer.tiles")
    static let drag = RasterWorkers(count: 1, name: "Designer.drag")

    /// Each worker keeps its own outlines and text layouts between jobs: neighbouring tiles and
    /// repeated edits draw mostly the same layers.
    typealias Job = @Sendable (PreviewPaths) -> Void

    enum Priority { case visible, idle }

    let count: Int
    private let condition = NSCondition()
    // Accessed only with condition locked. The shared pools live for the app lifetime.
    private var visible: [Job] = []
    private var idle: [Job] = []
    private var cacheAge = 0

    private static var performanceCores: Int {
        var cores: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("hw.perflevel0.logicalcpu", &cores, &size, nil, 0) == 0, cores > 0 else {
            return ProcessInfo.processInfo.activeProcessorCount
        }
        return Int(cores)
    }

    private init(count: Int, name: String) {
        self.count = count
        for i in 0..<count {
            let worker = Thread { [self] in
                let paths = PreviewPaths(outlines: 2048, texts: 128)
                var age = 0
                while true {
                    autoreleasepool {
                        let (job, currentAge) = take()
                        if age != currentAge { paths.purge(); age = currentAge }
                        job(paths)
                    }
                }
            }
            worker.name = "\(name).\(i)"
            worker.stackSize = 8 << 20
            worker.qualityOfService = .userInitiated
            worker.start()
        }
    }

    func submit(_ priority: Priority = .visible, _ job: @escaping Job) {
        condition.lock()
        if priority == .visible { visible.append(job) } else { idle.append(job) }
        condition.signal()
        condition.unlock()
    }

    /// Every worker empties its caches before its next job.
    func purgeCaches() {
        condition.lock()
        cacheAge += 1
        condition.unlock()
    }

    private func take() -> (Job, Int) {
        condition.lock()
        defer { condition.unlock() }
        while visible.isEmpty && idle.isEmpty { condition.wait() }
        return (visible.isEmpty ? idle.removeFirst() : visible.removeFirst(), cacheAge)
    }
}
