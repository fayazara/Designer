import Foundation

/// Nested groups with backdrop effects can re-enter the layer renderer several
/// times. Give these jobs main-thread-sized stacks and bound concurrency across
/// documents. A separate lane keeps pointer feedback ahead of queued tiles.
nonisolated final class RasterWorkers: @unchecked Sendable {
    static let tiles = RasterWorkers(count: 3, name: "Designer.tiles")
    static let drag = RasterWorkers(count: 1, name: "Designer.drag")

    private typealias Job = @Sendable () -> Void
    private let condition = NSCondition()
    // Accessed only with condition locked. The shared pools live for the app lifetime.
    private var jobs: [Job] = []

    private init(count: Int, name: String) {
        for i in 0..<count {
            let worker = Thread { [self] in
                while true {
                    autoreleasepool {
                        let job = take()
                        job()
                    }
                }
            }
            worker.name = "\(name).\(i)"
            worker.stackSize = 8 << 20
            worker.qualityOfService = .userInitiated
            worker.start()
        }
    }

    func submit(_ job: @escaping @Sendable () -> Void) {
        condition.lock()
        jobs.append(job)
        condition.signal()
        condition.unlock()
    }

    private func take() -> Job {
        condition.lock()
        defer { condition.unlock() }
        while jobs.isEmpty { condition.wait() }
        return jobs.removeFirst()
    }
}
