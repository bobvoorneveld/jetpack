"""Exercise P3 and the Mission dashboard via local TLS nginx, Swift and disposable PostgreSQL."""
from base64 import b64decode, b64encode
import hashlib
import http.client
import json
import multiprocessing
import os
from pathlib import Path
import runpy
import ssl
import struct
import sys
import tempfile
from types import SimpleNamespace

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from pairing_chain import gateway, port, supervise_browser

HERE = Path(__file__).resolve().parent
API = HERE.parents[1] / 'apps/api'
WEB = API.parent / 'web'


def main():
    if not __debug__:
        raise RuntimeError('Assertions required')
    api_port = port()
    os.chdir(API)
    os.environ.update(JETPACK_TEST_PORT=str(api_port), JETPACK_P3_ONLY='1', JETPACK_BROWSER_TEST='0')
    sys.path.insert(0, str(API / 'infra'))
    import p4_smoke
    import smoke
    smoke.docker('image', 'inspect', 'postgres:16', '--format', '{{.Id}}')
    checked = False

    def exercise(sql, running, enabled, request, headers, user, other):
        nonlocal checked
        key = Ed25519PrivateKey.generate()
        public = key.public_key().public_bytes_raw()
        fingerprint = hashlib.sha256(public).digest()
        sql(f"INSERT INTO devices(user_id, public_key, name, model) "
            f"VALUES ('{user}', decode('{public.hex()}', 'hex'), 'Synthetic', 'Bench')")
        port_number = port()
        enabled = enabled | {'JETPACK_AUTH_ORIGIN': f'https://localhost:{port_number}'}
        with tempfile.TemporaryDirectory(dir=os.environ.get('TMPDIR')) as work, running(**enabled):
            root = Path(work)
            args = SimpleNamespace(template=HERE / 'gateway.conf.in', dist=root / 'public')
            args.dist.mkdir()
            (args.dist / 'index.html').write_bytes((WEB / 'dist/index.html').read_bytes())
            with gateway(root, port_number, api_port, args) as cert:
                context = ssl.create_default_context(cafile=str(cert))

                def post(route, payload, expected, empty=False):
                    fields = {'Content-Type': 'application/json'}
                    if empty:
                        fields['Authorization'] = ''
                    conn = http.client.HTTPSConnection('localhost', port_number, context=context, timeout=10)
                    try:
                        conn.request('POST', '/v1/devices/' + route, json.dumps(payload), fields)
                        response = conn.getresponse()
                        assert response.status == expected, (route, response.status, expected)
                        assert response.getheader('Set-Cookie') is None
                        assert 'no-store' in response.getheader('Cache-Control', '')
                        return json.loads(response.read())
                    finally:
                        conn.close()

                start = {'fingerprint': b64encode(fingerprint).decode()}
                post('challenge', start, 401, empty=True)
                packet = post('challenge', start, 200)
                assert packet['audience'] == enabled['JETPACK_AUTH_ORIGIN']
                message = (b'jetpack:p3:device-access:v1\0' + packet['audience'].encode() + b'\0'
                           + fingerprint + b64decode(packet['nonce']) + packet['expiresAt'].to_bytes(8, 'big'))
                proof = {'nonce': packet['nonce'], 'signature': b64encode(key.sign(message)).decode()}
                post('token', proof, 401, empty=True)
                issued = post('token', proof, 200)
                assert set(issued) == {'token', 'expiresAt'}
                post('token', proof, 401)

                from mission_smoke import MISSION, ORIGINAL, PROBE
                assert ORIGINAL != PROBE

                def exchange(method, path, fields, expected=200, body=None):
                    conn = http.client.HTTPSConnection('localhost', port_number, context=context, timeout=10)
                    try:
                        conn.request(method, path, body, fields)
                        response = conn.getresponse()
                        assert response.status == expected, (method, response.status, expected)
                        assert response.getheader('Cache-Control') == 'no-store'
                        data = response.read()
                        if expected == 204:
                            return response.getheader('Set-Cookie').split(';')[0]
                        assert response.getheader('Set-Cookie') is None
                        if expected == 200:
                            if path == '/v1/device/discoveries':
                                assert response.getheader('Content-Type') == 'application/octet-stream'
                                return data
                            return json.loads(data)
                    finally:
                        conn.close()

                def login(email, account):
                    cookie = exchange('POST', '/v1/auth/login', headers | {'Origin': packet['audience']}, 204,
                                      json.dumps({'email': email, 'password': 'synthetic-only'}))
                    return {'Cookie': cookie, 'X-Jetpack-CSRF': '1', 'X-Jetpack-Account': str(account)}

                reader = login('alice@example.test', user)
                outsider = login('bob@example.test', other)
                collection = '/v1/missions'
                detail = collection + '/' + str(MISSION)
                bearer = {'Authorization': 'Bearer ' + issued['token']}
                upload = bearer | {'X-Jetpack-Mission': str(MISSION), 'Content-Type': 'application/octet-stream'}
                for _ in range(2):
                    assert exchange('POST', collection + '/append', upload | {'X-Jetpack-Offset': '0'},
                                    body=ORIGINAL) == {'nextOffset': len(ORIGINAL)}
                assert exchange('GET', collection, reader)['missions'] == []
                discoveries = '/v1/device/discoveries'
                empty = struct.pack('<4sQII', b'JPD1', 1, 0, 0)
                assert exchange('GET', discoveries, bearer) == empty + hashlib.sha256(empty).digest()
                exchange('GET', discoveries, reader, 401)
                exchange('GET', discoveries, bearer | reader, 401)
                digest = hashlib.sha256(ORIGINAL).hexdigest()
                final = upload | {'X-Jetpack-Size': str(len(ORIGINAL)), 'X-Jetpack-SHA256': digest}
                exchange('POST', collection + '/finalize', final | {'X-Jetpack-SHA256': '0' * 64}, 409)
                assert exchange('POST', collection + '/finalize', final) == {
                    'mission': str(MISSION), 'size': len(ORIGINAL), 'sha256': digest}
                for path in (collection, detail):
                    exchange('GET', path, bearer, 401)
                    exchange('GET', path, reader | bearer, 401)
                    exchange('GET', path, reader | {'Authorization': ''}, 401)
                    exchange('GET', path, reader | {'Cookie': outsider['Cookie']}, 401)
                index = exchange('GET', collection, reader)
                assert [m['id'] for m in index['missions']] == [str(MISSION).upper()]
                assert exchange('GET', collection, outsider)['missions'] == []
                exchange('GET', detail, outsider, 404)
                track = exchange('GET', detail, reader)
                assert track['accountId'] == str(user).upper() and track['id'] == str(MISSION).upper()
                assert list(map(len, track['segments'])) == [5, 2]
                exchange('GET', '/universe.json', reader, 404)
                print('PASS TLS device upload, owner login, index, paused track and account isolation')
                packed = struct.pack('<4sQIIiiii', b'JPD1', 2, 1, 1, -14568, 24685, -1821, 3086)
                for _ in range(2):
                    assert exchange('GET', discoveries, bearer) == packed + hashlib.sha256(packed).digest()
                sql(f"UPDATE devices SET revoked_at=now() WHERE public_key=decode('{public.hex()}', 'hex')")
                exchange('GET', discoveries, bearer, 401)
                print('PASS TLS P3 empty and finalized JPD1, stable retry and device revocation')
                expected = json.dumps(dict(index=index, track=track, other=str(other)))
                cmd = ['node', WEB / 'integration/missions.mjs', str(port_number), cert]
                worker = multiprocessing.get_context('fork').Process(
                    target=supervise_browser, args=(root, cmd, expected, False))
                worker.start()
                worker.join()
                assert worker.exitcode == 0, 'Mission browser chain failed'
                assert sql(f"SELECT encode(sha256(original),'hex') FROM public.missions "
                           f"WHERE user_id='{user}' AND mission_id='{MISSION}'") == digest
                assert sql("SELECT bool_and(s.ssl) FROM pg_stat_ssl s JOIN pg_stat_activity a USING(pid) "
                           "WHERE a.usename='jetpack_api'") == 't'
                print('PASS PostgreSQL TLS and stored owner Mission matches finalized digest')
                checked = True

    p4_smoke.exercise = exercise
    runpy.run_path(str(API / 'infra/smoke.py'), run_name='__main__')
    assert checked
    print('PASS P3 TLS gateway: empty Authorization rejected, exchange succeeds once')


if __name__ == '__main__':
    main()
