# Verification workflow

Refs #6, #7, #8, #19. The workflow verifies the checked-out PR merge tree, pushes to `main`, and manual runs. It never deploys, flashes hardware, or uploads test artifacts. Its token has read-only repository access; checkout does not retain credentials.

## Scope

The scope job always checks whitespace with `git diff --check` against the PR base or the previous pushed commit. Component jobs run only when their directory exists in the checkout and that component or `.github/` changed. A manual run checks all present components. The job summary explicitly distinguishes absent components from present but unchanged components; neither means their tests passed. Main initially contains no component sources.

- `docs/pairing`: standard-library Python reference-model tests, not production pairing.
- `firmware/gps`: strict C++17 host build, full test run and explicit expiry filter, with exceptions and RTTI disabled.
- `firmware/wifi`: strict C++17 build and execution of each host test translation unit. No Arduino build or device access.
- `apps/web`: lockfile installation, TypeScript/Vite build, then sequential Node tests using synthetic endpoints and the lockfile's `@sparticuz/chromium`. Playwright installs Linux shared libraries only, not a second browser. Node 24 supports the tests' direct TypeScript imports. Browser temporary state and screenshots remain under the runner temporary directory; no artifacts are uploaded.
- `apps/api`: a host-based Ubuntu 24.04 job installs Linux build dependencies, `libargon2-1` (providing `libargon2.so.1`), CA certificates, OpenSSL and Python venv support. It selects Swift **6.1.3** using the pinned `swift-actions/setup-swift` v2 commit, asserts the actual Swift version, verifies the Docker host socket and Argon2 loading, then installs `infra/requirements-passkey.txt` in an isolated Python 3.12 venv. It runs **`swift test -j 2`**, **`swift build -j 2`**, then the venv Python runs **`-B infra/smoke.py`**. Every applicable step is required; failures are not ignored. The smoke harness owns its temporary `postgres:16` container, TLS certificate, synthetic identities and API processes, binds PostgreSQL to a random host-loopback port, uses isolated API port 28135 (never staging 18080), applies migrations and cleans up on normal exit. No deployed database or API is used.

## API runner requirements

The API job deliberately does **not** use a container job or a PostgreSQL service container. The existing smoke harness uses `/var/run/docker.sock` and connects to the resulting Docker port on host `127.0.0.1`; changing network namespaces would break that contract. A fresh GitHub-hosted Ubuntu runner supplies the Docker daemon. Python temporary files and the venv are siblings under `RUNNER_TEMP`; build output stays in the disposable checkout and is not uploaded.

Setup is based on the action's [documented version input](https://github.com/swift-actions/setup-swift/tree/7ca6abe6b3b0e8b5421b88be48feee39cbf52c6a#usage), its [Ubuntu/version implementation](https://github.com/swift-actions/setup-swift/blob/7ca6abe6b3b0e8b5421b88be48feee39cbf52c6a/src/swift-versions.ts), and [Swift's Ubuntu 24.04 releases](https://www.swift.org/install/linux/ubuntu/24_04/). The pinned action supports Ubuntu 24.04 and Swift 6.1.3; its Linux installer downloads and GPG-verifies the official toolchain. Runner setup needs access to GitHub Actions, Swift downloads/keys, the action's Ubuntu keyserver, Ubuntu apt mirrors, SwiftPM dependencies, PyPI and Docker Hub. The official archive and signature endpoints were checked without downloading the toolchain. Hosted execution, GPG refresh, install/build duration and the full API job remain unverified until an actual Actions run completes.

## Separate integration gates and limits

The existing Node 24 `web` job uses mocked API responses and remains independent of the API job. It is **not** browser-to-API-to-database acceptance. No full-chain browser test currently exists in these published component trees. Once that test exists, add a separate required E2E job/check using Node 24, the host Swift/Python setup and a disposable database. Select that job when either `apps/web`, `apps/api`, its harness or `.github/` changes, and fail if required sources are missing rather than treating a mock suite as integration evidence. Do not silently include or skip E2E under the synthetic browser check.

This workflow does not cover iOS/macOS or Xcode builds, target Arduino/ESP32 firmware builds, physical acceptance, production pairing, a deployed reverse proxy or deployment. Add appropriate gates when those sources and runner requirements are available. Missing CI is not passing CI; applicable skipped jobs are not test evidence.

## Local validation and rollout

Validate workflow expressions and YAML with `actionlint .github/workflows/verification.yml`. Check each shell block with `bash -n`, exercise scope selection against real branch trees, and run component commands from their documented directories. Local shell execution is not a GitHub Actions run. The workflow itself needs independent review before publishing.

After merging the workflow, existing PRs may require a new commit or branch update to obtain checks. Check each resulting run and its exact tested commit before merging a component PR. Branch-protection requirements must be configured separately by an authorized maintainer; this file does not enforce them.
