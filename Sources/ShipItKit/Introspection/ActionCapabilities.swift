import MobileCore

public struct ActionCapabilities: Sendable {
    public let effects: Set<String>
    public let credentials: Set<String>

    public init(_ action: String, custom: [String: CustomActionConfig] = [:]) {
        var pending = [action]
        var visited: Set<String> = []
        var effects: Set<String> = []
        var credentials: Set<String> = []
        while let name = pending.popLast() {
            guard visited.insert(name).inserted else { continue }
            if let composite = custom[name] {
                pending.append(contentsOf: composite.steps.map(\.action))
                continue
            }
            switch name {
            case "upload", "testflight", "metadata", "provision":
                credentials.insert("app_store_connect")
                effects.formUnion(["network", "store_write", "filesystem"])
            case "play-store":
                credentials.insert("google_play")
                effects.formUnion(["network", "store_write"])
            case "firebase-app-distribution":
                credentials.insert("google_auth")
                effects.formUnion(["network", "distribution"])
            case "notify":
                effects.formUnion(["network", "external_write"])
            case "dsym":
                credentials.insert("app_store_connect")
                effects.formUnion(["network", "external_write", "filesystem"])
            case "sign":
                credentials.insert("signing")
                effects.formUnion(["keychain", "network", "filesystem", "git_write"])
            case "git":
                effects.formUnion(["git_write", "network", "filesystem"])
            case "swift-format", "frame":
                effects.formUnion(["filesystem", "process"])
            // These can run a command or script that the project defines.
            case "version", "generate_project", "coverage", "lint":
                effects.formUnion(["filesystem", "process", "network", "arbitrary_command"])
            case "build", "archive", "export":
                // Automatic signing can create certificates and profiles in the Apple developer account.
                credentials.insert("app_store_connect")
                effects.formUnion(["filesystem", "process", "network", "signing", "developer_portal_write"])
            case "test", "snapshot", "swift-test":
                effects.formUnion(["filesystem", "process", "network", "device"])
            case "precheck", "validate_archive", "validate_bundle", "test-results", "swiftlint":
                effects.formUnion(["filesystem", "process"])
            default:
                if name.hasPrefix("android-") {
                    effects.formUnion(["filesystem", "network", "process", "device"])
                } else {
                    effects.insert("unknown")
                }
            }
        }
        self.effects = effects
        self.credentials = credentials
    }

    public var json: JSONValue {
        .object([
            "possibleEffects": .array(effects.sorted().map(JSONValue.string)),
            "credentialFamilies": .array(credentials.sorted().map(JSONValue.string)),
            "reviewBeforeExecution": .bool(
                !effects.isDisjoint(with: [
                    "unknown", "arbitrary_command", "developer_portal_write", "git_write", "keychain", "external_write", "store_write",
                    "distribution", "device", "signing",
                ])),
        ])
    }
}
