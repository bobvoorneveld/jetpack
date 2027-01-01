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
import time
from types import SimpleNamespace
import uuid
import zlib

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from pairing_chain import gateway, port, supervise_browser

HERE = Path(__file__).resolve().parent
API = HERE.parents[1] / 'apps/api'
WEB = API.parent / 'web'


def enroll(post, reader, origin):
    key = Ed25519PrivateKey.generate()
    public = key.public_key().public_bytes_raw()
    fingerprint = hashlib.sha256(public).digest()
    owner = reader | {'Origin': origin}
    invite = post('pairings', {'name': 'Synthetic', 'model': 'Bench', 'publicKey': b64encode(public).decode()},
                  expected=201)
    ref = {'id': invite['id']}
    device = {'Authorization': 'Pairing ' + invite['deviceSecret']}
    found = post('pairings/lookup', {'code': invite['code']}, owner)
    assert found['id'] == invite['id']
    assert found['fingerprint'] == invite['fingerprint'] == b64encode(fingerprint).decode()
    approved = post('pairings/approve', ref | {'fingerprint': found['fingerprint']}, owner)
    challenge = post('pairings/status', ref, device)
    assert approved['state'] == challenge['state'] == 'approved'
    assert challenge['audience'] == origin and challenge['comparison'] == approved['comparison']
    message = (b'jetpack:p4:physical-accept:v1\0' + origin.encode() + b'\0' + b64decode(invite['id'])
               + b64decode(challenge['approvalId']) + fingerprint + b64decode(challenge['nonce'])
               + approved['comparison'].encode() + invite['expiresAt'].to_bytes(8, 'big'))
    proof = ref | {'signature': b64encode(key.sign(message)).decode()}
    assert post('pairings/confirm', proof, device) == {'state': 'confirmed'}
    receipt = post('devices/pair', ref, owner, 201)
    assert receipt['fingerprint'] == found['fingerprint']
    return key.private_bytes_raw(), uuid.UUID(receipt['deviceId'])


def boot(post, identity, origin, device_id, check_denials=False):
    key = Ed25519PrivateKey.from_private_bytes(identity)
    fingerprint = hashlib.sha256(key.public_key().public_bytes_raw()).digest()
    start = {'fingerprint': b64encode(fingerprint).decode()}
    if check_denials:
        post('devices/challenge', start, {'Authorization': ''}, 401)
    packet = post('devices/challenge', start)
    assert packet['audience'] == origin
    message = (b'jetpack:p3:device-access:v1\0' + origin.encode() + b'\0' + fingerprint
               + b64decode(packet['nonce']) + packet['expiresAt'].to_bytes(8, 'big'))
    proof = {'nonce': packet['nonce'], 'signature': b64encode(key.sign(message)).decode()}
    if check_denials:
        post('devices/token', proof, {'Authorization': ''}, 401)
    issued = post('devices/token', proof)
    assert set(issued) == {'token', 'expiresAt', 'deviceId'}
    assert uuid.UUID(issued['deviceId']) == device_id
    if check_denials:
        post('devices/token', proof, expected=401)
    return packet['nonce'], {'Authorization': 'Bearer ' + issued['token']}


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
        port_number = port()
        enabled = enabled | {'JETPACK_AUTH_ORIGIN': f'https://localhost:{port_number}'}
        with tempfile.TemporaryDirectory(dir=os.environ.get('TMPDIR')) as work, running(**enabled):
            root = Path(work)
            args = SimpleNamespace(template=HERE / 'gateway.conf.in', dist=root / 'public')
            args.dist.mkdir()
            (args.dist / 'index.html').write_bytes((WEB / 'dist/index.html').read_bytes())
            with gateway(root, port_number, api_port, args) as cert:
                context = ssl.create_default_context(cafile=str(cert))

                origin = enabled['JETPACK_AUTH_ORIGIN']
                from mission_smoke import ORIGINAL
                # Keep the paused synthetic frames but give every run a new JPMF identity and CRC.
                mission = uuid.uuid4()
                header = ORIGINAL[:8] + mission.bytes + ORIGINAL[24:44]
                recording = header + struct.pack('<I', zlib.crc32(header)) + ORIGINAL[48:]

                def exchange(method, path, fields, expected=200, body=None, *, discard=False):
                    # Append, finalize and discoveries share the gateway's five requests/second budget.
                    if path in ('/v1/missions/append', '/v1/missions/finalize', '/v1/device/discoveries'):
                        time.sleep(0.21)
                    conn = http.client.HTTPSConnection('localhost', port_number, context=context, timeout=10)
                    try:
                        conn.request(method, path, body, fields)
                        response = conn.getresponse()
                        if discard:
                            response.close()
                            return
                        assert response.status == expected, (method, path, response.status, expected)
                        assert response.getheader('Cache-Control') == 'no-store'
                        data = response.read()
                        if expected == 204:
                            return response.getheader('Set-Cookie').split(';')[0]
                        assert response.getheader('Set-Cookie') is None
                        if expected in (200, 201):
                            if path == '/v1/device/discoveries':
                                assert response.getheader('Content-Type') == 'application/octet-stream'
                                return data
                            return json.loads(data)
                    finally:
                        conn.close()

                def post(route, payload, fields=None, expected=200):
                    return exchange('POST', '/v1/' + route, {'Content-Type': 'application/json'} | (fields or {}),
                                    expected, json.dumps(payload))

                def login(email, account):
                    cookie = exchange('POST', '/v1/auth/login', headers | {'Origin': origin}, 204,
                                      json.dumps({'email': email, 'password': 'synthetic-only'}))
                    return {'Cookie': cookie, 'X-Jetpack-CSRF': '1', 'X-Jetpack-Account': str(account)}

                reader = login('alice@example.test', user)
                outsider = login('bob@example.test', other)
                collection = '/v1/missions'
                detail = collection + '/' + str(mission)
                identity, device_id = enroll(post, reader, origin)
                upload = {'X-Jetpack-Mission': str(mission), 'Content-Type': 'application/octet-stream'}
                discoveries = '/v1/device/discoveries'

                def append(session, offset, chunk):
                    fields = session | upload | {'X-Jetpack-Offset': str(offset)}
                    reply = exchange('POST', collection + '/append', fields, body=chunk)
                    assert set(reply) == {'nextOffset'} and type(reply['nextOffset']) is int
                    return reply['nextOffset']

                nonce, bearer = boot(post, identity, origin, device_id, check_denials=True)
                assert append(bearer, 0, recording[:73]) == 73
                assert exchange('GET', collection, reader)['missions'] == []
                empty = struct.pack('<4sQII', b'JPD1', 1, 0, 0)
                assert exchange('GET', discoveries, bearer) == empty + hashlib.sha256(empty).digest()
                exchange('GET', discoveries, reader, 401)
                exchange('GET', discoveries, bearer | reader, 401)
                # Only the test observer remembers evidence of the old session, never the resume offset.
                previous = hashlib.sha256(bearer['Authorization'].encode()).digest()
                del bearer
                fresh, bearer = boot(post, identity, origin, device_id)
                assert fresh != nonce and hashlib.sha256(bearer['Authorization'].encode()).digest() != previous
                scope = f"user_id='{user}' AND device_id='{device_id}' AND mission_id='{mission}'"
                assert sql(f"SELECT byte_offset, encode(payload,'hex') FROM public.mission_chunks WHERE {scope}") == (
                    '0|' + recording[:73].hex())
                offset = append(bearer, 0, recording[:73])
                assert offset == 73
                assert append(bearer, offset, recording[offset:]) == len(recording)
                digest = hashlib.sha256(recording).hexdigest()
                final = bearer | upload | {'X-Jetpack-Size': str(len(recording)), 'X-Jetpack-SHA256': digest}
                exchange('POST', collection + '/finalize', final | {'X-Jetpack-SHA256': '0' * 64}, 409)
                assert exchange('GET', collection, reader)['missions'] == []
                exchange('POST', collection + '/finalize', final, discard=True)
                # Observe the commit independently before retrying without a receipt.
                committed = exchange('GET', collection, reader)
                assert [m['id'] for m in committed['missions']] == [str(mission).upper()], 'first finalize not committed'
                assert exchange('POST', collection + '/finalize', final) == {
                    'mission': str(mission), 'size': len(recording), 'sha256': digest}
                print('PASS P4 enrollment, fresh P3 after simulated reboot, chunk resume and lost receipt retry')
                for path in (collection, detail):
                    exchange('GET', path, bearer, 401)
                    exchange('GET', path, reader | bearer, 401)
                    exchange('GET', path, reader | {'Authorization': ''}, 401)
                    exchange('GET', path, reader | {'Cookie': outsider['Cookie']}, 401)
                index = exchange('GET', collection, reader)
                assert index == committed
                assert exchange('GET', collection, outsider)['missions'] == []
                exchange('GET', detail, outsider, 404)
                track = exchange('GET', detail, reader)
                assert track['accountId'] == str(user).upper() and track['id'] == str(mission).upper()
                assert list(map(len, track['segments'])) == [5, 2]
                exchange('GET', '/universe.json', reader, 404)
                print('PASS TLS device upload, owner login, index, paused track and account isolation')
                packed = struct.pack('<4sQIIiiii', b'JPD1', 2, 1, 1, -14568, 24685, -1821, 3086)
                for _ in range(2):
                    assert exchange('GET', discoveries, bearer) == packed + hashlib.sha256(packed).digest()
                sql(f"UPDATE devices SET revoked_at=now() WHERE id='{device_id}' AND user_id='{user}'")
                exchange('GET', discoveries, bearer, 401)
                print('PASS TLS P3 empty and finalized JPD1, stable retry and device revocation')
                expected = json.dumps(dict(index=index, track=track, other=str(other)))
                cmd = ['node', WEB / 'integration/missions.mjs', str(port_number), cert]
                worker = multiprocessing.get_context('fork').Process(
                    target=supervise_browser, args=(root, cmd, expected, False))
                worker.start()
                worker.join()
                assert worker.exitcode == 0, 'Mission browser chain failed'
                assert sql(f"SELECT count(*) FROM public.missions WHERE user_id='{user}'") == '1'
                assert sql(f"SELECT encode(sha256(original),'hex') FROM public.missions WHERE {scope}") == digest
                assert sql(f"SELECT count(*) FROM public.mission_chunks WHERE {scope}") == '0'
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
