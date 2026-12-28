# iOS verification

On pull requests and pushes to `main`, the [iOS workflow](../.github/workflows/ios.yml) compares the checkout with the PR base or pre-push revision. Changes under `apps/ios`, to the workflow itself or to its [scope tests](../.github/tests/ios.test.mjs) select a present app. Manual dispatch checks all present iOS sources. A checkout without the app skips macOS, as does an unrelated change. Removing the app, Swift manifest, project, shared scheme or Xcode lockfile fails the Linux gate rather than silently skipping verification.

Linux runs the selector against disposable Git fixtures before macOS can start. From the repository root with Node.js 24, Git, Bash and actionlint:

```sh
node --test .github/tests/ios.test.mjs
actionlint .github/workflows/ios.yml
```

The `macos-26` job requires Xcode 26 or newer. To reproduce on a Mac with the companion checked out:

```sh
cd apps/ios
xcodebuild -version
swift test -j 2
xcodebuild -project Jetpack.xcodeproj -scheme Jetpack \
  -configuration Debug -destination 'generic/platform=iOS' -jobs 2 \
  -onlyUsePackageVersionsFromResolvedFile -disableAutomaticPackageResolution \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
```

The host package tests and unsigned device compilation are separate checks. Xcode may download dependencies pinned in the project's `Package.resolved`. No signing credentials, provisioning, installation, simulator run or physical BLE verification are involved. A skipped job is not a passing build.
