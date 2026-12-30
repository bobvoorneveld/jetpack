"""Synthetic JPMF uploads through the disposable API and PostgreSQL only."""
import base64
from concurrent.futures import ThreadPoolExecutor
import hashlib
import http.client
import json
import secrets
from threading import Barrier
import uuid

# Same frozen paused recording as MissionTests.swift, including the unknown extension.
ORIGINAL = base64.b64decode(
    "SlBNRgEAMAASNFZ4EjRCNII0EjRWeJq8e2jlz4sBAADoAwAAYOoAAAEBAABt9GwKAREAAAAAAAAA"
    "AAAAAJQ+X0UFPAAAAAEAAAAAAAAAAwAAAAAA9v///xQAAAD/////AAAIAAEAfgQFAgERBH+eigck"
    "SaAG+AEaA9A9/M+AEwAAAAIAAABmdXR1cmX9qlv+BTEAAAADAAAAAAAAAAIAYOoAAAsAAADr////"
    "AAAAAAAAAAABAD/PDwIBAQEBsttFOAIRAAAABAAAAGDqAADV/ozjAxEAAAAFAAAAkF8BANM8WK4F"
    "MgAAAAYAAAABAAAAAgCQXwEAnP///8gAAAABAAAACgAFAAUAf8kIEzwBEQkHHAN24AQRAAAABwAA"
    "AHhjAQDVSLSv"
)
MISSION = uuid.UUID(bytes=ORIGINAL[8:24])


def exercise_upload(sql, running, request, user_token, port):
    owner, other = uuid.uuid4(), uuid.uuid4()
    sql(f"INSERT INTO users VALUES ('{owner}'), ('{other}')")

    def enroll(account):
        device, token = uuid.uuid4(), secrets.token_hex(32)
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
    with running():
        fields = {'X-Jetpack-Size': str(len(ORIGINAL)), 'X-Jetpack-SHA256': receipt['sha256']}
        send('finalize', b'x', fields, 400)
        send('finalize', b'', {}, 400)
        send('finalize', b'', fields | {'X-Jetpack-Size': '8388609'}, 400)
        send('finalize', b'', fields | {'X-Jetpack-SHA256': 'x' * 64}, 400)
        finalize(expected=409, source=sibling)
        finalize(ORIGINAL[:-1], 409)
        finalize(bytes(len(ORIGINAL)), 409)
        append(0, ORIGINAL[:-17], source=foreign)
        finalize(ORIGINAL[:-17], 422, source=foreign)  # missing Stop, matching digest
        append(len(ORIGINAL)-17, ORIGINAL[-17:], source=foreign)
        wrong = uuid.uuid4()
        append(0, ORIGINAL, mission=wrong, source=sibling)
        finalize(expected=422, mission=wrong, source=sibling)
        broken = ORIGINAL[:-1] + bytes([ORIGINAL[-1] ^ 1])
        append(0, broken, source=sibling)
        finalize(broken, 422, source=sibling)
        assert sql(f"SELECT count(*) FROM missions WHERE user_id IN ('{owner}','{other}')") == '0'
        with ThreadPoolExecutor(2) as pool:
            assert list(pool.map(lambda _: finalize(), range(2))) == [receipt, receipt]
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
        finalize(expected=401, source=foreign)
        assert sql('SELECT is_called FROM upload_cleanup') == 't'
        assert sql(f"SELECT count(*) FROM missions WHERE user_id='{other}'") == '0'
        assert sql(f"SELECT count(*) FROM mission_chunks WHERE user_id='{other}'") == '2'
        renewed = secrets.token_hex(32)
        sql(f"""DROP TRIGGER delay_cleanup ON mission_chunks;
            INSERT INTO sessions(token_digest,user_id,device_id,expires_at)
                VALUES (sha256('{renewed}'),'{other}','{foreign[0]}',now()+interval '10 minutes');""")
        assert finalize(source=(foreign[0], renewed)) == receipt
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
        append(0, ORIGINAL, 401, mission=uuid.uuid4())
    for account, device in [(owner, bike[0]), (other, foreign[0])]:
        where = f"user_id='{account}' AND device_id='{device}' AND mission_id='{MISSION}'"
        assert sql(f"SELECT count(*) FROM mission_chunks WHERE {where}") == '0'
        # Compare privately, including the pause, resume, tied fixes and optional extension.
        assert sql(f"SELECT encode(original,'hex'),duration_ms,fix_count FROM missions WHERE {where}") == (
            ORIGINAL.hex() + '|91000|7')
    print('PASS Mission verified atomic promotion and original reload', flush=True)
    sql(f"DELETE FROM users WHERE id IN ('{owner}', '{other}')")
