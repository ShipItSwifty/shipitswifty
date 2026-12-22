/// Whether a failed React Native CLI log says the project's CLI has no build command, so the build
/// should go through the native tools instead.
func shouldFallbackFromReactNativeBuildCommand(log: String) -> Bool {
    let normalized = log.lowercased()
    return normalized.contains("unknown command 'build-ios'")
        || normalized.contains("unknown command 'build-android'")
        || normalized.contains("depends on @react-native-community/cli for cli commands")
        || normalized.contains("is not a recognized command")
}
