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
function selected(outputs) {
  // Deliberately support only this workflow's simple output comparisons; no eval.
  return condition.split(' || ').some(term => {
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
const components = ['docs/pairing', 'firmware/gps', 'firmware/wifi', 'apps/web', 'apps/api'];
const full = ['docs/readme.md', '.github/workflows/example.yml', ...components.map(p => `${p}/fixture.txt`),
  'apps/api/Package.swift', 'apps/web/integration/passkey.mjs', 'apps/web/package-lock.json'];
function scenario({ initial = full, change = [], remove = [], event = 'pull_request', expectE2E, expected }) {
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
for (const [name, path] of [['pairing', 'docs/pairing'], ['gps', 'firmware/gps'], ['wifi', 'firmware/wifi'], ['web', 'apps/web'], ['api', 'apps/api']]) {
  test(`${name} modifications select only that component`, () => scenario({
    change: [`${path}/fixture.txt`], expectE2E: ['api', 'web'].includes(name),
    expected: Object.fromEntries(['pairing', 'gps', 'wifi', 'web', 'api'].map(key => [key, key === name])),
  }));
}
for (const [name, opts] of [
  ['workflow changes', { change: ['.github/workflows/example.yml'] }],
  ['manual dispatch', { event: 'workflow_dispatch' }],
]) test(`${name} select all present components`, () => scenario({ ...opts, expectE2E: true,
  expected: { pairing: true, gps: true, wifi: true, api: true, web: true } }));
test('unrelated documentation skips all unchanged components', () => scenario({ change: ['docs/readme.md'], expectE2E: false,
  expected: { pairing: false, gps: false, wifi: false, api: false, web: false } }));
for (const event of ['pull_request', 'workflow_dispatch']) {
  test(`${event}: workflow-only release that never had apps skips E2E`, () => scenario({
    initial: ['.github/workflows/example.yml'], change: ['.github/workflows/example.yml'], event,
    expectE2E: false, expected: { api: false, web: false },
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
