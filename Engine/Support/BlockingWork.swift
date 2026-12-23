import Foundation

/// Runs synchronous, long-blocking work (Vision, PDFKit) away from Swift's cooperative
/// thread pool. That pool has one thread per CPU core: if every one of them sits inside
/// `VNImageRequestHandler.perform`, no other async code in the app can make progress.
///
/// Cancelling the calling task returns immediately with `CancellationError`, which is what
/// lets an extraction timeout fire even when the underlying framework call is wedged.
public enum BlockingWork {
    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.dowsemac.Dowse.blocking-work"
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .utility
        return queue
    }()

    public static func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        let resumer = Resumer<T>()
        let operation = BlockOperation {
            guard !resumer.isFinished else { return }
            resumer.finish(Result(catching: work))
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                resumer.attach(continuation)
                queue.addOperation(operation)
            }
        } onCancel: {
            operation.cancel()
            resumer.finish(.failure(CancellationError()))
        }
    }

    /// Resumes a continuation exactly once, whichever of completion or cancellation is first.
    private final class Resumer<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Error>?
        private var result: Result<T, Error>?

        var isFinished: Bool { lock.withLock { result != nil } }

        func attach(_ continuation: CheckedContinuation<T, Error>) {
            let early: Result<T, Error>? = lock.withLock {
                if result == nil { self.continuation = continuation }
                return result
            }
            if let early { continuation.resume(with: early) }
        }

        func finish(_ result: Result<T, Error>) {
            let waiting: CheckedContinuation<T, Error>? = lock.withLock {
                guard self.result == nil else { return nil }
                self.result = result
                defer { continuation = nil }
                return continuation
            }
            waiting?.resume(with: result)
        }
    }
}
