"""Exercise P3 through local TLS nginx, the real API and disposable PostgreSQL."""
from base64 import b64decode, b64encode
import hashlib
import http.client
import json
import os
from pathlib import Path
import runpy
import ssl
import sys
import tempfile
from types import SimpleNamespace

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from pairing_chain import gateway, port

HERE = Path(__file__).resolve().parent
API = HERE.parents[1] / 'apps/api'


def main():
    api_port = port()
    os.chdir(API)
    os.environ.update(JETPACK_TEST_PORT=str(api_port), JETPACK_P3_ONLY='1', JETPACK_BROWSER_TEST='0')
    sys.path.insert(0, str(API / 'infra'))
    import p4_smoke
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
                assert set(post('token', proof, 200)) == {'token', 'expiresAt'}
                post('token', proof, 401)
                checked = True

    p4_smoke.exercise = exercise
    runpy.run_path(str(API / 'infra/smoke.py'), run_name='__main__')
    assert checked
    print('PASS P3 TLS gateway: empty Authorization rejected, exchange succeeds once')


if __name__ == '__main__':
    main()
