// Refs #68: run the Linux selector against disposable Git repositories.
import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import test from 'node:test';

const file = new URL('../workflows/ios.yml', import.meta.url);
const workflow = existsSync(file) ? readFileSync(file, 'utf8') : '';
const project = 'apps/ios/Jetpack.xcodeproj';
const required = ['apps/ios/Package.swift', `${project}/project.pbxproj`,
  `${project}/xcshareddata/xcschemes/Jetpack.xcscheme`,
  `${project}/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`];

function select(t, event, change, present = true) {
  const block = workflow.match(/id: scope\n[^]*?        run: \|\n((?:          .*\n)+)/);
  assert.ok(block, 'missing iOS scope shell');
  const cwd = mkdtempSync(join(tmpdir(), 'ios-scope-'));
  t.after(() => rmSync(cwd, { recursive: true, force: true }));
  const git = (...args) => execFileSync('git', args, { cwd, encoding: 'utf8' }).trim();
  function put(path, text) {
    mkdirSync(dirname(join(cwd, path)), { recursive: true });
    writeFileSync(join(cwd, path), text);
  }
  git('init', '-q');
  put('README.md', 'base');
  if (present) for (const path of required) put(path, 'base');
  git('add', '.');
  const base = git('write-tree');
  if (change.startsWith('-')) rmSync(join(cwd, change.slice(1)), { recursive: true });
  else put(change, 'changed');
  git('add', '.');
  git('-c', 'user.name=Fixture', '-c', 'user.email=test@example.invalid', 'commit', '-qm', 'fixture');
  const output = join(cwd, 'output');
  const summary = join(cwd, 'summary');
  const result = spawnSync('bash', ['-c', block[1].replace(/^          /gm, '')], {
    cwd, encoding: 'utf8', env: { ...process.env, EVENT_NAME: event,
      BASE_SHA: event === 'workflow_dispatch' ? '' : base,
      GITHUB_OUTPUT: output, GITHUB_STEP_SUMMARY: summary },
  });
  if (change.startsWith('-')) {
    assert.equal(result.status, 1);
    assert.match(result.stderr, /Missing apps\/ios/);
    assert.ok(!existsSync(output));
    return;
  }
  assert.equal(result.status, 0, result.stderr);
  return [readFileSync(output, 'utf8').trim(), readFileSync(summary, 'utf8').trim()];
}

for (const event of ['pull_request', 'push']) {
  test(`${event}: only iOS CI changes also select a present app`, t => {
    for (const path of ['.github/workflows/ios.yml', '.github/tests/ios.test.mjs', 'apps/ios/Package.swift']) {
      assert.equal(select(t, event, path)[0], 'ios=true');
    }
    assert.equal(select(t, event, '.github/workflows/verification.yml')[0], 'ios=false');
  });
  test(`${event}: absent skips but deletions fail before selecting macOS`, t => {
    assert.deepEqual(select(t, event, '.github/workflows/ios.yml', false), ['ios=false', 'iOS absent; skipped']);
    for (const path of ['apps/ios', ...required]) select(t, event, `-${path}`);
  });
}

test('manual dispatch checks all present iOS sources only', t => {
  assert.equal(select(t, 'workflow_dispatch', 'README.md')[0], 'ios=true');
  assert.deepEqual(select(t, 'workflow_dispatch', 'README.md', false), ['ios=false', 'iOS absent; skipped']);
});

test('only a successful, selected gate permits unsigned locked builds', () => {
  const [gate, mac] = workflow.split('\n  ios:\n');
  assert.ok(mac, 'missing dependent iOS job');
  assert.match(gate, /on:\n  pull_request:\n  push:\n    branches: \[main\]\n  workflow_dispatch:/);
  assert.match(gate, /permissions:\n  contents: read\n\njobs:/);
  assert.ok(gate.includes('ios: ${{ steps.scope.outputs.ios }}'));
  assert.match(gate, /run: node --test .github\/tests\/ios.test.mjs\n[^]*id: scope/);
  assert.match(mac, /needs: changes\n    if: needs.changes.outputs.ios == 'true'\n    runs-on: macos-26/);
  assert.match(mac, /working-directory: apps\/ios[^]*swift test -j 2[^]*xcodebuild -project Jetpack.xcodeproj -scheme Jetpack/);
  for (const flag of ["'generic/platform=iOS'", '-onlyUsePackageVersionsFromResolvedFile', 'CODE_SIGNING_ALLOWED=NO']) {
    assert.ok(mac.includes(flag), `missing ${flag}`);
  }
  assert.doesNotMatch(workflow, /secrets\.|allowProvisioningUpdates|continue-on-error/);
  for (const [, body] of workflow.matchAll(/        run: \|\n((?:          .*\n)+)/g)) {
    execFileSync('bash', ['-n'], { input: body });
  }
});

test('PR selects changed iOS sources only', t => {
  assert.equal(select(t, 'pull_request', 'apps/ios/App.swift')[0], 'ios=true');
  assert.deepEqual(select(t, 'pull_request', 'README.md'), ['ios=false', 'iOS unchanged; skipped']);
});
