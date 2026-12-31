"""Synthetic JPMF uploads through the disposable API and PostgreSQL only."""
import base64
from concurrent.futures import ThreadPoolExecutor
import hashlib
import http.client
import json
import secrets
import struct
from threading import Barrier
import uuid
import zlib

# Same frozen paused recording as MissionTests.swift, including the unknown extension.
PROBE = base64.b64decode(
    "SlBNRgEAMAASNFZ4EjRCNII0EjRWeJq8e2jlz4sBAADoAwAAYOoAAAEBAABt9GwKAREAAAAAAAAA"
    "AAAAAJQ+X0UFPAAAAAEAAAAAAAAAAwAAAAAA9v///xQAAAD/////AAAIAAEAfgQFAgERBH+eigck"
    "SaAG+AEaA9A9/M+AEwAAAAIAAABmdXR1cmX9qlv+BTEAAAADAAAAAAAAAAIAYOoAAAsAAADr////"
    "AAAAAAAAAAABAD/PDwIBAQEBsttFOAIRAAAABAAAAGDqAADV/ozjAxEAAAAFAAAAkF8BANM8WK4F"
    "MgAAAAYAAAABAAAAAgCQXwEAnP///8gAAAABAAAACgAFAAUAf8kIEzwBEQkHHAN24AQRAAAABwAA"
    "AHhjAQDVSLSv"
)
MISSION = uuid.UUID(bytes=PROBE[8:24])
# A different, valid recording with the same UUID and size (different block target).
header = PROBE[:36] + (59000).to_bytes(4, 'little') + PROBE[40:44]
ORIGINAL = header + zlib.crc32(header).to_bytes(4, 'little') + PROBE[48:]


def exercise_upload(sql, running, request, user_token, port, enabled):
    owner, other = uuid.uuid4(), uuid.uuid4()
    sql(f"INSERT INTO users VALUES ('{owner}'), ('{other}')")

    def enroll(account):
        device, token = uuid.uuid4(), base64.b64encode(secrets.token_bytes(32)).decode().rstrip('=')
        sql(f"""INSERT INTO devices(id,user_id,public_key,name,model)
                VALUES ('{device}','{account}',sha256('{device}'),'test','test');
            INSERT INTO sessions(token_digest,user_id,device_id,expires_at)
                VALUES (sha256('{token}'),'{account}','{device}',now()+interval '10 minutes');""")
        return device, token

    bike = enroll(owner)
    sibling = enroll(owner)
    foreign = enroll(other)

    def send(action, body, fields, expected, source=bike, mission=MISSION):
        _, token = source
        headers = {'Authorization': 'Bearer ' + token,
                   'X-Jetpack-Mission': str(mission), 'Content-Type': 'application/octet-stream'}
        status, response, cookie = request('POST', '/v1/missions/' + action, headers | fields, body)
        allowed = expected if isinstance(expected, tuple) else (expected,)
        assert status in allowed, (action, status, expected)
        assert cookie is None
        if status != 200:
            assert not response
            return None
        result = json.loads(response)
        assert isinstance(result, dict)
        return result

    def append(offset, data, expected=200, **options):
        return send('append', data, {'X-Jetpack-Offset': str(offset)}, expected, **options)

    racer = enroll(owner)
    scope = f"user_id='{owner}' AND device_id='{racer[0]}'"

    def race_first(left, right, *, identical=False):
        start = Barrier(2, timeout=5)

        def submit(candidate):
            mission, data = candidate
            start.wait()
            return append(0, data, (200, 409), source=racer, mission=mission)

        with ThreadPoolExecutor(2) as pool:
            replies = list(pool.map(submit, (left, right)))
        assert replies.count(None) == (0 if identical else 1)
        winner = next(i for i, reply in enumerate(replies) if reply is not None)
        mission, data = (left, right)[winner]
        assert all(reply == {'nextOffset': len(data)} for reply in replies if reply is not None)
        # A single row must match the HTTP winner, not merely one of the contenders.
        stored = sql(f"""SELECT mission_id,byte_offset,ordinal,encode(payload,'hex') FROM mission_chunks
                         WHERE {scope} AND mission_id IN ('{left[0]}','{right[0]}')""")
        assert stored == f'{mission}|0|0|{data.hex()}'

    with running():
        same, conflict, slot_a, slot_b = (uuid.uuid4() for _ in range(4))
        # Widen the race after the quota/offset checks, before either insert is visible.
        sql(f"""CREATE FUNCTION delay_first_chunk() RETURNS trigger LANGUAGE plpgsql AS $$
                BEGIN
                    PERFORM pg_sleep(0.25);
                    RETURN NEW;
                END $$;
                CREATE TRIGGER delay_first_chunk BEFORE INSERT ON mission_chunks FOR EACH ROW
                    WHEN (NEW.device_id = '{racer[0]}' AND NEW.mission_id IN
                          ('{same}','{conflict}','{slot_a}','{slot_b}'))
                    EXECUTE FUNCTION delay_first_chunk();""")
        first = (same, ORIGINAL[:73])
        race_first(first, first, identical=True)
        race_first((conflict, b'left'), (conflict, b'next'))
        for _ in range(13):
            append(0, b'x', source=racer, mission=uuid.uuid4())
        assert sql(f"SELECT count(*) FROM mission_chunks WHERE {scope} AND byte_offset=0") == '15'
        race_first((slot_a, b'a'), (slot_b, b'b'))
        assert sql(f"SELECT count(*) FROM mission_chunks WHERE {scope} AND byte_offset=0") == '16'
        sql('DROP TRIGGER delay_first_chunk ON mission_chunks; DROP FUNCTION delay_first_chunk()')
        print('PASS Mission concurrent identical and conflicting first chunks and final slot', flush=True)
        assert append(0, ORIGINAL[:73]) == {'nextOffset': 73}
    # Lost connectivity, then a different server process with no in-memory state.
    with running():
        append(74, b'gap', 409)
        append(0, b'x' * 73, 409)
        append(0, ORIGINAL[:72], 409)
        append(72, ORIGINAL[72:], 409)
        append(73, ORIGINAL[73:], 409, source=sibling)
        append(73, ORIGINAL[73:], 409, source=foreign)
        with ThreadPoolExecutor(2) as pool:
            replies = list(pool.map(lambda _: append(73, ORIGINAL[73:]), range(2)))
        assert replies == [{'nextOffset': len(ORIGINAL)}] * 2
        assert append(0, ORIGINAL[:73]) == {'nextOffset': len(ORIGINAL)}
        assert sql(f"SELECT count(*) FROM missions WHERE user_id='{owner}'") == '0'
    print('PASS Mission durable append across API restart', flush=True)

    with running():
        # Withhold the declared body: the server must reject a non-device before collecting it.
        conn = http.client.HTTPConnection('127.0.0.1', port, timeout=5)
        try:
            conn.request('POST', '/v1/missions/append', headers={
                'Authorization': 'Bearer ' + user_token, 'Content-Length': '4096',
                'Content-Type': 'application/octet-stream', 'X-Jetpack-Mission': str(MISSION),
                'X-Jetpack-Offset': '0'})
            assert conn.getresponse().status == 401
        finally:
            conn.close()
        append(0, b'', 400)
        append(-1, b'x', 400)
        append('0' * 2, b'x', 400)
        append(2**64, b'x', 400)
        send('append', b'x', {'X-Jetpack-Offset': '0', 'Cookie': '__Host-jetpack=' + user_token}, 401)
        append(0, b'x', 401, source=(None, user_token))
        append(0, b'x', 401, source=(None, 'unknown'))
        append(0, [bytes(65536), b'x'], 413)
        send('append', b'x', {'Content-Type': 'text/plain', 'X-Jetpack-Offset': '0'}, 415)
        append(0, b'x', 400, mission=uuid.UUID(int=0))
        large = uuid.uuid4()
        for offset in range(0, 8388608, 65536):
            assert append(offset, bytes(65536), mission=large) == {'nextOffset': offset + 65536}
        append(8388608, b'x', 413, mission=large)
        tiny = uuid.uuid4()
        sql(f"""INSERT INTO mission_chunks(user_id,device_id,mission_id,byte_offset,ordinal,payload)
                SELECT '{owner}','{bike[0]}','{tiny}',n,n,'x' FROM generate_series(0,8190) AS n""")
        assert append(8191, b'x', mission=tiny) == {'nextOffset': 8192}
        append(8192, b'x', 413, mission=tiny)
        for _ in range(13):
            append(0, b'x', mission=uuid.uuid4())
        append(0, b'x', 409, mission=uuid.uuid4())
        assert append(8191, b'x', mission=tiny) == {'nextOffset': 8192}
    print('PASS Mission ingress, byte, chunk and open upload limits', flush=True)

    def finalize(data=ORIGINAL, expected=200, **options):
        fields = {'X-Jetpack-Size': str(len(data)), 'X-Jetpack-SHA256': hashlib.sha256(data).hexdigest()}
        return send('finalize', b'', fields, expected, **options)

    receipt = {'mission': str(MISSION), 'size': len(ORIGINAL), 'sha256': hashlib.sha256(ORIGINAL).hexdigest()}

    def browser(account):
        token = base64.b64encode(secrets.token_bytes(32)).decode().rstrip('=')
        sql(f"""INSERT INTO sessions(token_digest,user_id,expires_at)
                VALUES (sha256('{token}'),'{account}',now()+interval '10 minutes')""")
        return {'Cookie': '__Host-jetpack=' + token, 'X-Jetpack-Account': str(account), 'X-Jetpack-CSRF': '1'}

    reader, outsider = browser(owner), browser(other)

    def read(path, headers=reader, expected=200):
        status, body, cookie = request('GET', path, headers)
        assert status == expected and cookie is None, (status, expected)
        if expected != 200:
            assert set(json.loads(body)) == {'error'}
            return
        return json.loads(body)

    def check_access(path):
        for key in reader:
            read(path, {k: v for k, v in reader.items() if k != key}, 401)
        for override in ({'Authorization': 'Bearer ' + bike[1]}, {'Authorization': ''},
                         {'Cookie': '__Host-jetpack=' + bike[1]},
                         {'Cookie': outsider['Cookie']}, {'X-Jetpack-CSRF': '0'},
                         {'Origin': 'https://other.invalid'}, {'Sec-Fetch-Site': 'cross-site'},
                         {'Cookie': reader['Cookie'] + '; ' + reader['Cookie']}):
            read(path, reader | override, 401)
        read(path, {'Authorization': 'Bearer ' + bike[1]}, 401)
        read(path + '?query', expected=404)
        read(path + '/', expected=404)

    def snapshot(token, expected=200, **extra):
        fields = {'Authorization': 'Bearer ' + token} | extra
        status, body, cookie = request('GET', '/v1/device/discoveries', fields)
        assert status == expected and cookie is None, (status, expected)
        return body

    def discoveries(generation):
        count = int(generation > 1)
        payload = struct.pack('<4sQII', b'JPD1', generation, count, count)
        if count:
            payload += struct.pack('<iiii', -14568, 24685, -1821, 3086)
        return payload + hashlib.sha256(payload).digest()

    collection = '/v1/missions'
    with running(**enabled):
        fields = {'X-Jetpack-Size': str(len(ORIGINAL)), 'X-Jetpack-SHA256': receipt['sha256']}
        send('finalize', b'x', fields, 400)
        send('finalize', b'', {}, 400)
        send('finalize', b'', fields | {'X-Jetpack-Size': '8388609'}, 400)
        send('finalize', b'', fields | {'X-Jetpack-SHA256': 'x' * 64}, 400)
        finalize(expected=409, source=sibling)
        finalize(ORIGINAL[:-1], 409)
        finalize(bytes(len(ORIGINAL)), 409)
        append(0, PROBE[:-17], source=foreign)
        finalize(PROBE[:-17], 422, source=foreign)  # missing Stop, matching digest
        append(len(PROBE)-17, PROBE[-17:], source=foreign)
        wrong = uuid.uuid4()
        append(0, ORIGINAL, mission=wrong, source=sibling)
        finalize(expected=422, mission=wrong, source=sibling)
        broken = ORIGINAL[:-1] + bytes([ORIGINAL[-1] ^ 1])
        append(0, broken, source=sibling)
        finalize(broken, 422, source=sibling)
        assert sql(f"SELECT count(*) FROM missions WHERE user_id IN ('{owner}','{other}')") == '0'
        detail = collection + '/' + str(MISSION)
        read(detail, expected=404)  # Appended bytes with Stop are still uncommitted.
        check_access(collection)
        snapshot(reader['Cookie'].split('=', 1)[1], 401)
        snapshot(bike[1], 401, **reader)
        assert snapshot(bike[1]) == discoveries(1)
        assert read(collection) == {'accountId': str(owner).upper(), 'missions': []}
        with ThreadPoolExecutor(2) as pool:
            assert list(pool.map(lambda _: finalize(), range(2))) == [receipt, receipt]
        assert snapshot(sibling[1]) == discoveries(2)
        assert snapshot(foreign[1]) == discoveries(1)
        newer = uuid.uuid4()
        header = ORIGINAL[:8] + newer.bytes + (1700000000124).to_bytes(8, 'little') + ORIGINAL[32:44]
        second = header + zlib.crc32(header).to_bytes(4, 'little') + ORIGINAL[48:]
        append(0, second, source=sibling, mission=newer)
        finalize(second, source=sibling, mission=newer)
        assert snapshot(bike[1]) == discoveries(3)
        assert read(collection, reader | {'Origin': enabled['JETPACK_AUTH_ORIGIN'],
                                         'Sec-Fetch-Site': 'same-origin'}) == {
            'accountId': str(owner).upper(), 'missions': [
                {'id': str(newer).upper(), 'startUtcMs': 1700000000124, 'durationMs': 91000, 'fixCount': 7},
                {'id': str(MISSION).upper(), 'startUtcMs': 1700000000123, 'durationMs': 91000, 'fixCount': 7}]}
        assert read(collection, outsider) == {'accountId': str(other).upper(), 'missions': []}
        print('PASS Mission owner-only finalized index, ordering and account boundary', flush=True)
        check_access(detail)
        read(detail, outsider, 404)  # Not distinguishable from an unknown UUID.
        read(collection + '/' + str(uuid.uuid4()), expected=404)
        read(collection + '/not-a-uuid', expected=404)
        expected = {'accountId': str(owner).upper(), 'id': str(MISSION).upper(), 'segments': [
            [[0.000002, -0.000001], [0.0000017, -0.0000008], [-0.000002, 0.000001],
             [-0.0000021, 0.0000011], [-0.0000022, 0.0000012]],
            [[0.00002, -0.00001], [0.000023, -0.000011]]]}
        assert read(detail) == expected
        assert read(collection + '/' + str(MISSION).upper()) == expected
        print('PASS Mission owner-only original, tied fixes, multi-block order and pause', flush=True)
        # A nontransactional sequence witnesses cleanup even if the session expires
        # between the INSERT/DELETE and the final locked authorization check.
        sql(f"""CREATE SEQUENCE upload_cleanup;
            GRANT USAGE ON SEQUENCE upload_cleanup TO jetpack_api;
            CREATE FUNCTION delay_cleanup() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
                PERFORM nextval('upload_cleanup');
                PERFORM pg_sleep(1.25);
                RETURN OLD;
            END $$;
            CREATE TRIGGER delay_cleanup AFTER DELETE ON mission_chunks FOR EACH ROW
                WHEN (OLD.device_id = '{foreign[0]}' AND OLD.byte_offset = 0)
                EXECUTE FUNCTION delay_cleanup();
            UPDATE sessions SET expires_at=clock_timestamp()+interval '1 second' WHERE device_id='{foreign[0]}';""")
        finalize(PROBE, expected=401, source=foreign)
        assert sql('SELECT is_called FROM upload_cleanup') == 't'
        assert sql(f"SELECT count(*) FROM missions WHERE user_id='{other}'") == '0'
        assert sql(f"SELECT count(*) FROM mission_chunks WHERE user_id='{other}'") == '2'
        snapshot(foreign[1], 401)
        renewed = base64.b64encode(secrets.token_bytes(32)).decode().rstrip('=')
        sql(f"""DROP TRIGGER delay_cleanup ON mission_chunks;
            INSERT INTO sessions(token_digest,user_id,device_id,expires_at)
                VALUES (sha256('{renewed}'),'{other}','{foreign[0]}',now()+interval '10 minutes');""")
        probe_receipt = {'mission': '12345678-1234-4234-8234-123456789abc', 'size': 294,
                         'sha256': 'aff7ca1d55e6567c07fcbf91218a3dd550e88c345e4fa1a8c614ea5d497341be'}
        for _ in range(2):
            assert finalize(PROBE, source=(foreign[0], renewed)) == probe_receipt
        # Observe both responses before asserting, without printing private payloads.
        hidden_index = read(collection, outsider)
        hidden_status = request('GET', detail, outsider)[0]
        assert (len(hidden_index['missions']), hidden_status) == (0, 404), (len(hidden_index['missions']), hidden_status)
        assert read(detail) == expected
        print('PASS Mission historical probe hidden, same-ID same-size recording visible', flush=True)
        assert snapshot(renewed) == discoveries(1)  # Only the historical probe.
        collision = enroll(owner)
        append(0, ORIGINAL, source=collision)
        finalize(expected=409, source=collision)
        assert sql(f"SELECT count(*) FROM mission_chunks WHERE device_id='{collision[0]}'") == '1'
    with running():
        assert finalize() == receipt  # lost receipt, restart
        finalize(bytes(len(ORIGINAL)), 409)
        finalize(ORIGINAL[:-1], 409)
        finalize(expected=409, source=sibling)
        append(0, ORIGINAL, 409)
        sql(f"UPDATE devices SET revoked_at=now() WHERE id='{bike[0]}'")
        finalize(expected=401)
        snapshot(bike[1], 401)
        assert snapshot(sibling[1]) == discoveries(3)
        sql(f"UPDATE sessions SET revoked_at=now() WHERE device_id='{sibling[0]}'")
        snapshot(sibling[1], 401)
        print('PASS device-only JPD1, generation, isolation, expiry and revocation', flush=True)
        # Move the initial fix of block 3 far away, within the first segment.
        # A complete snapshot no longer fits; never return a truncated success.
        far = uuid.uuid4()
        wide = bytearray(ORIGINAL)
        wide[8:24] = far.bytes
        struct.pack_into('<I', wide, 44, zlib.crc32(wide[:44]))
        block = 48 + 17 + 60 + 19
        assert wide[block:block+5] == struct.pack('<BI', 5, 49)
        struct.pack_into('<i', wide, block + 23, 200_000_000)
        struct.pack_into('<I', wide, block + 45, zlib.crc32(wide[block:block+45]))
        append(0, bytes(wide), source=collision, mission=far)
        finalize(bytes(wide), source=collision, mission=far)
        assert not snapshot(collision[1], 422)
        assert snapshot(renewed) == discoveries(1)
        print('PASS oversized device snapshot rejected in full', flush=True)
        append(0, ORIGINAL, 401, mission=uuid.uuid4())
    for account, device, original in [(owner, bike[0], ORIGINAL), (other, foreign[0], PROBE)]:
        where = f"user_id='{account}' AND device_id='{device}' AND mission_id='{MISSION}'"
        assert sql(f"SELECT count(*) FROM mission_chunks WHERE {where}") == '0'
        # Compare privately, including the pause, resume, tied fixes and optional extension.
        assert sql(f"SELECT encode(original,'hex'),duration_ms,fix_count FROM missions WHERE {where}") == (
            original.hex() + '|91000|7')
    print('PASS Mission verified atomic promotion and original reload', flush=True)
    sql(f"DELETE FROM users WHERE id IN ('{owner}', '{other}')")
