import Foundation
import Testing

@testable import ShipItKit

@Suite("Argument redactor")
struct ArgumentRedactorTests {
    private let mask = ArgumentRedactor.placeholder

    @Test("KEY=VALUE arguments with sensitive keys are masked, including -P and -D forms")
    func keyValueArguments() {
        let redactor = ArgumentRedactor()
        let result = redactor.redact([
            "PASSWORD=sentinel-one", "-Pandroid.injected.signing.store.password=sentinel-two", "-DAPI_KEY=sentinel-three",
            "--auth-Token=sentinel-four", "CONFIGURATION=Debug",
        ])
        #expect(
            result == [
                "PASSWORD=\(mask)", "-Pandroid.injected.signing.store.password=\(mask)", "-DAPI_KEY=\(mask)",
                "--auth-Token=\(mask)", "CONFIGURATION=Debug",
            ])
    }

    @Test("The argument after a sensitive flag is masked unless it is a flag")
    func flagValues() {
        let redactor = ArgumentRedactor()
        let result = redactor.redact([
            "--password", "sentinel-one", "-authenticationKeyID", "ABC123", "-authenticationKeyIssuerID", "issuer-sentinel",
            "--token", "-verbose", "--secret", "sentinel-two",
        ])
        #expect(
            result == [
                "--password", mask, "-authenticationKeyID", mask, "-authenticationKeyIssuerID", mask, "--token", "-verbose",
                "--secret", mask,
            ])
    }

    @Test("URL user information is removed and the host kept")
    func urlUserInfo() {
        let redactor = ArgumentRedactor()
        #expect(
            redactor.redact(["https://user:sentinel@example.test/repo.git", "https://example.test/x"])
                == ["https://example.test/repo.git", "https://example.test/x"])
    }

    @Test("Known secret values are masked anywhere, and short ones are ignored")
    func knownValues() {
        let redactor = ArgumentRedactor(secrets: ["sentinel-known", "abc"])
        #expect(
            redactor.redact(["prefix-sentinel-known-suffix", "abc"]) == ["prefix-\(mask)-suffix", "abc"])
    }

    @Test("Count, order and test identifiers are preserved")
    func identifiersUntouched() {
        let redactor = ArgumentRedactor()
        let arguments = [
            "test", "-only-testing:ExampleAppTests/TokenRefreshTests/testPasswordReset", "-scheme", "ExampleApp",
            "-skip-testing:ExampleAppTests/SecretStoreTests",
        ]
        #expect(redactor.redact(arguments) == arguments)
    }

    @Test("The configuration initializer collects known secrets")
    func fromConfig() {
        let config = ResolvedConfig(
            vaultPassword: "vault-sentinel", codeSigningP12Password: "p12-sentinel", slackWebhookUrl: "https://hooks.example.test/sentinel",
            androidKeystorePassword: "store-sentinel", androidKeyPassword: "key-sentinel")
        let redactor = ArgumentRedactor(config: config)
        let result = redactor.redact([
            "vault-sentinel", "x=p12-sentinel", "store-sentinel", "key-sentinel", "https://hooks.example.test/sentinel",
        ])
        #expect(result == [mask, "x=\(mask)", mask, mask, mask])
    }

    @Test("Error text loses secrets but keeps ordinary URLs")
    func sanitizedText() {
        let redactor = ArgumentRedactor()
        let text = """
            clone https://user:sentinel-a@example.test/repo.git failed: -PstorePassword=sentinel-b \
            Authorization: Bearer sentinel-c123 https://hooks.slack.com/services/sentinel-d see https://example.test/help
            -----BEGIN PRIVATE KEY-----
            sentinel-e
            -----END PRIVATE KEY-----
            """
        let result = redactor.sanitize(text)
        #expect(!result.contains("sentinel"))
        #expect(result.contains("https://example.test/help"))
    }
}
