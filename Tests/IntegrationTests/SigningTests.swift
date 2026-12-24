#if os(macOS)
import Foundation
import Testing

@Suite("Signing Integration Tests")
struct SigningTests {
    @Test(
        "Signing previews require neither a keychain nor credentials",
        arguments: [
            ["cleanup"], ["init"], ["sync"], ["import", "--p12-path", "example.p12", "--profile-path", "example.mobileprovision"],
        ])
    func preview(arguments: [String]) async throws {
        let result = try await CLI.run(["sign"] + arguments + ["--dry-run", "--output", "json"])
        #expect(result.exitCode == 0)
        let json = try #require(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
        #expect(json["status"] as? String == "dry_run")
    }
}
#endif
