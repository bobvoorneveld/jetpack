// Refs #35: exercise the workflow's actual Bash and job condition, without builds.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import test from 'node:test';

const root = resolve(import.meta.dirname, '../..');
const workflow = readFileSync(join(root, '.github/workflows/verification.yml'), 'utf8');
function blockAfter(marker) {
  const start = workflow.indexOf(marker);
  assert.notEqual(start, -1, `Missing workflow marker: ${marker}`);
  const match = workflow.slice(start).match(/        run: \|\n((?:          .*\n|\n)+)/);
  assert.ok(match, `Missing literal run block after ${marker}`);
  return match[1].replace(/^          /gm, '');
}
const scope = blockAfter('id: scope');
const guardMarker = '      - name: Require real integration sources (never substitute mocks)';
const guard = blockAfter(guardMarker);
const e2eJob = workflow.slice(workflow.indexOf('\n  passkey-e2e:'));
const condition = e2eJob.match(/^    if: (.+)$/m)?.[1];
assert.ok(condition, 'Missing E2E job condition');
for (const match of condition.matchAll(/needs\.changes\.outputs\.(\w+)/g)) {
  assert.ok(workflow.includes('      ' + match[1] + ': ${{ steps.scope.outputs.' + match[1] + ' }}'),
    `E2E output ${match[1]} must be wired to the scope step`);
}
function selected(outputs, expression = condition) {
  // Deliberately support only this workflow's simple output comparisons; no eval.
  return expression.split(' || ').some(term => {
    const match = term.match(/^needs\.changes\.outputs\.(\w+) == 'true'$/);
    assert.ok(match, `Unsupported E2E condition: ${term}`);
    return outputs[match[1]] === 'true';
  });
}
function run(command, args, cwd, env = {}) {
  const result = spawnSync(command, args, { cwd, env: { ...process.env, ...env }, encoding: 'utf8' });
  assert.equal(result.status, 0, `${command} ${args.join(' ')}\n${result.stdout}\n${result.stderr}`);
  return result.stdout.trim();
}
test('every workflow run block has valid Bash syntax', () => {
  const lines = workflow.split('\n');
  let blocks = 0;
  for (let i = 0; i < lines.length; i++) {
    const match = lines[i].match(/^(\s*)(?:- )?run: (.+)$/);
    if (!match) continue;
    let script = match[2];
    if (script === '|') {
      const body = [];
      while (i + 1 < lines.length && (lines[i + 1].trim() === '' || lines[i + 1].search(/\S/) > match[1].length)) body.push(lines[++i]);
      const indent = Math.min(...body.filter(line => line.trim()).map(line => line.search(/\S/)));
      script = body.map(line => line.slice(indent)).join('\n');
    } else if (script.startsWith("'") && script.endsWith("'")) {
      script = script.slice(1, -1).replaceAll("''", "'");
    }
    const result = spawnSync('bash', ['-n'], { input: script, encoding: 'utf8' });
    assert.equal(result.status, 0, `Workflow run block near line ${i + 1}: ${result.stderr}`);
    blocks++;
  }
  assert.ok(blocks > 0, 'No run blocks validated');
  console.log(`Validated ${blocks} workflow run blocks with bash -n`);
});
test('gateway job requires the selected output and runs the isolated source harness', () => {
  assert.ok(workflow.includes('      gateway: ${{ steps.scope.outputs.gateway }}'),
    'Gateway output must be wired to the scope step');
  const job = workflow.match(/\n  gateway:\n([\s\S]*?)(?=\n  [\w-]+:|$)/)?.[1];
  assert.ok(job, 'Missing standalone gateway job');
  assert.match(job, /^    needs: changes$/m);
  assert.match(job, /^    if: needs\.changes\.outputs\.gateway == 'true'$/m);
  assert.match(job, /^    runs-on: ubuntu-24\.04$/m);
  assert.match(job, /uses: actions\/checkout@v4\n        with:\n          persist-credentials: false/);
  assert.match(job, /uses: actions\/setup-python@v5\n        with:\n          python-version: '3\.12'/);
  assert.match(job, /sudo apt-get install -y --no-install-recommends nginx openssl/);
  assert.match(job, /synthetic backend; not real API acceptance/);
  assert.doesNotMatch(job, /working-directory:|upload-artifact|continue-on-error:|secrets\.|services:|container:/);
  const script = blockAfter('name: Run isolated nginx gateway tests');
  assert.equal(script.trimEnd(), 'set -euo pipefail\nexport TMPDIR="$RUNNER_TEMP"\npython3 -B infra/staging/test_gateway.py');
  const dir = mkdtempSync(join(root, '.gateway-command-fixture-'));
  try {
    // Execute the actual job script, not a substitute command: absent source must fail.
    const result = spawnSync('bash', ['-e', '-o', 'pipefail', '-c', script], {
      cwd: dir, env: { ...process.env, RUNNER_TEMP: dir }, encoding: 'utf8',
    });
    assert.notEqual(result.status, 0, 'Missing gateway source must never pass');
    assert.match(result.stderr, /test_gateway\.py.*No such file or directory/);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});
const components = ['docs/pairing', 'firmware/gps', 'firmware/wifi', 'apps/web', 'apps/api', 'infra/staging'];
const full = ['docs/readme.md', '.github/workflows/example.yml', ...components.map(p => `${p}/fixture.txt`),
  'apps/api/Package.swift', 'apps/web/integration/passkey.mjs', 'apps/web/package-lock.json'];
function scenario({ initial = full, change = [], remove = [], event = 'pull_request', expectE2E, expected, missingCheck = false }) {
  const dir = mkdtempSync(join(root, '.scope-fixture-'));
  try {
    const put = (path, content) => { mkdirSync(dirname(join(dir, path)), { recursive: true }); writeFileSync(join(dir, path), content); };
    run('git', ['init', '-q'], dir);
    run('git', ['config', 'user.name', 'Synthetic CI fixture'], dir);
    run('git', ['config', 'user.email', 'ci-fixture@example.invalid'], dir);
    for (const path of initial) put(path, 'synthetic baseline\n');
    const commit = () => { run('git', ['add', '.'], dir); run('git', ['-c', 'core.hooksPath=/dev/null', 'commit', '-qm', 'Synthetic fixture', '--allow-empty'], dir); };
    commit();
    const base = run('git', ['rev-parse', 'HEAD'], dir);
    for (const path of remove) rmSync(join(dir, path), { recursive: true, force: true });
    for (const path of change) put(path, 'synthetic change\n');
    commit();
    const output = join(dir, 'output');
    const summary = join(dir, 'summary');
    writeFileSync(output, ''); writeFileSync(summary, '');
    run('bash', ['-e', '-o', 'pipefail', '-c', scope], dir, {
      BASE_SHA: base, EVENT_NAME: event, GITHUB_OUTPUT: output, GITHUB_STEP_SUMMARY: summary,
    });
    const outputs = Object.fromEntries(readFileSync(output, 'utf8').trim().split('\n').map(line => line.split('=')));
    for (const [key, value] of Object.entries(expected)) assert.equal(outputs[key], String(value), `${key} selection`);
    if ('firmware_host' in expected) {
      assert.ok(workflow.includes('      firmware_host: ${{ steps.scope.outputs.firmware_host }}'));
      const job = workflow.match(/\n  firmware-host:\n([\s\S]*?)(?=\n  [\w-]+:|$)/)?.[1];
      assert.match(job, /^    needs: changes$/m);
      assert.equal(selected(outputs, job.match(/^    if: (.+)$/m)[1]), expected.firmware_host);
      assert.match(readFileSync(summary, 'utf8'), /Firmware host/);
      if (missingCheck) {
        assert.equal(outputs.host_check_removed, 'true');
        assert.ok(workflow.includes('      host_check_removed: ${{ steps.scope.outputs.host_check_removed }}'));
        assert.ok(job.includes('HOST_CHECK_REMOVED: ${{ needs.changes.outputs.host_check_removed }}'));
        hostCheck(oldSketch, 1, '', { HOST_CHECK_REMOVED: outputs.host_check_removed });
      }
    }
    if ('gateway' in expected) {
      const job = workflow.match(/\n  gateway:\n([\s\S]*?)(?=\n  [\w-]+:|$)/)?.[1];
      const gatewayCondition = job?.match(/^    if: (.+)$/m)?.[1];
      assert.ok(gatewayCondition, 'Missing gateway job condition');
      assert.equal(selected(outputs, gatewayCondition), expected.gateway, 'Gateway job selection');
    }
    assert.equal(selected(outputs), expectE2E, `E2E selection: ${JSON.stringify(outputs)}`);
    if (expectE2E) {
      const guardStep = e2eJob.slice(e2eJob.indexOf(guardMarker), e2eJob.indexOf('      - uses: actions/setup-node'));
      // A step override wins over the job's apps/api default. Missing cwd is a failure too.
      const cwd = guardStep.match(/        working-directory: (.+)/)?.[1] ?? 'apps/api';
      const result = spawnSync('bash', ['-e', '-o', 'pipefail', '-c', guard], { cwd: join(dir, cwd), encoding: 'utf8' });
      const missing = ['apps/api/Package.swift', 'apps/web/integration/passkey.mjs', 'apps/web/package-lock.json']
        .some(path => !initial.includes(path) || remove.some(p => path === p || path.startsWith(`${p}/`)));
      assert.equal(result.status === 0, !missing, `Real-source guard: ${result.stderr ?? result.error}`);
    }
  } finally { rmSync(dir, { recursive: true, force: true }); }
}
function hostCheck(files, expectedStatus = 0, message = '', env = {}) {
  const dir = mkdtempSync(join(root, '.host-fixture-'));
  try {
    for (const [path, content] of Object.entries(files)) {
      mkdirSync(dirname(join(dir, path)), { recursive: true });
      writeFileSync(join(dir, path), content);
    }
    const result = spawnSync('bash', ['-e', '-o', 'pipefail', '-c', blockAfter('name: Run sketch host checks')], {
      cwd: dir, env: { ...process.env, RUNNER_TEMP: dir, ...env }, encoding: 'utf8',
    });
    assert.equal(result.status, expectedStatus, result.stdout + result.stderr);
    for (const line of message.split('\n')) {
      assert.ok(result.stdout.includes(line), `Expected ${line} in ${result.stdout}`);
    }
  } finally { rmSync(dir, { recursive: true, force: true }); }
}
const oldSketch = { 'Jetpack/Jetpack.ino': '', 'tests/first.cpp': 'int main() {}\n' };
test('Sketch command runs every C++17 program without exceptions or RTTI and propagates failures', () => {
  hostCheck(oldSketch);
  hostCheck({ ...oldSketch, 'tests/second.cpp': `
    #if __cplusplus != 201703L || defined(__EXCEPTIONS) || defined(__GXX_RTTI)
    #error Incorrect host flags
    #endif
    int main() { return 17; }
  ` }, 17);
  hostCheck({ ...oldSketch, 'tests/unused.cpp': 'int main() { int unused; }\n' }, 1);
});
test('Sketch command rejects a missing sketch or empty host suite', () => {
  hostCheck({ 'tests/first.cpp': oldSketch['tests/first.cpp'] }, 1);
  hostCheck({ 'Jetpack/Jetpack.ino': '', 'tests/README': '' }, 1);
});
const replayFixture = {
  ...oldSketch, 'Jetpack/Replay.h': '',
  'tests/replay.cpp': 'int main(int argc, char**) { return argc == 2 ? 42 : 0; }\n',
  'tests/check_ble_startup.py': 'raise SystemExit(99)\n', // Needs a target ELF, not a host test.
};
const exerciseReplay = `import os, subprocess
assert subprocess.run([os.environ['JETPACK_HOST'], 'integration']).returncode == 42
print('host integration exercised')
`;
for (const path of ['tests/check_ble_replay.py', 'replay/test_player.py']) {
  test(`Host replay: ${path} invokes the compiled replay program`, () => {
    hostCheck({ ...replayFixture, [path]: exerciseReplay }, 0, 'host integration exercised');
  });
}
test('Host replay: diagnostic, publication and trust checks run and propagate failure', () => {
  hostCheck({ ...oldSketch, 'tests/check_ble_diagnostics.py': 'print("diagnostics ran")',
    'tests/check_ble_publication.py': 'print("publication ran")',
    'tests/check_ble_trust.py': 'raise SystemExit(23)' }, 23, 'diagnostics ran\npublication ran');
});
test('Host replay: reject missing integration driver or missing binary', () => {
  hostCheck(replayFixture, 1);
  hostCheck({ ...oldSketch, 'tests/check_ble_replay.py': 'print("must not run")' }, 1);
});
const sketch = ['firmware/Jetpack/Jetpack.ino', 'firmware/tests/gps_input.cpp'];
for (const removed of ['firmware/tests/check_ble_replay.py', 'firmware/tests/check_ble_trust.py', 'firmware/tests/replay.cpp']) {
  test(`Firmware host rejects deleted ${removed} even if other tests remain`, () => scenario({
    initial: [...sketch, removed], remove: [removed], missingCheck: true,
    expected: { firmware_host: true }, expectE2E: false,
  }));
}
for (const [label, opts, required] of [
  ['sketch modification', { change: [sketch[0]] }, true],
  ['host source push', { change: [sketch[1]], event: 'push' }, true],
  ['replay change', { change: ['firmware/replay/test_player.py'] }, true],
  ['workflow edit', { change: ['.github/tests/scope.test.mjs'] }, true],
  ['manual run', { event: 'workflow_dispatch' }, true],
  ['complete deletion', { remove: ['firmware'] }, true],
  ['unrelated docs', { change: ['docs/readme.md'] }, false],
  ['GPS-only release', { initial: ['firmware/gps/tests/test.cpp'], event: 'workflow_dispatch' }, false],
  ['no sketch on main', { initial: ['firmware/wifi/tests/test.cpp'], change: ['.github/example'] }, false],
]) test(`Firmware host: ${label}`, () => scenario({
  initial: sketch, ...opts, expected: { firmware_host: required }, expectE2E: false,
}));
test('gateway modifications select only the isolated gateway component', () => scenario({
  change: ['infra/staging/fixture.txt'], expectE2E: false,
  expected: { gateway: true, pairing: false, gps: false, wifi: false, web: false, api: false },
}));
for (const event of ['pull_request', 'push', 'workflow_dispatch']) {
  test(`${event}: gateway-only checkout runs independently of apps`, () => scenario({
    initial: ['infra/staging/fixture.txt'], change: ['infra/staging/fixture.txt'], event,
    expectE2E: false, expected: { gateway: true, api: false, web: false },
  }));
}
test('deleting the standalone gateway skips its absent component', () => scenario({
  remove: ['infra/staging'], expectE2E: false, expected: { gateway: false, api: false, web: false },
}));
for (const file of ['gateway.conf.in', 'baseline.conf.in', 'test_gateway.py', 'README.md']) {
  test(`gateway ${file} changes require the gateway job`, () => scenario({
    change: [`infra/staging/${file}`], expectE2E: false,
    expected: { gateway: true, pairing: false, gps: false, wifi: false, api: false, web: false },
  }));
}
for (const [name, path] of [['pairing', 'docs/pairing'], ['gps', 'firmware/gps'], ['wifi', 'firmware/wifi'], ['web', 'apps/web'], ['api', 'apps/api']]) {
  test(`${name} modifications select only that component`, () => scenario({
    change: [`${path}/fixture.txt`], expectE2E: ['api', 'web'].includes(name),
    expected: Object.fromEntries(['pairing', 'gps', 'wifi', 'web', 'api', 'gateway'].map(key => [key, key === name])),
  }));
}
test('shared Grid.swift changes select API verification', () => {
  const grid = 'apps/ios/Core/JetGrid/Grid.swift';
  scenario({ initial: [...full, grid], change: [grid], expectE2E: false,
    expected: { api: true, web: false, gateway: false } });
});
for (const [name, opts] of [
  ['workflow changes', { change: ['.github/workflows/example.yml'] }],
  ['manual dispatch', { event: 'workflow_dispatch' }],
]) test(`${name} select all present components`, () => scenario({ ...opts, expectE2E: true,
  expected: { pairing: true, gps: true, wifi: true, api: true, web: true, gateway: true } }));
test('unrelated documentation skips all unchanged components', () => scenario({ change: ['docs/readme.md'], expectE2E: false,
  expected: { pairing: false, gps: false, wifi: false, api: false, web: false, gateway: false } }));
for (const event of ['pull_request', 'workflow_dispatch']) {
  test(`${event}: workflow-only release that never had apps skips E2E`, () => scenario({
    initial: ['.github/workflows/example.yml'], change: ['.github/workflows/example.yml'], event,
    expectE2E: false, expected: { api: false, web: false, gateway: false },
  }));
}
for (const path of ['apps/api', 'apps/web']) {
  test(`deleted ${path} still selects E2E and fails its source guard`, () => scenario({
    remove: [path], expectE2E: true, expected: { api: false, web: false },
  }));
}
test('deleting both app trees still requires failing E2E', () => scenario({
  remove: ['apps/api', 'apps/web'], expectE2E: true, expected: { api: false, web: false },
}));
test('removing the integration harness requires failing E2E', () => scenario({
  remove: ['apps/web/integration/passkey.mjs'], expectE2E: true, expected: { api: false, web: true },
}));
for (const absent of ['apps/api', 'apps/web']) {
  for (const event of ['pull_request', 'workflow_dispatch']) {
    test(`${event}: workflow changes with ${absent} never present require failing E2E`, () => scenario({
      initial: full.filter(p => !p.startsWith(`${absent}/`)), change: ['.github/workflows/example.yml'], event,
      expectE2E: true, expected: { api: absent !== 'apps/api', web: absent !== 'apps/web' },
    }));
  }
}
test('push API changes require E2E', () => scenario({
  event: 'push', change: ['apps/api/fixture.txt'], expectE2E: true, expected: { api: true, web: false },
}));
test('API-only release must fail E2E source guard', () => scenario({
  initial: full.filter(p => !p.startsWith('apps/web/')), change: ['apps/api/fixture.txt'],
  expectE2E: true, expected: { api: true, web: false },
}));
test('web-only release must fail E2E source guard', () => scenario({
  initial: full.filter(p => !p.startsWith('apps/api/')), change: ['apps/web/fixture.txt'],
  expectE2E: true, expected: { api: false, web: true },
}));
