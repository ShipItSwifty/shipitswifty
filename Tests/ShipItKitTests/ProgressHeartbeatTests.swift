import Foundation
import Logging
import Synchronization
import Testing

@testable import ShipItKit

@Suite("Progress while waiting")
struct ProgressHeartbeatTests {
    /// Keeps the messages logged at info level or above, as the CLI shows them by default.
    private final class Lines: Sendable {
        let messages = Mutex<[String]>([])

        var logger: Logger { Logger(label: "test") { _ in Handler(lines: self) } }

        struct Handler: LogHandler {
            let lines: Lines
            var metadata: Logger.Metadata = [:]
            var logLevel: Logger.Level = .info

            subscript(metadataKey key: String) -> Logger.Metadata.Value? {
                get { metadata[key] }
                set { metadata[key] = newValue }
            }

            func log(event: LogEvent) {
                lines.messages.withLock { $0.append(event.message.description) }
            }
        }
    }

    @Test("Silent work is reported at info level until it ends")
    func reports() async throws {
        let lines = Lines()
        let value = try await withProgressLog("waiting", every: .milliseconds(5), logger: lines.logger) {
            while lines.messages.withLock({ $0.count }) < 3 { try await Task.sleep(for: .milliseconds(1)) }
            return 7
        }
        #expect(value == 7)
        #expect(lines.messages.withLock { $0.first?.hasPrefix("Still waiting after") } == true)
    }

    @Test("A failure and a cancellation of the work come through")
    func failures() async throws {
        await #expect(throws: ShipItError.self) {
            try await withProgressLog("waiting", logger: Lines().logger) { throw ShipItError.apiError(statusCode: 500, body: "") }
        }
        let task = Task {
            try await withProgressLog("waiting", logger: Lines().logger) { try await Task.sleep(for: .seconds(600)) }
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
