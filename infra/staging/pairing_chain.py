"""Local-only full chain. Run with the API smoke venv, -B and a stable TMPDIR.

python -B pairing_chain.py API_ROOT WEB_ROOT GATEWAY_TEMPLATE [DIST]
Requires Linux, prebuilt JetpackAPI, dist, web dependencies and cached postgres:16.
The API smoke harness must expose its p4_smoke.exercise hook and JETPACK_P4_ONLY.
The SHA-256 manifest identifies the tested inputs, not a claim about their source.
"""
import argparse
from contextlib import contextmanager
import ctypes
import hashlib
import json
import multiprocessing
import os
from pathlib import Path
import re
import runpy
import signal
import socket
import subprocess as sp
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
# Only the tracked synthetic apps/web/private/universe.json from 97d0998.
FIXTURE_BLOB = '579de2a9eb91e37dd0ec9c0e933a3c512782d1f7'
FIXTURE_SHA256 = '046a0c22a1106ec1dabb1d8addab6351f72e7ea9efda114d039258b6fe11404d'


def manifest(args):
    infra = args.api / 'infra'
    files = {'JetpackAPI': args.api / '.build/debug/JetpackAPI',
             'index.html': args.dist / 'index.html', 'gateway': args.template,
             'smoke.py': infra / 'smoke.py', 'p4_smoke.py': infra / 'p4_smoke.py',
             'package-lock.json': args.web / 'package-lock.json',
             'chromium.br': args.web / 'node_modules/@sparticuz/chromium/bin/chromium.br',
             'pairing_chain.py': Path(__file__).resolve(), 'pairing_chain.mjs': HERE / 'pairing_chain.mjs'}
    files.update({p.name: p for p in sorted((infra / 'migrations').glob('*.sql'))})
    hashes = {'synthetic universe': FIXTURE_SHA256}
    for name, path in files.items():
        with path.open('rb') as stream:
            hashes[name] = hashlib.file_digest(stream, 'sha256').hexdigest()
    return hashes


def reap_browser_tree():
    # Direct children cannot have their PIDs reused before we reap them. Killing
    # one generation reparents its descendants here, even across setsid().
    deadline = time.monotonic() + 8
    while time.monotonic() < deadline:
        try:
            if os.waitpid(-1, os.WNOHANG)[0]:
                continue
        except ChildProcessError:
            return
        for pid in Path('/proc/thread-self/children').read_text().split():
            try:
                os.kill(int(pid), signal.SIGKILL)
            except ProcessLookupError:
                pass
        time.sleep(.025)
    raise RuntimeError('browser children still present')


def supervise_browser(root, cmd, owner, force_timeout):
    # This dedicated Linux subreaper has only Node and its descendants. Playwright
    # launches Chromium detached, so killing Node's process group alone is unsafe.
    if ctypes.CDLL(None).prctl(36, 1, 0, 0, 0) != 0:  # PR_SET_CHILD_SUBREAPER
        raise RuntimeError('cannot supervise Chromium')
    env = dict(PATH=os.environ['PATH'], HOME=str(root), TMPDIR=str(root))
    try:
        result = sp.run(cmd, cwd=root, env=env, input=owner, text=True,
                        timeout=15 if force_timeout else 100)
        if result.returncode:
            raise SystemExit(1)
    except sp.TimeoutExpired:
        if force_timeout:
            assert (root / 'stall').exists(), 'timeout before Chromium login'
        print('FAIL browser timeout', flush=True)
        raise SystemExit(2) from None
    finally:
        reap_browser_tree()
        print('PASS no remaining browser descendants', flush=True)


def port():
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        return sock.getsockname()[1]


@contextmanager
def gateway(root, https, api_port, args):
    cert, key = root / 'cert.pem', root / 'key.pem'
    sp.run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1',
            '-subj', '/CN=localhost', '-addext', 'subjectAltName=DNS:localhost',
            '-keyout', key, '-out', cert], check=True, stderr=sp.DEVNULL)
    values = dict(HTTP_LISTEN=f'127.0.0.1:{port()}', HTTPS_LISTEN=f'127.0.0.1:{https}',
                  HTTP_IPV6_LISTEN='', HTTPS_IPV6_LISTEN='', SERVER_NAME='localhost',
                  CERTIFICATE=cert, CERTIFICATE_KEY=key, PUBLIC_ROOT=args.dist,
                  PRIVATE_FIXTURE=root / 'universe.json', ACME_ROOT=root / 'acme',
                  BACKEND=f'127.0.0.1:{api_port}', ACCESS_LOG='/dev/null')
    template = args.template.read_text()
    for name, value in values.items():
        template = template.replace(f'@{name}@', str(value))
    config = root / 'nginx.conf'
    config.write_text('daemon off; master_process off; pid nginx.pid; error_log /dev/null;\n'
                      'events { worker_connections 128; }\nhttp { access_log off;\n'
                      'client_body_temp_path body; proxy_temp_path proxy;\n' + template + '\n}\n')
    cmd = ['nginx', '-p', str(root) + '/', '-c', config]
    sp.run(cmd + ['-t'], check=True, capture_output=True)
    with sp.Popen(cmd, stderr=sp.DEVNULL) as nginx:
        try:
            for _ in range(100):
                assert nginx.poll() is None, 'nginx exited'
                try:
                    with socket.create_connection(('127.0.0.1', https), timeout=1):
                        break
                except ConnectionRefusedError:
                    time.sleep(.05)
            else:
                raise RuntimeError('nginx startup timeout')
            yield cert
        finally:
            nginx.terminate()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--negative', choices=['fixture', 'poll', 'fingerprint', 'invitation', 'owner', 'timeout'],
                        help='Deliberately break one check; expect nonzero exit')
    for arg in ('api', 'web', 'template', 'dist'):
        parser.add_argument(arg, type=lambda s: Path(s).resolve(), nargs='?' if arg == 'dist' else None)
    args = parser.parse_args()
    args.dist = args.dist or args.web / 'dist'
    fixture = sp.check_output(['git', 'cat-file', 'blob', FIXTURE_BLOB], cwd=HERE)
    if args.negative == 'fixture':
        fixture += b' '
    assert hashlib.sha256(fixture).hexdigest() == FIXTURE_SHA256, 'unrecognized synthetic fixture'
    inputs = manifest(args)
    for name, digest in inputs.items():
        print('SHA256', name, digest, flush=True)
    api_port = 28338
    os.environ.update(JETPACK_TEST_PORT=str(api_port), JETPACK_P4_ONLY='1', JETPACK_BROWSER_TEST='0')
    sys.path.insert(0, str(args.api / 'infra'))
    import p4_smoke
    import smoke
    smoke.docker('image', 'inspect', 'postgres:16', '--format', '{{.Id}}')
    exercised = False

    def chain(sql, running, enabled, request, headers, user, other):
        nonlocal exercised
        https = port()
        enabled['JETPACK_AUTH_ORIGIN'] = f'https://localhost:{https}'
        with tempfile.TemporaryDirectory(prefix='chain28-', dir=os.environ['TMPDIR']) as work:
            root = Path(work)
            (root / 'universe.json').write_bytes(fixture)
            with running(**enabled), gateway(root, https, api_port, args) as cert:
                cmd = ['node', HERE / 'pairing_chain.mjs', args.web, str(https), cert, args.negative or '']
                worker = multiprocessing.get_context('fork').Process(
                    target=supervise_browser, args=(root, cmd, str(user), args.negative == 'timeout'))
                worker.start()
                worker.join()
                assert worker.exitcode == 0, 'pairing chain failed'
                evidence = json.loads((root / 'binding.json').read_bytes())
                if args.negative in ('fingerprint', 'invitation'):
                    field = args.negative
                    evidence[field] = ('1' if evidence[field][0] == '0' else '0') + evidence[field][1:]
                expected_owner = other if args.negative == 'owner' else user
                fingerprint, invitation = evidence['fingerprint'], evidence['invitation']
                assert re.fullmatch('[0-9a-f]{64}', fingerprint)
                assert re.fullmatch('[0-9a-f]{32}', invitation)
                # The smoke fixture also seeds a legacy device with no pairing key.
                assert sql("SELECT count(*) FROM public.devices d JOIN public.pairing p "
                           "ON p.account=d.user_id AND p.fingerprint=d.fingerprint "
                           f"WHERE d.user_id='{expected_owner}' AND d.revoked_at IS NULL "
                           f"AND d.fingerprint=decode('{fingerprint}','hex') "
                           f"AND p.id=decode('{invitation}','hex') AND p.state='enrolled'") == '1', \
                    'exact owner/invitation/fingerprint mismatch'
                assert sql("SELECT bool_and(s.ssl) FROM pg_stat_ssl s JOIN pg_stat_activity a USING(pid) "
                           "WHERE a.usename='jetpack_api'") == 't'
                print('PASS PostgreSQL TLS and exact owner/invitation/fingerprint binding', flush=True)
                exercised = True

    # Substitute only the test scenario, preserving smoke's real cluster, migrations,
    # grants, login fixture, API readiness check and finally-block cleanup.
    p4_smoke.exercise = chain
    os.chdir(args.api)
    runpy.run_path(str(args.api / 'infra/smoke.py'), run_name='__main__')
    assert exercised, 'smoke did not invoke the P4 hook'
    assert manifest(args) == inputs, 'inputs changed during test'
    print('PASS unchanged artifact and helper hashes')


if __name__ == '__main__':
    if not __debug__:
        raise RuntimeError('Assertions required')
    main()
