/// Registers all built-in actions into the given registry.
public func registerBuiltInActions(into registry: ActionRegistry) async throws {
    for descriptor in builtInActionDescriptors() {
        try await registry.register(descriptor)
    }
}

public func builtInActionDescriptors() -> [ActionDescriptor] {
    var descriptors: [ActionDescriptor] = [
        SwiftTestAction.descriptor(for: SwiftTestAction(), optionSchema: BuiltInSchemaCatalog.optionSchema(for: SwiftTestAction.name)),
        SwiftFormatAction.descriptor(
            for: SwiftFormatAction(), optionSchema: BuiltInSchemaCatalog.optionSchema(for: SwiftFormatAction.name)),
        SwiftLintAction.descriptor(
            for: SwiftLintAction(),
            optionSchema: BuiltInSchemaCatalog.optionSchema(for: SwiftLintAction.name),
            validationRules: SwiftLintAction.validationRules),
        BuildAction.descriptor(
            for: BuildAction(),
            optionSchema: BuiltInSchemaCatalog.optionSchema(for: BuildAction.name),
            validationRules: BuildAction.validationRules),
        TestAction.descriptor(
            for: TestAction(),
            optionSchema: BuiltInSchemaCatalog.optionSchema(for: TestAction.name),
            validationRules: TestAction.validationRules),
        CoverageAction.descriptor(
            for: CoverageAction(),
            optionSchema: BuiltInSchemaCatalog.optionSchema(for: CoverageAction.name),
            validationRules: CoverageAction.validationRules),
        TestResultsAction.descriptor(
            for: TestResultsAction(),
            optionSchema: BuiltInSchemaCatalog.optionSchema(for: TestResultsAction.name),
            validationRules: TestResultsAction.validationRules),
        ArchiveAction.descriptor(
            for: ArchiveAction(),
            optionSchema: BuiltInSchemaCatalog.optionSchema(for: ArchiveAction.name),
            validationRules: ArchiveAction.validationRules),
        LintAction.descriptor(
            for: LintAction(),
            optionSchema: BuiltInSchemaCatalog.optionSchema(for: LintAction.name)),
        PlayStoreAction.descriptor(
            for: PlayStoreAction(),
            optionSchema: BuiltInSchemaCatalog.optionSchema(for: PlayStoreAction.name), platforms: [.android],
            validationRules: PlayStoreAction.validationRules),
        FirebaseAppDistributionAction.descriptor(
            for: FirebaseAppDistributionAction(),
            optionSchema: BuiltInSchemaCatalog.optionSchema(for: FirebaseAppDistributionAction.name),
            validationRules: FirebaseAppDistributionAction.validationRules),
        ValidateBundleAction.descriptor(
            for: ValidateBundleAction(),
            optionSchema: BuiltInSchemaCatalog.optionSchema(for: ValidateBundleAction.name), platforms: [.android]),
        NotifyAction.descriptor(
            for: NotifyAction(),
            optionSchema: BuiltInSchemaCatalog.optionSchema(for: NotifyAction.name),
            validationRules: NotifyAction.validationRules),
        GitAction.descriptor(
            for: GitAction(),
            optionSchema: BuiltInSchemaCatalog.optionSchema(for: GitAction.name),
            validationRules: GitAction.validationRules),
        VersionAction.descriptor(
            for: VersionAction(),
            optionSchema: BuiltInSchemaCatalog.optionSchema(for: VersionAction.name),
            validationRules: VersionAction.validationRules),
        AndroidCreateAction.descriptor(
            for: AndroidCreateAction(), optionSchema: BuiltInSchemaCatalog.optionSchema(for: AndroidCreateAction.name),
            platforms: [.android]),
        AndroidDescribeAction.descriptor(
            for: AndroidDescribeAction(), optionSchema: BuiltInSchemaCatalog.optionSchema(for: AndroidDescribeAction.name),
            platforms: [.android]),
        AndroidDocsAction.descriptor(
            for: AndroidDocsAction(), optionSchema: BuiltInSchemaCatalog.optionSchema(for: AndroidDocsAction.name), platforms: [.android]),
        AndroidEmulatorAction.descriptor(
            for: AndroidEmulatorAction(), optionSchema: BuiltInSchemaCatalog.optionSchema(for: AndroidEmulatorAction.name),
            platforms: [.android]),
        AndroidHelpAction.descriptor(
            for: AndroidHelpAction(), optionSchema: BuiltInSchemaCatalog.optionSchema(for: AndroidHelpAction.name), platforms: [.android]),
        AndroidInfoAction.descriptor(
            for: AndroidInfoAction(), optionSchema: BuiltInSchemaCatalog.optionSchema(for: AndroidInfoAction.name), platforms: [.android]),
        AndroidInitAction.descriptor(
            for: AndroidInitAction(), optionSchema: BuiltInSchemaCatalog.optionSchema(for: AndroidInitAction.name), platforms: [.android]),
        AndroidInstallAction.descriptor(
            for: AndroidInstallAction(), optionSchema: BuiltInSchemaCatalog.optionSchema(for: AndroidInstallAction.name),
            platforms: [.android]),
        AndroidLayoutAction.descriptor(
            for: AndroidLayoutAction(), optionSchema: BuiltInSchemaCatalog.optionSchema(for: AndroidLayoutAction.name),
            platforms: [.android]),
        AndroidRunAction.descriptor(
            for: AndroidRunAction(), optionSchema: BuiltInSchemaCatalog.optionSchema(for: AndroidRunAction.name), platforms: [.android]),
        AndroidScreenAction.descriptor(
            for: AndroidScreenAction(), optionSchema: BuiltInSchemaCatalog.optionSchema(for: AndroidScreenAction.name),
            platforms: [.android]),
        AndroidSDKAction.descriptor(
            for: AndroidSDKAction(), optionSchema: BuiltInSchemaCatalog.optionSchema(for: AndroidSDKAction.name), platforms: [.android]),
        AndroidSkillsAction.descriptor(
            for: AndroidSkillsAction(), optionSchema: BuiltInSchemaCatalog.optionSchema(for: AndroidSkillsAction.name),
            platforms: [.android]),
        AndroidStudioAction.descriptor(
            for: AndroidStudioAction(), optionSchema: BuiltInSchemaCatalog.optionSchema(for: AndroidStudioAction.name),
            platforms: [.android]),
        AndroidUpdateAction.descriptor(
            for: AndroidUpdateAction(), optionSchema: BuiltInSchemaCatalog.optionSchema(for: AndroidUpdateAction.name),
            platforms: [.android]),
        AndroidCLIVersionAction.descriptor(
            for: AndroidCLIVersionAction(), optionSchema: BuiltInSchemaCatalog.optionSchema(for: AndroidCLIVersionAction.name),
            platforms: [.android]),
    ]
    #if os(macOS)
    descriptors.append(contentsOf: [
        ExportAction.descriptor(
            for: ExportAction(),
            optionSchema: BuiltInSchemaCatalog.optionSchema(for: ExportAction.name), platforms: [.ios],
            validationRules: ExportAction.validationRules),
        SignAction.descriptor(
            for: SignAction(),
            optionSchema: BuiltInSchemaCatalog.optionSchema(for: SignAction.name), platforms: [.ios],
            validationRules: SignAction.validationRules),
        UploadAction.descriptor(
            for: UploadAction(),
            optionSchema: BuiltInSchemaCatalog.optionSchema(for: UploadAction.name), platforms: [.ios],
            validationRules: UploadAction.validationRules),
        TestFlightAction.descriptor(
            for: TestFlightAction(),
            optionSchema: BuiltInSchemaCatalog.optionSchema(for: TestFlightAction.name), platforms: [.ios],
            validationRules: TestFlightAction.validationRules),
        SnapshotAction.descriptor(
            for: SnapshotAction(),
            optionSchema: BuiltInSchemaCatalog.optionSchema(for: SnapshotAction.name), platforms: [.ios],
            validationRules: SnapshotAction.validationRules),
        FrameAction.descriptor(
            for: FrameAction(),
            optionSchema: BuiltInSchemaCatalog.optionSchema(for: FrameAction.name), platforms: [.ios]),
        MetadataAction.descriptor(
            for: MetadataAction(),
            optionSchema: BuiltInSchemaCatalog.optionSchema(for: MetadataAction.name), platforms: [.ios],
            validationRules: MetadataAction.validationRules),
        PrecheckAction.descriptor(
            for: PrecheckAction(),
            optionSchema: BuiltInSchemaCatalog.optionSchema(for: PrecheckAction.name), platforms: [.ios]),
        ValidateArchiveAction.descriptor(
            for: ValidateArchiveAction(),
            optionSchema: BuiltInSchemaCatalog.optionSchema(for: ValidateArchiveAction.name), platforms: [.ios]),
        ProvisionAction.descriptor(
            for: ProvisionAction(),
            optionSchema: BuiltInSchemaCatalog.optionSchema(for: ProvisionAction.name), platforms: [.ios],
            validationRules: ProvisionAction.validationRules),
        DsymAction.descriptor(
            for: DsymAction(),
            optionSchema: BuiltInSchemaCatalog.optionSchema(for: DsymAction.name), platforms: [.ios],
            validationRules: DsymAction.validationRules),
        GenerateProjectAction.descriptor(
            for: GenerateProjectAction(),
            optionSchema: BuiltInSchemaCatalog.optionSchema(for: GenerateProjectAction.name), platforms: [.ios]),
    ])
    #endif
    return descriptors
}

/// Actions limited to one platform, for hosts that cannot construct every action. A test keeps this in step with
/// ``builtInActionDescriptors()``.
let platformRestrictions: [String: Set<Platform>] = {
    let iOS = [
        "export", "frame", "generate_project", "metadata", "precheck", "provision", "dsym", "sign", "snapshot", "testflight", "upload",
        "validate_archive",
    ]
    let android = [
        "android-create", "android-describe", "android-docs", "android-emulator", "android-help", "android-info",
        "android-init", "android-install", "android-layout", "android-run", "android-screen", "android-sdk",
        "android-skills", "android-studio", "android-update", "android-version", "play-store", "validate_bundle",
    ]
    return Dictionary(uniqueKeysWithValues: iOS.map { ($0, [Platform.ios]) } + android.map { ($0, [Platform.android]) })
}()

public func validationActionDescriptors() -> [ActionDescriptor] {
    BuiltInSchemaCatalog.validationActionSchemas().map { schema in
        ActionDescriptor(
            name: schema.name,
            description: schema.description,
            optionSchema: schema.options,
            platforms: platformRestrictions[schema.name],
            validationRules: BuiltInValidationRules.rules(for: schema.name),
            runJSON: { _, _ in
                ActionResultEnvelope(action: schema.name, status: "success", payload: nil)
            }
        )
    }
}
