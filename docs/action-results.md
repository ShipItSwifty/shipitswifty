# Workflow result fields

Use the exact encoded field name in a step reference. A trailing question mark marks an optional result. Arrays use brackets.

| Action | Result fields |
| --- | --- |
| `android-create` | `command` ([String]), `stdout` (String), `stderr` (String), `exitCode` (Int) |
| `android-describe` | `command` ([String]), `stdout` (String), `stderr` (String), `exitCode` (Int) |
| `android-docs` | `command` ([String]), `stdout` (String), `stderr` (String), `exitCode` (Int) |
| `android-emulator` | `command` ([String]), `stdout` (String), `stderr` (String), `exitCode` (Int) |
| `android-help` | `command` ([String]), `stdout` (String), `stderr` (String), `exitCode` (Int) |
| `android-info` | `command` ([String]), `stdout` (String), `stderr` (String), `exitCode` (Int) |
| `android-init` | `command` ([String]), `stdout` (String), `stderr` (String), `exitCode` (Int) |
| `android-install` | `command` ([String]), `stdout` (String), `stderr` (String), `exitCode` (Int) |
| `android-layout` | `command` ([String]), `stdout` (String), `stderr` (String), `exitCode` (Int) |
| `android-run` | `command` ([String]), `stdout` (String), `stderr` (String), `exitCode` (Int) |
| `android-screen` | `command` ([String]), `stdout` (String), `stderr` (String), `exitCode` (Int) |
| `android-sdk` | `command` ([String]), `stdout` (String), `stderr` (String), `exitCode` (Int) |
| `android-skills` | `command` ([String]), `stdout` (String), `stderr` (String), `exitCode` (Int) |
| `android-studio` | `command` ([String]), `stdout` (String), `stderr` (String), `exitCode` (Int) |
| `android-update` | `command` ([String]), `stdout` (String), `stderr` (String), `exitCode` (Int) |
| `android-version` | `command` ([String]), `stdout` (String), `stderr` (String), `exitCode` (Int) |
| `archive` | `archivePath` (String?), `aabPath` (String?), `ipaPath` (String?), `exitCode` (Int) |
| `build` | `appPath` (String?), `dsymPath` (String?), `apkPath` (String?), `exitCode` (Int), `warnings` (Int) |
| `coverage` | `platform` (TestPlatform), `runner` (TestRunner), `source` (String), `overallLineCoverage` (Double), `targets` ([CoverageTarget]), `coveredLines` (Int), `executableLines` (Int), `firstPartyOnly` (Bool) |
| `dsym` | `dsymPaths` ([String]), `outputDirectory` (String?) |
| `export` | `ipaPath` (String), `outputDirectory` (String) |
| `firebase-app-distribution` | `releaseName` (String?), `appId` (String), `artifactPath` (String), `groups` ([String]), `testerCount` (Int), `testingUri` (String?), `consoleUri` (String?), `dryRun` (Bool) |
| `frame` | `framedCount` (Int), `outputDirectory` (String), `framedFiles` ([String]) |
| `generate_project` | `outputProject` (String), `generated` (Bool), `commandExecuted` (String?) |
| `git` | `output` (String), `isClean` (Bool?), `tagName` (String?) |
| `lint` | `warningCount` (Int), `issueCount` (Int), `reportPath` (String?), `exitCode` (Int) |
| `metadata` | `localesProcessed` (Int), `operation` (String), `directory` (String), `appStoreVersionID` (String?), `submittedForReview` (Bool), `reviewSubmissionID` (String?) |
| `notify` | `sent` (Bool), `destinations` ([String]) |
| `play-store` | `versionCode` (Int), `track` (String), `packageName` (String), `artifactPath` (String), `artifactKind` (ArtifactKind), `artifactSource` (ArtifactSource), `artifactProducer` (AndroidArtifactProducer?) |
| `precheck` | `violations` ([String]), `warnings` ([String]) |
| `provision` | `resourceIDs` ([String]), `message` (String) |
| `sign` | `operation` (String), `success` (Bool), `message` (String) |
| `snapshot` | `screenshotCount` (Int), `outputDirectory` (String), `failures` ([String]) |
| `swift-format` | `exitCode` (Int), `reportPath` (String?) |
| `swift-test` | `report` (TestRunReport), `outputDirectory` (String), `coveragePath` (String?) |
| `swiftlint` | `exitCode` (Int), `fileCount` (Int?), `reportPath` (String?) |
| `test` | `passCount` (Int), `failCount` (Int), `skipCount` (Int), `passedTests` ([String]), `failedTests` ([String]), `resultBundlePath` (String?), `report` (TestRunReport?), `outputDirectory` (String?), `testProductsPath` (String?) |
| `test-results` | `exportManifest` (EvidenceManifest?), `parsedRun` (ParsedTestRun), `report` (TestRunReport), `reportPath` (String?) |
| `testflight` | `buildID` (String?), `version` (String?), `distributedGroups` ([String]), `processingComplete` (Bool), `changelogLocale` (String?), `betaReviewSubmissionID` (String?) |
| `upload` | `buildID` (String?), `version` (String?), `reviewSubmissionID` (String?), `message` (String) |
| `validate_archive` | `validated_path` (String), `bundle_id` (String?), `issues` ([ArchiveIssue]), `passed` (Bool) |
| `validate_bundle` | `validated_path` (String), `is_aab` (Bool), `issues` ([BundleIssue]), `passed` (Bool) |
| `version` | `version` (String), `buildNumber` (String), `versionChanged` (Bool), `files` ([String]) |
