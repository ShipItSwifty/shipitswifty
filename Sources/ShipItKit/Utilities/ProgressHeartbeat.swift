import Foundation
import Logging

/// Runs `body`, logging every `interval` that it is still running.
///
/// For work that is silent for longer than a CI service waits for output (often 10 minutes) before it stops the job.
func withProgressLog<T: Sendable>(
    _ activity: String, every interval: Duration = .seconds(60), logger: Logger, _ body: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T?.self) { group in
        group.addTask { try await body() }
        group.addTask {
            let start = ContinuousClock.now
            while (try? await Task.sleep(for: interval)) != nil {
                logger.info("Still \(activity) after \(formatDurationSeconds((ContinuousClock.now - start) / .seconds(1)))")
            }
            return nil
        }
        defer { group.cancelAll() }
        // The log ends only when it is cancelled, and then it is the body whose outcome counts.
        for try await result in group {
            if let result { return result }
        }
        throw CancellationError()
    }
}
