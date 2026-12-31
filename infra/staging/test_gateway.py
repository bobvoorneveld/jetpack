#!/usr/bin/env python3
"""Exercise only a private nginx process and synthetic loopback backend."""
import argparse
import concurrent.futures
import http.client
import http.server
import json
import os
from pathlib import Path
import shutil
import socket
import ssl
import subprocess
import tempfile
import threading
import time
import unittest

HERE = Path(__file__).resolve().parent
MODE = 'candidate'
PASSKEY = '/v1/auth/passkey/'
INVALID = '/internal/pairing/invalid'


def port():
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        return sock.getsockname()[1]


class Backend(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        self.handle_request()

    def do_POST(self):
        self.handle_request()

    def do_DELETE(self):
        self.handle_request()

    def handle_request(self):
        body = self.rfile.read(int(self.headers.get('Content-Length', 0)))
        cookie = self.headers.get('Cookie', '')
        if 'slow' in cookie:
            time.sleep(12 if 'timeout' in cookie else 1)
        status = 200
        if self.server.capture is not None:
            self.server.capture.append((self.command, self.path, sorted(self.headers.items()), body))
        if self.path == INVALID:
            status = self.server.invalid_status
        if self.path == '/v1/pairings/confirm' and body == b'synthetic-invalid-secret':
            status = 401
        if self.path == '/v1/me':
            status = 200 if (cookie in ('session=synthetic-valid', 'session=synthetic-slow') or
                             self.headers.get('Authorization') == 'Bearer synthetic-valid') else 401
        packet = json.dumps({'path': self.path, 'length': len(body), 'method': self.command,
                             'real': self.headers.get_all('X-Real-IP'),
                             'forwarded': self.headers.get_all('X-Forwarded-For'),
                             'account': self.headers.get('X-Jetpack-Account', ''),
                             'csrf': self.headers.get('X-Jetpack-CSRF', ''),
                             'origin': self.headers.get('Origin', ''),
                             'authorization': self.headers.get('Authorization', ''),
                             'cookie': cookie, 'proto': self.headers.get('X-Forwarded-Proto', '')}).encode()
        try:
            self.send_response(status)
            if self.path == INVALID:
                packet = b'{"error":"unauthorized"}'
                if status == 429:
                    packet = b'{"error":"throttled"}'
                    self.send_header('Retry-After', '37')
            self.send_header('Content-Type', 'application/json')
            self.send_header('Cache-Control', 'public, max-age=3600')
            if self.path.endswith('/login'):
                self.send_header('Set-Cookie', 'session=synthetic-valid; Secure; HttpOnly; SameSite=Strict; Path=/')
            self.send_header('Content-Length', str(len(packet)))
            self.end_headers()
            self.wfile.write(packet)
        except (BrokenPipeError, ConnectionResetError):
            pass


class LocalNginx(unittest.TestCase):
    @classmethod
    def template(cls):
        return (HERE / ('baseline.conf.in' if MODE == 'baseline' else 'gateway.conf.in')).read_text()

    @classmethod
    def setUpClass(cls):
        cls.root = Path(tempfile.mkdtemp(prefix='jetpack-gateway-', dir=os.environ['TMPDIR']))
        cls.addClassCleanup(shutil.rmtree, cls.root)
        cls.backend = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Backend)
        cls.backend.capture = None
        cls.backend.invalid_status = 401
        cls.addClassCleanup(cls.backend.server_close)
        cls.addClassCleanup(cls.backend.shutdown)
        cls.backend.daemon_threads = True
        threading.Thread(target=cls.backend.serve_forever, daemon=True).start()
        cls.https, cls.http = port(), port()
        cls.context = ssl._create_unverified_context()  # One-use local certificate only.
        for name in ('public', 'private', 'acme', 'body', 'proxy'):
            (cls.root / name).mkdir()
        (cls.root / 'public/index.html').write_text('synthetic app shell')
        (cls.root / 'private/universe.json').write_text('{"synthetic-private-fixture":true}')
        (cls.root / 'acme/.well-known/acme-challenge').mkdir(parents=True)
        (cls.root / 'acme/.well-known/acme-challenge/synthetic').write_text('synthetic-acme')
        subprocess.run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1',
                        '-subj', '/CN=localhost', '-keyout', str(cls.root / 'key.pem'),
                        '-out', str(cls.root / 'cert.pem')], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        text = cls.template()
        values = {'HTTP_LISTEN': f'127.0.0.1:{cls.http}', 'HTTPS_LISTEN': f'127.0.0.1:{cls.https}',
                  'HTTP_IPV6_LISTEN': '', 'HTTPS_IPV6_LISTEN': '',
                  'SERVER_NAME': 'localhost', 'CERTIFICATE': str(cls.root / 'cert.pem'),
                  'CERTIFICATE_KEY': str(cls.root / 'key.pem'), 'PUBLIC_ROOT': str(cls.root / 'public'),
                  'ACME_ROOT': str(cls.root / 'acme'),
                  'BACKEND': f'127.0.0.1:{cls.backend.server_port}', 'ACCESS_LOG': str(cls.root / 'access.log')}
        for key, value in values.items():
            text = text.replace('@' + key + '@', value)
        config = ('daemon off; master_process off; pid ' + str(cls.root / 'nginx.pid') + ';\n'
                  'error_log /dev/null; events { worker_connections 128; }\nhttp { access_log off;\n'
                  'client_body_temp_path ' + str(cls.root / 'body') + ';\nproxy_temp_path ' + str(cls.root / 'proxy') + ';\n' + text + '\n}\n')
        (cls.root / 'nginx.conf').write_text(config)
        cmd = ['nginx', '-p', str(cls.root) + '/', '-c', str(cls.root / 'nginx.conf')]
        checked = subprocess.run(cmd + ['-t'], capture_output=True, text=True)
        if checked.returncode:
            raise RuntimeError(checked.stderr)
        cls.process = subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        cls.addClassCleanup(cls.stop_process)
        for _ in range(100):
            if cls.process.poll() is not None:
                raise RuntimeError(cls.process.stderr.read().decode())
            try:
                cls.request('GET', '/')
                break
            except OSError:
                time.sleep(.02)
        else:
            raise RuntimeError('Isolated nginx did not start')

    @classmethod
    def stop_process(cls):
        cls.process.terminate()
        cls.process.wait(timeout=5)
        cls.process.stderr.close()

    @classmethod
    def request(cls, method, path, body=None, headers=None, plain=False, paced=True):
        if paced and path.startswith('/v1/auth/'):
            time.sleep(.21)  # Normal client pace; burst test explicitly opts out.
        conn = (http.client.HTTPConnection('127.0.0.1', cls.http, timeout=8) if plain else
                http.client.HTTPSConnection('127.0.0.1', cls.https, context=cls.context, timeout=15))
        try:
            conn.request(method, path, body=body, headers=headers or {})
            response = conn.getresponse()
            return response.status, dict(response.getheaders()), response.read()
        finally:
            conn.close()


class Rollback(LocalNginx):
    @classmethod
    def template(cls):
        return (HERE / 'rollback.conf.in').read_text()

    def test_retired_fixture_stays_blocked(self):
        self.backend.capture = []
        for path in ('/universe.json', '/private/universe.json', '/_session'):
            for headers in ({'Cookie': 'session=synthetic-valid'}, {}):
                with self.subTest(path=path, authenticated=bool(headers)):
                    status, received, body = self.request('GET', path, headers=headers)
                    self.assertEqual(status, 404)
                    self.assertNotIn(b'synthetic-private-fixture', body)
                    self.assertEqual(received.get('Cache-Control'), 'no-store')
        for path in ('/', '/v1/me'):
            self.assertEqual(self.request('GET', path)[0], 503)
        self.assertEqual(self.backend.capture, [])
        status, _, body = self.request('GET', '/.well-known/acme-challenge/synthetic', plain=True)
        self.assertEqual((status, body), (200, b'synthetic-acme'))
        self.assertEqual(self.request('GET', '/', plain=True)[0], 301)


class Gateway(LocalNginx):
    def test_01_passkey_routes(self):
        for route in ('register/options', 'register/verify', 'login/options', 'login/verify'):
            with self.subTest(route=route):
                status, _, body = self.request('POST', PASSKEY + route, '{}', {'Content-Type': 'application/json'})
                self.assertEqual(status, 200)
                self.assertEqual(json.loads(body)['path'], PASSKEY + route)

    def test_02_body_limits(self):
        for route in ('register/verify', 'login/verify'):
            status, _, body = self.request('POST', PASSKEY + route, 'x' * 32768)
            self.assertEqual(status, 200)
            self.assertEqual(json.loads(body)['length'], 32768)
            self.assertEqual(self.request('POST', PASSKEY + route, 'x' * 32769)[0], 413)
        for route in ('login', 'logout', 'change-password', 'passkey/register/options', 'passkey/login/options'):
            status, _, body = self.request('POST', '/v1/auth/' + route, 'x' * 4096)
            self.assertEqual(status, 200)
            self.assertEqual(json.loads(body)['length'], 4096)
            self.assertEqual(self.request('POST', '/v1/auth/' + route, 'x' * 4097)[0], 413)

    def test_03_retired_fixture(self):
        for path in ('/universe.json', '/private/universe.json', '/_session'):
            for headers in ({}, {'Cookie': 'session=synthetic-valid'}, self.user):
                status, _, body = self.request('GET', path, headers=headers)
                self.assertEqual(status, 404)
                self.assertNotIn(b'synthetic-private-fixture', body)
        status, _, body = self.request('GET', '/v1/me', headers={'Cookie': 'session=synthetic-valid',
                                                               'Authorization': 'Bearer synthetic-sentinel'})
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(body)['authorization'], '')
        self.assertEqual(json.loads(body)['proto'], 'https')

    def test_04_no_cache_and_no_credential_logs(self):
        marker = 'synthetic-credential-sentinel'
        self.request('POST', '/v1/auth/login?secret=' + marker, marker,
                     {'Cookie': 'session=' + marker, 'Authorization': 'Bearer ' + marker})
        self.request('GET', '/unknown/' + marker + '?secret=' + marker)
        self.request(marker, '/missing')
        for path, headers in (('/', {}), ('/universe.json', {'Cookie': 'session=synthetic-valid'}),
                              ('/universe.json', {}), ('/v1/me', {}), ('/missing', {})):
            status, received, body = self.request('GET', path, headers=headers)
            self.assertEqual(received.get('Cache-Control'), 'no-store', (path, status))
            self.assertEqual(received.get('X-Content-Type-Options'), 'nosniff')
            self.assertEqual(received.get('X-Robots-Tag'), 'noindex, nofollow')
            self.assertIn("frame-ancestors 'none'", received.get('Content-Security-Policy', ''))
            if path == '/':
                self.assertNotIn('ETag', received)
                self.assertNotIn('Last-Modified', received)
                self.assertEqual(self.request('GET', path, headers={**headers, 'If-None-Match': '*',
                    'If-Modified-Since': 'Fri, 31 Dec 2099 23:59:59 GMT'})[0], 200)
        status, received, _ = self.request('POST', '/v1/auth/login', '{}')
        self.assertEqual(status, 200)
        self.assertEqual(received.get('Cache-Control'), 'no-store')
        self.assertIn('Secure; HttpOnly; SameSite=Strict', received['Set-Cookie'])
        self.assertTrue((self.root / 'access.log').exists())
        logged = (self.root / 'access.log').read_text()
        self.assertNotIn(marker, logged)
        self.assertNotIn('/v1/', logged)
        self.assertNotIn('127.0.0.1', logged)
        self.assertTrue(logged.strip())

    def test_05_exact_allowlist_methods_and_acme(self):
        self.assertEqual(self.request('GET', '/index.html')[0], 200)
        for path in ('/health', '/v1/health', '/v1/auth/passkey/login/verify/extra',
                     '/v1/auth/passkey/delete', '/api.env', '/.git/config', '/universe.json/extra'):
            self.assertEqual(self.request('GET', path)[0], 404, path)
        for path in (PASSKEY + 'login/options', PASSKEY + 'login/verify', '/v1/auth/login'):
            self.assertEqual(self.request('GET', path)[0], 405)
        self.assertEqual(self.request('POST', '/universe.json')[0], 404)
        self.assertEqual(self.request('POST', '/v1/me')[0], 405)
        status, headers, _ = self.request('GET', '/example?q=synthetic', plain=True)
        self.assertEqual(status, 301)
        self.assertEqual(headers['Location'], 'https://localhost/example?q=synthetic')
        status, _, body = self.request('GET', '/.well-known/acme-challenge/synthetic', plain=True)
        self.assertEqual((status, body), (200, b'synthetic-acme'))

    user = {'Cookie': 'session=synthetic-valid', 'Origin': 'https://localhost',
            'X-Jetpack-CSRF': '1', 'X-Jetpack-Account': 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee'}
    device = {'Authorization': 'Pairing ' + 'A' * 43 + '='}
    inventory = '/v1/devices'
    unlink = inventory + '/aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee'
    shared = ('/v1/pairings/status', '/v1/pairings/cancel')
    user_only = ('/v1/pairings/lookup', '/v1/pairings/approve', '/v1/devices/pair')
    confirm = '/v1/pairings/confirm'
    create = '/v1/pairings'
    device_auth = (inventory + '/challenge', inventory + '/token')

    def test_05_device_auth(self):
        self.backend.capture = []
        self.addCleanup(setattr, self.backend, 'capture', None)
        payload = b'{"proof":"synthetic-private"}'
        for path in self.device_auth:
            with self.subTest(path=path):
                self.backend.capture.clear()
                status, response, body = self.request('POST', path, payload, {
                    'Content-Type': 'application/json', 'X-Real-IP': '192.0.2.1', 'X-Forwarded-For': '192.0.2.2'})
                self.assertEqual(status, 200)
                self.assertEqual(response.get('Cache-Control'), 'no-store')
                self.assertEqual(json.loads(body)['real'], ['127.0.0.1'])
                self.assertEqual(json.loads(body)['forwarded'], ['127.0.0.1'])
                [(method, target, headers, received)] = self.backend.capture
                self.assertEqual((method, target, dict(headers)['Content-Type'], received),
                                 ('POST', path, 'application/json', payload))
                self.assertEqual(self.request('POST', path, 'x' * 4097)[0], 413)
                # The API must be able to distinguish an empty field from absence.
                self.backend.capture.clear()
                self.request('POST', path, payload, {'Authorization': ''})
                [(_, _, forwarded, _)] = self.backend.capture
                self.assertEqual([v for k, v in forwarded if k.lower() == 'authorization'], [''])
            for key, value in self.user.items():
                with self.subTest(path=path, header=key):
                    self.assertEqual(self.request('POST', path, headers={key: value})[0], 401)
            for target in (path + '?', path + '?q=1', path + '/', path + '/extra', path.upper(),
                           path.replace('/devices/', '/devices//'), path.replace('/devices/', '/%64evices/')):
                self.assertEqual(self.request('POST', target)[0], 404, target)

    def test_05_pairing(self):
        routes = [('POST', self.create, {}), ('GET', self.inventory, self.user),
                  ('DELETE', self.unlink, self.user)]
        routes.extend(('POST', path, self.user) for path in (*self.user_only, *self.shared))
        routes.extend(('POST', path, self.device) for path in (self.confirm, *self.shared))
        for method, path, headers in routes:
            with self.subTest(method=method, path=path, device=headers == self.device):
                payload = 'synthetic-private-proof' if method == 'POST' else ''
                status, response, body = self.request(method, path, payload, {
                    **headers, 'X-Real-IP': '192.0.2.1', 'X-Forwarded-For': '192.0.2.2'})
                self.assertEqual(status, 200)
                self.assertEqual(response.get('Cache-Control'), 'no-store')
                self.assertEqual(json.loads(body), {
                    'method': method, 'path': path, 'length': len(payload), 'proto': 'https',
                    'real': ['127.0.0.1'], 'forwarded': ['127.0.0.1'],
                    'authorization': headers.get('Authorization', ''), 'cookie': headers.get('Cookie', ''),
                    'account': headers.get('X-Jetpack-Account', ''), 'csrf': headers.get('X-Jetpack-CSRF', ''),
                    'origin': headers.get('Origin', '')})
        status, _, body = self.request('GET', '/v1/me', headers={**self.user, **self.device})
        self.assertEqual(status, 200)  # Existing browser-only behavior is unchanged.
        self.assertEqual(json.loads(body)['authorization'], '')
        for line in (self.root / 'access.log').read_text().splitlines():
            self.assertRegex(line, r'^\d{3} \d+ \d+\.\d+$')

    def test_05_pairing_principal_boundary(self):
        for path in (self.create, *self.device_auth, self.confirm, *self.shared, *self.user_only, self.inventory, self.unlink):
            method = 'GET' if path == self.inventory else 'DELETE' if path == self.unlink else 'POST'
            invalid = [{**self.user, 'X-Jetpack-CSRF': '0'},
                       {**self.user, **self.device}, {**self.user, 'Authorization': 'Bearer synthetic'},
                       {'Authorization': 'Bearer synthetic'}, {'Authorization': 'Pairing'},
                       {**self.device, 'Cookie': self.user['Cookie']},
                       {**self.device, 'X-Jetpack-Account': self.user['X-Jetpack-Account']},
                       {**self.device, 'X-Jetpack-CSRF': '1'}]
            if path not in (self.create, *self.device_auth):
                invalid.append({})
            if path in (self.create, *self.device_auth, self.confirm):
                invalid.append(self.user)
            if path not in (self.confirm, *self.shared):
                invalid.append(self.device)
            for key in ('Cookie', 'X-Jetpack-CSRF', 'X-Jetpack-Account'):
                invalid.append({k: v for k, v in self.user.items() if k != key})
            for index, headers in enumerate(invalid):
                with self.subTest(path=path, case=index):
                    if headers.get('Authorization'):
                        time.sleep(.055)  # Keep the internal debit below the general rate limit.
                    status, response, _ = self.request(method, path, headers=headers)
                    self.assertEqual(status, 401)
                    self.assertEqual(response.get('Cache-Control'), 'no-store')
            for wrong in {'POST', 'GET', 'DELETE', 'HEAD', 'PUT'} - {method}:
                self.assertEqual(self.request(wrong, path)[0], 405, (wrong, path))

    def test_05_pairing_exact_targets(self):
        for path in (self.create + '/', self.create + '/reset', self.confirm + '/extra',
                     self.create + '//confirm', self.create + '/%63onfirm', self.confirm + '?secret=synthetic',
                     self.inventory + '/', self.inventory + '/not-a-uuid', self.unlink[:-1], self.unlink + '/extra'):
            with self.subTest(path=path):
                self.assertEqual(self.request('POST', path, headers=self.device)[0], 404)
        self.assertEqual(self.request('POST', self.create, 'x' * 4097)[0], 413)

    def test_05_pairing_rejection_debit(self):
        self.backend.capture = []
        self.addCleanup(setattr, self.backend, 'capture', None)
        self.addCleanup(setattr, self.backend, 'invalid_status', 401)
        headers = {**self.user, **self.device, 'X-Real-IP': '192.0.2.1', 'Host': 'synthetic.invalid',
                   'X-Forwarded-For': '192.0.2.2', 'X-Extra': 'synthetic-private', 'Content-Type': 'application/json'}
        expected = ('POST', INVALID, [('Connection', 'close'), ('Host', f'127.0.0.1:{self.backend.server_port}'),
                                      ('X-Real-IP', '127.0.0.1')], b'')
        for path in (self.create, *self.device_auth, self.confirm, *self.shared, *self.user_only, self.inventory, self.unlink):
            method = 'GET' if path == self.inventory else 'DELETE' if path == self.unlink else 'POST'
            with self.subTest(path=path):
                self.backend.capture.clear()
                status, response, body = self.request(method, path, 'synthetic-private', headers)
                self.assertEqual(self.backend.capture, [expected])
                self.assertEqual((status, body), (401, b'{"error":"unauthorized"}'))
                self.assertEqual(response.get('Cache-Control'), 'no-store')

        self.backend.capture.clear()
        self.backend.invalid_status = 429
        for method, path, sent, expected_status in (
                ('POST', INVALID, headers, 404), ('GET', INVALID, {}, 404),
                ('POST', self.confirm + '?secret=synthetic', headers, 404),
                ('GET', self.confirm, headers, 405), ('POST', self.confirm, self.user, 401),
                ('GET', self.inventory, {}, 401)):
            self.assertEqual(self.request(method, path, headers=sent)[0], expected_status)
        self.assertEqual(self.backend.capture, [])
        for authorization in ('Bearer synthetic', 'Pairing', 'Basic synthetic'):
            self.backend.capture.clear()
            status, response, body = self.request('POST', self.shared[0], 'synthetic-private',
                                                  {**headers, 'Authorization': authorization})
            self.assertEqual((status, response.get('Retry-After'), body), (429, '37', b'{"error":"throttled"}'))
            self.assertEqual(response.get('Cache-Control'), 'no-store')
            self.assertEqual(self.backend.capture, [expected])

        # A device request rejected by the API has already consumed its debit.
        self.backend.capture.clear()
        status, _, _ = self.request('POST', self.confirm, 'synthetic-invalid-secret', self.device)
        self.assertEqual(status, 401)
        self.assertEqual([request[1] for request in self.backend.capture], [self.confirm])
        for line in (self.root / 'access.log').read_text().splitlines():
            self.assertRegex(line, r'^\d{3} \d+ \d+\.\d+$')

    append = '/v1/missions/append'
    finalize = '/v1/missions/finalize'
    upload = {'Authorization': 'Bearer ' + '+/' + 'A' * 41,
              'Content-Type': 'application/octet-stream',
              'X-Jetpack-Mission': 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee'}

    def test_05_discoveries(self):
        path = '/v1/device/discoveries'
        auth = {'Authorization': self.upload['Authorization']}
        log = self.root / 'access.log'
        before = log.read_bytes()
        status, headers, body = self.request('GET', path, headers=auth)
        self.assertEqual(status, 200)
        self.assertEqual(headers.get('Cache-Control'), 'no-store')
        packet = json.loads(body)
        self.assertEqual(packet['authorization'], auth['Authorization'])
        self.assertEqual(packet['path'], path)
        self.assertEqual(packet['real'], ['127.0.0.1'])
        for fields in ({}, self.user, self.device, {'Authorization': 'Bearer short'},
                       *(auth | {key: 'x'} for key in ('Cookie', 'Origin', 'Sec-Fetch-Site',
                                                       'X-Jetpack-Account', 'X-Jetpack-CSRF'))):
            self.assertEqual(self.request('GET', path, headers=fields)[0], 401)
        for method in ('POST', 'HEAD', 'DELETE'):
            self.assertEqual(self.request(method, path, headers=auth)[0], 405)
        for target in (path + '?x', '/v1/device/%64iscoveries', '/v1/device//discoveries'):
            self.assertEqual(self.request('GET', target, headers=auth)[0], 404)
        self.assertEqual(log.read_bytes(), before)
        self.assertEqual(self.request('GET', path + '/', headers=auth)[0], 404)

    def test_05_mission_no_disk_buffer(self):
        config = (self.root / 'nginx.conf').read_text()
        location = config.split('location ~ "^/v1/missions(', 1)[1].split('\n    }', 1)[0]
        self.assertIn('proxy_max_temp_file_size 0;', location)

    def test_05_mission_reads(self):
        log = self.root / 'access.log'
        before = log.read_bytes()
        for path in ('/v1/missions', '/v1/missions/abcdefab-1234-4234-8234-123456789ABC'):
            with self.subTest(path=path):
                status, headers, body = self.request('GET', path, headers=self.user)
                self.assertEqual(status, 200)
                self.assertEqual(headers.get('Cache-Control'), 'no-store')
                packet = json.loads(body)
                self.assertEqual(packet['path'], path)
                self.assertEqual(packet['cookie'], self.user['Cookie'])
                self.assertEqual(packet['account'], self.user['X-Jetpack-Account'])
                self.assertEqual(packet['csrf'], '1')
                self.assertEqual(packet['real'], ['127.0.0.1'])
                self.assertEqual(self.request('HEAD', path, headers=self.user)[0], 405)
                self.assertEqual(self.request('POST', path, headers=self.user)[0], 405)
                for invalid in ({}, self.device, {**self.user, 'Authorization': 'Bearer synthetic'},
                                {**self.user, 'X-Jetpack-CSRF': '0'}, {**self.user, 'X-Jetpack-Account': ''}):
                    self.assertEqual(self.request('GET', path, headers=invalid)[0], 401)
                self.assertEqual(self.request('GET', path + '?x', headers=self.user)[0], 404)
        self.assertEqual(log.read_bytes(), before)
        for invalid in ('/v1//missions', '/v1/%6dissions', '/v1/missions/', '/v1/missions/invalid',
                        '/v1/missions/abcdefab-1234-4234-8234-123456789abc/extra'):
            self.assertEqual(self.request('GET', invalid, headers=self.user)[0], 404)

    def test_05_upload_routes(self):
        self.backend.capture = []
        self.addCleanup(setattr, self.backend, 'capture', None)
        for path, data, fields in ((self.append, bytes(range(256)) * 256, {'X-Jetpack-Offset': '0'}),
                                   (self.finalize, b'', {'X-Jetpack-Size': '65536', 'X-Jetpack-SHA256': 'a' * 64})):
            with self.subTest(path=path):
                sent = {**self.upload, **fields}
                status, response, body = self.request('POST', path, data, {
                    **sent, 'X-Real-IP': '192.0.2.1', 'X-Forwarded-For': '192.0.2.2'})
                self.assertEqual(status, 200)
                self.assertEqual(response.get('Cache-Control'), 'no-store')
                method, target, headers, received = self.backend.capture.pop()
                self.assertEqual((method, target, received), ('POST', path, data))
                for name, value in sent.items():
                    self.assertEqual([v for k, v in headers if k.lower() == name.lower()], [value])
                packet = json.loads(body)
                self.assertEqual((packet['real'], packet['forwarded'], packet['proto']),
                                 (['127.0.0.1'], ['127.0.0.1'], 'https'))
                for wrong in ('GET', 'HEAD', 'DELETE', 'PUT', 'OPTIONS'):
                    self.assertEqual(self.request(wrong, path, headers=sent)[0], 405)
                for target in (path + '?', path + '?q=private', path + '/', path + '/extra', path.upper(),
                               path.replace('/missions/', '/missions//'), path.replace('missions', '%6dissions')):
                    self.assertEqual(self.request('POST', target, data[:1], sent)[0], 404, target)
                self.assertEqual(self.backend.capture, [])


    def test_05_upload_principal(self):
        self.backend.capture = []
        self.addCleanup(setattr, self.backend, 'capture', None)
        for path in (self.append, self.finalize):
            good = dict(self.upload)
            if path == self.append:
                good['X-Jetpack-Offset'] = '0'
            else:
                good.update({'X-Jetpack-Size': '82', 'X-Jetpack-SHA256': 'a' * 64})
            data = b'private' if path == self.append else b''
            invalid = [{}, self.device, {'Authorization': 'Basic synthetic'},
                       {'Authorization': 'Bearer malformed token'}, self.user,
                       *({k: v} for k, v in self.user.items()), {'Sec-Fetch-Site': 'same-origin'}]
            for index, extra in enumerate(invalid):
                sent = {**good, **extra}
                if not extra:
                    del sent['Authorization']
                with self.subTest(path=path, case=index):
                    status, headers, _ = self.request('POST', path, data, sent)
                    self.assertEqual(status, 401)
                    self.assertEqual(headers.get('Cache-Control'), 'no-store')
        self.assertEqual(len(self.backend.capture), 0)


    def test_05_upload_body(self):
        self.backend.capture = []
        self.addCleanup(setattr, self.backend, 'capture', None)
        for path, data, extra, expected in (
                (self.append, b'', {}, 400), (self.append, iter([b'x']), {}, 400),
                (self.append, b'x' * 65537, {}, 413),
                (self.finalize, b'x', {}, 400), (self.finalize, iter([b'x']), {}, 400),
                (self.append, b'x', {'Content-Encoding': 'gzip'}, 415),
                (self.finalize, b'', {'Content-Type': 'text/plain'}, 415)):
            with self.subTest(path=path, expected=expected):
                status, headers, _ = self.request('POST', path, data, {**self.upload, **extra})
                self.assertEqual(status, expected)
                self.assertEqual(headers.get('Cache-Control'), 'no-store')
        self.assertEqual(len(self.backend.capture), 0)


    def test_05_upload_admission(self):
        # Hold two uploads after header admission, before proxying the body.
        self.backend.capture = []
        self.addCleanup(setattr, self.backend, 'capture', None)
        pending = []
        for _ in range(2):
            sock = self.context.wrap_socket(socket.create_connection(('127.0.0.1', self.https), timeout=5),
                                            server_hostname='localhost')
            self.addCleanup(sock.close)
            headers = ''.join(f'{k}: {v}\r\n' for k, v in self.upload.items())
            sock.sendall((f'POST {self.append} HTTP/1.1\r\nHost: localhost\r\n{headers}'
                          'X-Jetpack-Offset: 0\r\nContent-Length: 42\r\nExpect: 100-continue\r\n\r\n').encode())
            self.assertIn(b' 100 ', sock.recv(4096))
            pending.append(sock)
        status, response, _ = self.request('POST', self.finalize, b'', self.upload)
        self.assertEqual(status, 429)
        self.assertEqual(response.get('Cache-Control'), 'no-store')
        self.assertEqual(self.request('GET', '/')[0], 200)
        start = time.monotonic()
        for sock in pending:
            packet = sock.recv(4096)
            self.assertTrue(not packet or b' 408 ' in packet)
        self.assertLess(time.monotonic() - start, 4.2)
        self.assertEqual(self.backend.capture, [])
        self.assertEqual(self.request('POST', self.finalize, b'', self.upload)[0], 200)


    def test_05_upload_throttle(self):
        statuses = [self.request('POST', path, b'x' if path == self.append else b'', self.upload)[0]
                    for _ in range(10) for path in (self.append, self.finalize)]
        self.assertIn(200, statuses)
        self.assertIn(429, statuses)
        self.assertEqual(self.request('GET', '/')[0], 200)
        time.sleep(2.4)
        self.assertEqual(self.request('POST', self.append, b'x', self.upload)[0], 200)


    def test_05_upload_no_access_log(self):
        log = self.root / 'access.log'
        before = log.read_bytes()
        for path, data in ((self.append, b'synthetic-private'), (self.finalize, b'')):
            self.assertEqual(self.request('POST', path, data, self.upload)[0], 200)
            self.assertEqual(self.request('POST', path + '?private', data, self.upload)[0], 404)
            self.assertEqual(self.request('POST', path, data, {**self.user, **self.upload})[0], 401)
        self.assertEqual(log.read_bytes(), before)


    def test_06_upstream_timeout(self):
        start = time.monotonic()
        status, headers, body = self.request('GET', '/v1/me', headers={'Cookie': 'session=synthetic-slow-timeout'})
        self.assertEqual(status, 504)
        self.assertLess(time.monotonic() - start, 11.5)
        self.assertEqual(headers.get('Cache-Control'), 'no-store')
        self.assertNotIn(b'synthetic-private-fixture', body)
        status, _, _ = self.request('GET', '/v1/me', headers={'Cookie': 'session=synthetic-valid'})
        self.assertEqual(status, 200)

    def test_07_slow_request_timeouts(self):
        for packet in (b'GET / HTTP/1.1\r\nHost: localhost\r\nX-Incomplete: ',
                       b'POST /v1/auth/login HTTP/1.1\r\nHost: localhost\r\nContent-Length: 100\r\n\r\nx'):
            with self.subTest(packet=packet[:20]):
                with socket.create_connection(('127.0.0.1', self.https), timeout=6) as raw:
                    with self.context.wrap_socket(raw, server_hostname='localhost') as conn:
                        conn.settimeout(4.5)
                        conn.sendall(packet)
                        start = time.monotonic()
                        try:
                            response = conn.recv(4096)
                        except TimeoutError:
                            self.fail('nginx did not bound the incomplete request')
                        self.assertTrue(not response or b' 408 ' in response, response[:60])
                        self.assertLess(time.monotonic() - start, 4.2)

    def test_08_auth_rate_limit(self):
        statuses = [self.request('POST', PASSKEY + 'login/options', '{}', paced=False)[0] for _ in range(24)]
        self.assertIn(200, statuses)
        self.assertIn(429, statuses)
        time.sleep(2.4)
        self.assertEqual(self.request('POST', PASSKEY + 'login/options', '{}')[0], 200)
        self.assertEqual(self.request('GET', '/')[0], 200)

    def test_09_connection_limit(self):
        time.sleep(2.4)
        with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
            futures = [pool.submit(self.request, 'GET', '/v1/me', None,
                                   {'Cookie': 'session=synthetic-slow'}) for _ in range(8)]
            time.sleep(.3)
            status, headers, _ = self.request('GET', '/v1/me', headers={'Cookie': 'session=synthetic-valid'})
            self.assertEqual(status, 429)
            self.assertEqual(headers.get('Cache-Control'), 'no-store')
            self.assertEqual([future.result()[0] for future in futures], [200] * 8)
        self.assertEqual(self.request('GET', '/v1/me', headers={'Cookie': 'session=synthetic-valid'})[0], 200)

    def test_10_backend_outage_fails_closed(self):
        self.assertEqual(self.request('GET', '/v1/me', headers={'Cookie': 'session=synthetic-valid'})[0], 200)
        self.backend.shutdown()
        self.backend.server_close()
        status, headers, _ = self.request('POST', self.confirm, headers={**self.user, **self.device})
        self.assertEqual(status, 502)
        self.assertEqual(headers.get('Cache-Control'), 'no-store')
        for path, expected in (('/universe.json', 404), ('/v1/me', 502)):
            status, headers, body = self.request('GET', path, headers={'Cookie': 'session=synthetic-valid'})
            self.assertEqual(status, expected)
            self.assertEqual(headers.get('Cache-Control'), 'no-store')
            self.assertNotIn(b'synthetic-private-fixture', body)
        self.assertEqual(self.request('GET', '/')[0], 200)

    def test_11_general_rate_limit(self):
        time.sleep(2.4)
        statuses = [self.request('GET', '/')[0] for _ in range(64)]
        self.assertIn(200, statuses)
        self.assertIn(429, statuses)
        time.sleep(2.4)
        self.assertEqual(self.request('GET', '/')[0], 200)


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--mode', choices=('baseline', 'candidate'), default='candidate')
    parser.add_argument('tests', nargs='*')
    args = parser.parse_args()
    MODE = args.mode
    unittest.main(argv=[__file__] + args.tests, verbosity=2)
