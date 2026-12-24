import Foundation

/// Drawing follows the layer tree, and each background blur on the way starts over for what lies
/// beneath it, so a design with a few dozen nested groups needs far more stack than the half
/// megabyte Swift's background threads have. Running out ends the app.
nonisolated enum RenderStack {
    /// As much as the canvas has on the main thread and in `RasterWorkers`, and then some.
    private static let size = 16 << 20
    private static let enough = 3 << 20

    /// Runs `work` here when there is room, otherwise on a thread that has it, and waits.
    static func run<T>(_ work: () -> T) -> T {
        guard remaining < enough else { return work() }
        // The thread is done with `work` before this returns, so nothing outlives the call.
        return withoutActuallyEscaping(work) { work in
            let job = Job(work)
            let done = DispatchSemaphore(value: 0)
            let thread = Thread {
                autoreleasepool { job.run() }
                done.signal()
            }
            thread.name = "Designer.render"
            thread.stackSize = size
            thread.qualityOfService = .userInitiated
            thread.start()
            done.wait()
            return job.finish()
        }
    }

    /// Bytes left on the current thread's stack, which grows downwards.
    private static var remaining: Int {
        let thread = pthread_self()
        let top = Int(bitPattern: pthread_get_stackaddr_np(thread))
        var here = 0
        let used = withUnsafeMutablePointer(to: &here) { top - Int(bitPattern: $0) }
        return pthread_get_stacksize_np(thread) - used
    }
}

private nonisolated final class Job<T>: @unchecked Sendable {
    private var work: (() -> T)?
    private var result: T?
    init(_ work: @escaping () -> T) { self.work = work }
    func run() { result = work!(); work = nil }
    func finish() -> T { result! }
}
