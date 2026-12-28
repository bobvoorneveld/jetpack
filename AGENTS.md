# Jetpack contributor instructions

Read this before editing, delegating or handing off work. Apply any narrower instructions in the target directory too. This document does not grant access or override the maintainer's scope.

## Start from the right state

- Read README.md and the relevant issue, comments and open PRs. Reuse existing issues. Mission Control tracks dependencies, evidence and status; Git tracks source and tests.
- Fetch the remote and inspect the branch, outgoing commits and untracked files. Separate machines and worktrees do not share uncommitted changes. Never overwrite local work or assume a staging deployment is in Git.
- Give each coding agent a feature branch, isolated worktree, explicit paths and an issue reference. Include required uncommitted inputs deliberately. Only the coordinating maintainer or authorized lead integrates changes.
- Before any firmware upload, iOS installation or web deployment, integrate the exact reviewed source into the primary Mac checkout `~/Projects/Jetpack` and rerun the relevant tests there. Temporary worktrees are for development and review, never the source of a device update or deployment. Keep auxiliary worktrees outside `~/Projects`, preserve unpublished work and obtain the applicable device or deployment authorization.
- Treat auxiliary worktrees as disposable task resources and remove them after integration or handoff. First verify that no worker is using them, retain unpublished commits on branches and save recoverable patches and explicit untracked inputs outside the worktree. Do not retain finished worktrees as permanent archives.
- Use English for code, tests, documentation, commits and GitHub. Keep English as the iOS source language and supply Dutch localization.

## Test first

1. Run the entire relevant suite before changing behavior. Report a missing suite or failing baseline.
2. Add a failing behavioral test. Confirm it fails for the intended reason, make the smallest fix, then rerun the focused test and full suite. Repeat for each behavior.
3. Run combined tests after integration. Record commands, red and green results, limits and remaining checks. Never present tests written later as test-first evidence.

Run commands from the indicated directory when present. Check component READMEs for dependencies.

- `apps/api`: `swift test -j 2`, `swift build -j 2`, then `python3 infra/smoke.py` with the test dependencies, disposable PostgreSQL and an isolated loopback port. Never point tests at a deployed database or server.
- `apps/web`: `npm ci`, `npm run build`, `node --test --test-concurrency=1 test/*.mjs`. Use synthetic endpoints and an isolated browser profile.
- `apps/ios`: `swift test` on macOS, then the Jetpack Xcode scheme on the intended target. Separate simulator results from physical acceptance.
- `firmware`: compile and run each component's host tests as C++17 with strict warnings. Cross-compile for the actual target separately. Never flash or wipe devices without authorization.
- `docs/pairing`: `python3 -B -m unittest discover -s .`. This is a reference model, not production pairing.

## Protect users and resources

- Public code, private maps. Use synthetic traces only. Keep credentials, private tracks, user identifiers, environment files, raw logs, screenshots and build output out of commits, issues and PRs. Check every outgoing commit, not only the last diff.
- Preserve original tracks until sync is confirmed. Never connect across pauses. Evaluate Sparks and Sectors independently. Only visited cells with six visited neighbors qualify for the largest connected core. Recompute it on Mission changes, not on the bike device. Aim and measure to the same nearest boundary point.
- Check free space before large builds. On shared hosts use at most two Swift or Arduino build jobs in total. Reuse trusted toolchains and browser binaries; isolate mutable state. Create temporary directories as siblings under a stable scratch root, not under the previous test's temporary directory.
- Record ownership of temporary resources. Use disposable containers with automatic removal. After tests preserve sanitized evidence and remove only authorized, job-owned disposable artifacts. Check for active users first. Never broadly prune Docker, delete shared volumes or clean another worktree. Report remaining large artifacts.

## Finish and verify

- Update the relevant component README in the same change as any user-visible behavior, setup, command, dependency or test change. Update the root README for cross-component changes. Check links and run documented non-destructive commands on the intended platform. In the PR, state which docs were checked, or explain why no update was needed. Distinguish planned, implemented, tested and physically verified behavior.

- Inspect staged files and all outgoing commits for secrets and personal data. Obtain independent review of the exact change. Resolve blockers and rerun tests before publishing.
- Commit each feature separately, reference the issue with `Refs #…`, push the feature branch and open a PR against `main`. Verify the remote branch and PR head match the tested commit. Never force-push or push directly to `main`.
- An authorized lead may merge routine PRs after tests, independent review and passing applicable checks. Missing CI is not a pass. Discuss major architecture first. Require explicit maintainer approval for authentication, security, database migrations, privacy-sensitive changes and production deployments. Never bypass branch protection.
- Verify the merged commit on `main`. Update the issue and project with evidence and outstanding acceptance checks. Hardware stays in Testing until physically verified. Report local, pushed, merged and deployed states separately, including unpushed work or unreachable checkouts.
