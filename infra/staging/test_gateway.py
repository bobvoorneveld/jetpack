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

    def handle_request(self):
        body = self.rfile.read(int(self.headers.get('Content-Length', 0)))
        cookie = self.headers.get('Cookie', '')
        if 'slow' in cookie:
            time.sleep(12 if 'timeout' in cookie else 1)
        status = 200
        if self.path == '/v1/me':
            status = 200 if (cookie in ('session=synthetic-valid', 'session=synthetic-slow') or
                             self.headers.get('Authorization') == 'Bearer synthetic-valid') else 401
            if cookie == 'session=synthetic-forbidden':
                status = 403
        packet = json.dumps({'path': self.path, 'length': len(body),
                             'authorization': self.headers.get('Authorization', ''),
                             'cookie': cookie, 'proto': self.headers.get('X-Forwarded-Proto', '')}).encode()
        try:
            self.send_response(status)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Cache-Control', 'public, max-age=3600')
            if self.path.endswith('/login'):
                self.send_header('Set-Cookie', 'session=synthetic-valid; Secure; HttpOnly; SameSite=Strict; Path=/')
            self.send_header('Content-Length', str(len(packet)))
            self.end_headers()
            self.wfile.write(packet)
        except (BrokenPipeError, ConnectionResetError):
            pass


class Gateway(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.root = Path(tempfile.mkdtemp(prefix='jetpack-gateway-', dir=os.environ['TMPDIR']))
        cls.addClassCleanup(shutil.rmtree, cls.root)
        cls.backend = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Backend)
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
        template = HERE / ('baseline.conf.in' if MODE == 'baseline' else 'gateway.conf.in')
        text = template.read_text()
        values = {'HTTP_LISTEN': f'127.0.0.1:{cls.http}', 'HTTPS_LISTEN': f'127.0.0.1:{cls.https}',
                  'HTTP_IPV6_LISTEN': '', 'HTTPS_IPV6_LISTEN': '',
                  'SERVER_NAME': 'localhost', 'CERTIFICATE': str(cls.root / 'cert.pem'),
                  'CERTIFICATE_KEY': str(cls.root / 'key.pem'), 'PUBLIC_ROOT': str(cls.root / 'public'),
                  'PRIVATE_FIXTURE': str(cls.root / 'private/universe.json'), 'ACME_ROOT': str(cls.root / 'acme'),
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

    def test_03_cookie_gate(self):
        status, _, body = self.request('GET', '/universe.json', headers={'Cookie': 'session=synthetic-valid'})
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(body), {'synthetic-private-fixture': True})
        for cookie in ('', 'session=synthetic-revoked', 'session=synthetic-device', 'session=synthetic-expired'):
            with self.subTest(cookie=cookie):
                status, _, body = self.request('GET', '/universe.json', headers={
                    'Cookie': cookie, 'Authorization': 'Bearer synthetic-valid'})
                self.assertEqual(status, 401)
                self.assertNotIn(b'synthetic-private-fixture', body)
        self.assertEqual(self.request('GET', '/_session')[0], 404)
        self.assertEqual(self.request('GET', '/universe.json', headers={'Cookie': 'session=synthetic-forbidden'})[0], 403)
        self.assertEqual(self.request('GET', '/private/universe.json')[0], 404)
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
            if path == '/universe.json' and headers:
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
        self.assertEqual(self.request('POST', '/universe.json')[0], 405)
        self.assertEqual(self.request('POST', '/v1/me')[0], 405)
        status, headers, _ = self.request('GET', '/example?q=synthetic', plain=True)
        self.assertEqual(status, 301)
        self.assertEqual(headers['Location'], 'https://localhost/example?q=synthetic')
        status, _, body = self.request('GET', '/.well-known/acme-challenge/synthetic', plain=True)
        self.assertEqual((status, body), (200, b'synthetic-acme'))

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
        self.assertEqual(self.request('GET', '/universe.json', headers={'Cookie': 'session=synthetic-valid'})[0], 200)
        self.backend.shutdown()
        self.backend.server_close()
        for path, expected in (('/universe.json', 500), ('/v1/me', 502)):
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
