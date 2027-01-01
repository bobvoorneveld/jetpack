"""Synthetic P4 requests against smoke.py's isolated server and TLS database."""
from base64 import b64encode, b64decode
from concurrent.futures import ThreadPoolExecutor
import hashlib
import os
import json
import secrets
import time
import uuid

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey


def exercise(sql, running, enabled, request, headers, user, other):
    def b64(data):
        return b64encode(data).decode('ascii')

    def session(account):
        token = b64(secrets.token_bytes(32)).rstrip('=')
        sql(f"""INSERT INTO sessions(token_digest,user_id,expires_at)
                VALUES (sha256('{token}'),'{account}',now()+interval '10 minutes')""")
        return {'Cookie': '__Host-jetpack=' + token, 'X-Jetpack-Account': str(account).upper()}

    alice, bob = session(user), session(other)
    source = {'X-Real-IP': '192.0.2.1'}

    def call(path, body=None, who=None, expected=200, method='POST'):
        data = json.dumps(body) if isinstance(body, dict) else body
        status, raw, cookie = request(method, '/v1/' + path, (headers if who and 'Cookie' in who else {'Content-Type': 'application/json'}) | source | (who or {}), data)
        assert status == expected, (method, path, status, expected)
        assert cookie is None
        if status == 204:
            assert not raw
            return
        value = json.loads(raw)
        if status >= 400:
            errors = {400: 'invalid_request', 401: 'unauthorized', 404: 'unavailable', 409: 'invalid_transition',
                      410: 'closed', 429: 'throttled', 503: 'unavailable', 504: 'outcome_unknown'}
            assert value == {'error': errors[status]}
        return value

    def inventory(who, expected=200):
        return call('devices', None, who, expected, 'GET')

    with running(**enabled):
        assert inventory(alice) == {'devices': []}
        no_origin = {k: v for k, v in headers.items() if k != 'Origin'} | alice | source
        assert request('GET', '/v1/devices', no_origin)[0] == 200
        inventory(alice | {'Sec-Fetch-Site': 'cross-site'}, 401)
        inventory(alice | {'X-Jetpack-CSRF': ''}, 401)
        inventory({}, 401)
        inventory({'X-Jetpack-Account': str(user)}, 401)
        inventory({'Cookie': alice['Cookie']}, 401)
        inventory(alice | {'X-Jetpack-Account': str(other)}, 401)
        inventory(alice | {'Authorization': 'Bearer bogus'}, 401)
        inventory(alice | {'X-Real-IP': '127.1'}, 400)
        inventory(alice | {'X-Real-IP': '::1, ::2'}, 400)
        inventory(alice | {'X-Real-IP': ''}, 400)
        inventory(alice | {'X-Real-IP': '2001:db8::1'})
        inventory(alice | {'Origin': 'https://other.invalid'}, 401)
        print('PASS P4 inventory requires a matching user session, account and trusted source', flush=True)

    invalid = '/internal/pairing/invalid'
    gateway = {'X-Real-IP': '192.0.2.2'}
    with running(**enabled):
        assert request('POST', invalid, gateway)[0] == 401
        assert request('POST', invalid, {})[0] == 400
        assert request('POST', invalid, gateway, '{}')[0] == 400
        assert request('POST', invalid, gateway | alice)[0] == 400
        bad = {'Authorization': 'Pairing ' + b64(bytes(32)), **gateway}
        call('pairings/status', {'id': b64(bytes(16))}, bad, 401)
    with running(**enabled):
        with ThreadPoolExecutor(5) as pool:
            statuses = sorted(pool.map(lambda _: request('POST', invalid, gateway)[0], range(5)))
        assert statuses == [401] * 3 + [429] * 2, statuses
        call('pairings/status', {'id': b64(bytes(16))}, bad, 429)
        assert request('POST', invalid, {'X-Real-IP': '::ffff:192.0.2.2'})[0] == 429
        assert request('POST', invalid, source)[0] == 401
        print('PASS P4 shared rolling gateway/device failures survive restart and concurrent requests', flush=True)

    source = {'X-Real-IP': '192.0.2.3'}
    key = Ed25519PrivateKey.generate()
    public = key.public_key().public_bytes_raw()
    fp = b64(hashlib.sha256(public).digest())
    labels = {'name': 'Test: "round"', 'model': 'Lite'}
    create = dict(labels, publicKey=b64(public))

    def issue():
        start = int(time.time())
        invite = call('pairings', create, expected=201)
        assert set(invite) == {'id', 'fingerprint', 'code', 'expiresAt', 'deviceSecret'}
        assert start + 300 <= invite['expiresAt'] <= int(time.time()) + 300
        assert len(invite['code']) == 8 and invite['code'].isdigit()
        assert len(b64decode(invite['id'])) == 16 and invite['fingerprint'] == fp
        assert len(b64decode(invite['deviceSecret'])) == 32
        return invite

    def device(invite):
        return {'Authorization': 'Pairing ' + invite['deviceSecret']}

    def proof(invite, challenge):
        payload = (b'jetpack:p4:physical-accept:v1\0' + headers['Origin'].encode() + b'\0' +
                   b64decode(invite['id']) + b64decode(challenge['approvalId']) + b64decode(fp) +
                   b64decode(challenge['nonce']) + challenge['comparison'].encode() +
                   invite['expiresAt'].to_bytes(8, 'big'))
        return dict(id=invite['id'], signature=b64(key.sign(payload)))

    with running(**enabled):
        invite = issue()
        lookup = {'code': invite['code']}
        ref = {'id': invite['id']}
        approve = dict(ref, fingerprint=fp)
        d = device(invite)
        expiry = invite['expiresAt']
        call('pairings', create, alice, 401)
        call('pairings', dict(create, owner=str(user)), expected=400)
        call('pairings', dict(create, publicKey=b64(bytes(32))), expected=400)
        call('pairings', dict(create, publicKey=b64(public).rstrip('=')), expected=400)
        call('pairings/lookup', r'{"code":"00000000","c\u006fde":"11111111"}', alice, 400)
        call('pairings/lookup', lookup, alice | {'Origin': ''}, 401)
        call('pairings/lookup', lookup, d, 401)
        call('pairings/status', ref, d | alice, 401)
        call('pairings/status', ref, {'Authorization': 'Pairing ' + b64(bytes(32))}, 401)
        assert call('pairings/status', ref, d) == dict(state='pending', expiresAt=expiry)
        assert call('pairings/lookup', lookup, alice) == dict(labels, **approve, expiresAt=expiry)
        call('pairings/approve', dict(ref, fingerprint=b64(bytes(32))), alice, 409)
        accepted = call('pairings/approve', approve, alice)
        assert set(accepted) == {'state', 'comparison', 'expiresAt'} and accepted['state'] == 'approved'
        assert len(accepted['comparison']) == 6 and accepted['comparison'].isdigit()
        call('pairings/lookup', lookup, bob, 404)
        call('pairings/status', ref, bob, 404)
        call('pairings/approve', approve, bob, 404)
        assert call('pairings/status', ref, alice) == accepted
        call('devices/pair', ref, alice, 409)
        time.sleep(5)
        challenge = call('pairings/status', ref, d)
        assert set(challenge) == set(accepted) | {'approvalId', 'nonce', 'audience'}
        assert challenge['audience'] == headers['Origin'] and accepted.items() <= challenge.items()
        assert len(b64decode(challenge['approvalId'])) == 16 and len(b64decode(challenge['nonce'])) == 32
        signature = proof(invite, challenge)
        call('pairings/confirm', dict(ref, signature=b64(bytes(64))), d, 409)
        assert call('pairings/confirm', signature, d) == {'state': 'confirmed'}
        call('pairings/confirm', signature, d, 409)
        assert inventory(alice) == {'devices': []}
    with running(**enabled):
        call('devices/pair', ref, bob, 404)
        receipt = call('devices/pair', ref, alice, 201)
        assert set(receipt) == {'deviceId', 'fingerprint'} and receipt['fingerprint'] == fp
        assert inventory(alice) == {'devices': [dict(receipt, **labels)]}
        assert inventory(bob) == {'devices': []}
        call('devices/pair', ref, alice, 409)
        call('pairings/status', ref, d, 401)
        print('PASS P4 strict issuance, authenticated approval, Ed25519, restart and atomic ownership', flush=True)

    def access_challenge():
        start = int(time.time())
        packet = call('devices/challenge', {'fingerprint': fp})
        assert set(packet) == {'nonce', 'audience', 'expiresAt'}
        assert len(b64decode(packet['nonce'])) == 32 and packet['audience'] == headers['Origin']
        assert start + 60 <= packet['expiresAt'] <= int(time.time()) + 60
        return packet

    def access_proof(packet, signer=key, context=b'jetpack:p3:device-access:v1'):
        message = (context + b'\0' + packet['audience'].encode() + b'\0' + b64decode(fp)
                   + b64decode(packet['nonce']) + packet['expiresAt'].to_bytes(8, 'big'))
        return {'nonce': packet['nonce'], 'signature': b64(signer.sign(message))}

    token_path = 'devices/token'
    discoveries = '/v1/device/discoveries'

    def exchange(signed, enrollment, owner):
        start = time.time()
        session_data = call(token_path, signed)
        assert session_data.get('deviceId') == enrollment['deviceId'], 'P3 missing or mismatched enrollment deviceId'
        assert set(session_data) == {'token', 'expiresAt', 'deviceId'}
        token = session_data['token']
        assert len(b64decode(token + '=', validate=True)) == 32
        assert type(session_data['expiresAt']) is int
        assert int(start) + 900 <= session_data['expiresAt'] <= int(time.time()) + 900
        predicate = f"token_digest=decode('{hashlib.sha256(token.encode()).hexdigest()}', 'hex')"
        assert sql(f"""SELECT count(*) FROM sessions WHERE {predicate} AND user_id='{owner}'
                    AND device_id='{session_data['deviceId']}' AND revoked_at IS NULL
                    AND extract(epoch FROM expires_at)={session_data['expiresAt']}""") == '1'
        # A legacy consumer needs only the token, not a client-supplied device ID.
        assert request('GET', discoveries, {'Authorization': 'Bearer ' + token})[0] == 200
        return token, predicate

    def check_access():
        packet = access_challenge()
        assert packet['nonce'] != access_challenge()['nonce']
        print('PASS P3 fresh enrolled device challenge', flush=True)
        signed = access_proof(packet)
        call(token_path, dict(signed, deviceId=str(uuid.uuid4())), expected=400)
        call(token_path, dict(signed, signature='invalid'), expected=400)
        token, predicate = exchange(signed, receipt, user)
        assert request('GET', '/v1/me', {'Authorization': 'Bearer ' + token})[0] == 401
        inventory(alice | {'Cookie': '__Host-jetpack=' + token}, 401)
        call(token_path, signed, expected=401)
        print('PASS P3 single-use Ed25519 exchange, digest only, no user rights', flush=True)
        for path, body in [('devices/challenge', {'fingerprint': fp}), (token_path, signed)]:
            base = {'Content-Type': 'application/json'}
            assert request('POST', '/v1/' + path, base, json.dumps(body))[0] == 400
            call(path, body, {'x-real-ip': '192.0.2.9'}, 400)
            for field in ('Origin', 'Authorization', 'Cookie', 'X-Jetpack-Account', 'X-Jetpack-CSRF', 'Sec-Fetch-Site'):
                for mixed in ({field: ''}, {field: '', field.lower(): 'second'}):
                    assert request('POST', '/v1/' + path, base | source | mixed, json.dumps(body))[0] == 401, field
            call(path, dict(body, owner=str(user)), expected=400)
            call(path, '{"nonce":"",' + json.dumps(body)[1:], expected=400)
        print('PASS P3 rejects mixed headers, missing/duplicate source and unexpected JSON', flush=True)

        def deadline(seconds):
            current = access_challenge()
            current['expiresAt'] = int(sql(f"""UPDATE device_challenges
                SET expires_at=floor(extract(epoch FROM clock_timestamp()))::bigint + {seconds}
                WHERE nonce=decode('{current['nonce']}', 'base64') RETURNING expires_at"""))
            return access_proof(current)

        call(token_path, deadline(-1), expected=401)
        sql("""CREATE FUNCTION delay_session() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN
                PERFORM pg_sleep(1.2); RETURN NEW; END $$;
                CREATE TRIGGER delay_session BEFORE INSERT ON sessions
                FOR EACH ROW EXECUTE FUNCTION delay_session();""")
        call(token_path, deadline(1), expected=401)
        sql('DROP TRIGGER delay_session ON sessions; DROP FUNCTION delay_session()')
        assert sql(f"SELECT count(*) FROM sessions WHERE device_id='{receipt['deviceId']}'") == '1'
        print('PASS P3 expiry before and during session insertion leaves no grant', flush=True)
        sql('TRUNCATE pairing_attempts')
        for bad in (dict(signature=signature['signature']),
                    dict(signer=Ed25519PrivateKey.generate()),
                    dict(context=b'jetpack:p4:physical-accept:v1'),
                    dict(audience='https://other.invalid')):
            current = access_challenge()
            if 'signature' in bad:
                bad_proof = access_proof(current) | bad
            elif 'audience' in bad:
                bad_proof = access_proof(current | bad)
            else:
                bad_proof = access_proof(current, **bad)
            call(token_path, bad_proof, expected=401)
            call(token_path, access_proof(current), expected=401)
        once = json.dumps(access_proof(access_challenge()))
        with ThreadPoolExecutor(2) as pool:
            results = pool.map(lambda _: request('POST', '/v1/devices/token',
                               source | {'Content-Type': 'application/json'}, once)[0], range(2))
            assert sorted(results) == [200, 401]
        print('PASS P3 wrong key, audience, P4 proof, context and concurrent replay denied', flush=True)
        call(token_path, signed, expected=429)
        for _ in range(5):
            access_challenge()
        call('devices/challenge', {'fingerprint': fp}, {'X-Real-IP': '192.0.2.19'}, 429)
        call('devices/challenge', {'fingerprint': b64(bytes(32))}, expected=429)
        sql('TRUNCATE pairing_attempts')
        print('PASS P3 separate source and fingerprint limits', flush=True)
        fresh, fresh_row = exchange(access_proof(access_challenge()), receipt, user)
        assert fresh != token
        sql(f"UPDATE sessions SET expires_at=now()-interval '1 second' WHERE {fresh_row}")
        call('device/discoveries', None, {'Authorization': 'Bearer ' + fresh}, 401, 'GET')
        print('PASS P3 exact session binding, token-only read, fresh enrollment continuity and expiry', flush=True)
        return predicate, access_proof(access_challenge()), token

    with running(**enabled):
        predicate, outstanding, token = check_access()
        route = 'devices/' + receipt['deviceId']
        call('pairings', create, expected=409)
        call(route, None, bob, 404, 'DELETE')
        call(route, None, alice | {'X-Jetpack-CSRF': ''}, 401, 'DELETE')
        assert len(inventory(alice)['devices']) == 1
        sql(f"""INSERT INTO sessions(token_digest,user_id,device_id,expires_at)
                VALUES (sha256('synthetic-device'),'{user}','{receipt['deviceId']}',now()+interval '1 hour')""")
        call(route, None, alice, 204, 'DELETE')
        assert sql("SELECT revoked_at IS NOT NULL FROM sessions WHERE token_digest=sha256('synthetic-device')") == 't'
        assert sql(f"SELECT revoked_at IS NOT NULL FROM sessions WHERE {predicate}") == 't'
        call(token_path, outstanding, expected=401)
        call('devices/challenge', {'fingerprint': fp}, expected=401)
        print('PASS P3 unlink revokes sessions and outstanding proof', flush=True)
        assert inventory(alice) == {'devices': []}
        call(route, None, alice, 404, 'DELETE')
        call('devices/pair', ref, alice, 409)
        print('PASS P4 owner-only revocation closes device sessions without replay', flush=True)

    def approve_new(who):
        current = issue()
        identity = {'id': current['id']}
        call('pairings/approve', dict(identity, fingerprint=fp), who)
        credentials = device(current)
        challenge = call('pairings/status', identity, credentials)
        return identity, credentials, proof(current, challenge)

    sql('TRUNCATE pairing_attempts')
    with running(**enabled):
        ref, d, signed = approve_new(bob)
        call('pairings/confirm', signed, d)
        replacement = call('devices/pair', ref, bob, 201)
        assert replacement['fingerprint'] == receipt['fingerprint']
        assert uuid.UUID(replacement['deviceId']) != uuid.UUID(receipt['deviceId'])
        exchange(access_proof(access_challenge()), replacement, other)
        call('device/discoveries', None, {'Authorization': 'Bearer ' + token}, 401, 'GET')
        call('devices/' + replacement['deviceId'], None, bob, 204, 'DELETE')
        print('PASS P3 same key re-enrolled to another owner returns a new enrollment UUID', flush=True)

    if os.environ.get('JETPACK_P3_ONLY') == '1':
        return

    sql('TRUNCATE pairing_attempts')
    with running(**enabled):
        ref, d, signed = approve_new(alice)
        call('pairings/status', ref, d, 429)
        for _ in range(5):
            call('pairings/confirm', dict(ref, signature=b64(bytes(64))), d, 409)
        call('pairings/confirm', signed, d, 429)
        call('pairings/cancel', ref, bob, 404)
        call('pairings/cancel', ref, d, 204)
        assert call('pairings/status', ref, alice)['state'] == 'cancelled'
        call('devices/pair', ref, alice, 410)
        call('pairings/status', ref, d, 401)
        pending = issue()
        call('pairings/cancel', {'id': pending['id']}, alice, 404)
        call('pairings/cancel', {'id': pending['id']}, device(pending), 204)
        ref, d, signed = approve_new(bob)
        call('pairings/confirm', signed, d)
        call('pairings/cancel', ref, bob, 204)
        call('devices/pair', ref, bob, 410)
        assert inventory(bob) == {'devices': []}
        print('PASS P4 failed confirmation budget and terminal cancellation before and after proof', flush=True)

    sql('TRUNCATE pairing_attempts')
    with running(**enabled):
        ref, d, signed = approve_new(alice)
        call('pairings/confirm', signed, d)
        predicate = f"id=decode('{ref['id']}', 'base64')"
        # Even the application role may not change who an approved challenge binds.
        sql(f"""SET ROLE jetpack_api; DO $$ BEGIN
                UPDATE public.pairing SET account='{other}' WHERE {predicate};
                EXCEPTION WHEN check_violation THEN RETURN;
                END $$;""")
        assert sql(f"SELECT account FROM pairing WHERE {predicate}") == str(user), 'approval rebound'
        sql("""CREATE FUNCTION break_consume() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN
                IF NEW.state='enrolled' THEN RAISE EXCEPTION 'fixture failure'; END IF;
                RETURN NEW; END $$;
                CREATE TRIGGER break_consume BEFORE UPDATE ON pairing FOR EACH ROW EXECUTE FUNCTION break_consume()""")
        call('devices/pair', ref, alice, 503)
        assert inventory(alice) == {'devices': []}
        assert sql(f"SELECT state FROM pairing WHERE {predicate}") == 'confirmed'
        sql('DROP TRIGGER break_consume ON pairing')
        rival, rd, rival_proof = approve_new(bob)
        call('pairings/confirm', rival_proof, rd)
        contenders = [(ref, alice), (rival, bob)]

        def enroll(contender):
            target, who = contender
            status, body, _ = request('POST', '/v1/devices/pair', headers | source | who, json.dumps(target))
            return status, json.loads(body)

        with ThreadPoolExecutor(2) as pool:
            results = list(pool.map(enroll, contenders))
        assert sorted(status for status, _ in results) == [201, 409]
        winner = next(i for i, (status, _) in enumerate(results) if status == 201)
        route = 'devices/' + results[winner][1]['deviceId']
        call(route, None, contenders[winner][1], 204, 'DELETE')
        loser, who = contenders[1 - winner]
        assert call('pairings/status', loser, who)['state'] == 'conflict'
        call('devices/pair', loser, who, 409)
        assert sql("SELECT count(*) FROM pairing WHERE secret_digest IS NOT NULL OR accepted IS NOT NULL") == '0'
        print('PASS P4 immutable approval, transactional rollback, concurrent same-key ownership and unlink', flush=True)

        ref, d, signed = approve_new(alice)
        sql("UPDATE pairing SET expires_at=floor(extract(epoch FROM clock_timestamp())) WHERE state='approved'")
        call('pairings/confirm', signed, d, 401)
        assert call('pairings/status', ref, alice)['state'] == 'expired'
        call('devices/pair', ref, alice, 410)
        call('pairings/status', ref, bob, 404)
        print('PASS P4 expiry denies physical proof and preserves bound terminal status', flush=True)

    sql('TRUNCATE pairing_attempts')
    with running(**enabled):
        current = issue()
        ref = {'id': current['id']}
        d = device(current)
        call('pairings/approve', dict(ref, fingerprint=fp), alice)
        sql("""CREATE FUNCTION delay_poll() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN
                PERFORM pg_sleep(1.6); RETURN NEW; END $$;
                CREATE TRIGGER delay_poll BEFORE INSERT ON pairing_attempts FOR EACH ROW EXECUTE FUNCTION delay_poll();
                UPDATE pairing SET expires_at=round(extract(epoch FROM clock_timestamp()))+1 WHERE state='approved'""")
        call('pairings/status', ref, d, 401)
        sql('DROP TRIGGER delay_poll ON pairing_attempts')
        assert call('pairings/status', ref, alice)['state'] == 'expired'
        print('PASS P4 status does not return challenges past expiry during database waits', flush=True)

    sql('TRUNCATE pairing_attempts')
    with running(**enabled):
        invites = [issue() for _ in range(5)]
        assert len({i['code'] for i in invites}) == 5
        assert len({i['deviceSecret'] for i in invites}) == 5
        call('pairings', create, {'X-Real-IP': '192.0.2.9'}, 429)
        fresh_key = b64(Ed25519PrivateKey.generate().public_key().public_bytes_raw())
        call('pairings', dict(create, publicKey=fresh_key), expected=429)
        missing = {'code': invite['code']}
        # Avoid relying on a previously used code remaining unallocated.
        while missing['code'] in {i['code'] for i in invites}:
            missing['code'] = f'{secrets.randbelow(100_000_000):08d}'
        call('pairings/lookup', {'code': invites[0]['code']}, alice)
        for _ in range(4):
            call('pairings/lookup', missing, alice, 404)
        call('pairings/lookup', missing, alice, 429)
        for _ in range(5):
            call('pairings/approve', dict(id=invites[0]['id'], fingerprint=b64(bytes(32))), bob, 409)
        call('pairings/approve', dict(id=invites[0]['id'], fingerprint=fp), bob, 429)
        for _ in range(3):
            account = uuid.uuid4()
            sql(f"INSERT INTO users VALUES ('{account}')")
            who = session(account)
            for _ in range(5):
                call('pairings/lookup', missing, who, 404)
        call('pairings/lookup', missing, bob, 429)
        sql("UPDATE pairing_attempts SET attempted_at=attempted_at-interval '60 seconds'")
        call('pairings/lookup', missing, alice, 404)
        print('PASS P4 shared account, source and key limits include misses and release after 60s', flush=True)

    def short_session():
        who = session(user)
        token = who['Cookie'].split('=', 1)[1]
        sql(f"UPDATE sessions SET expires_at=clock_timestamp()+interval '750 milliseconds' WHERE token_digest=sha256('{token}')")
        return who

    sql('TRUNCATE pairing_attempts')
    with running(**enabled):
        ref, d, signed = approve_new(alice)
        call('pairings/confirm', signed, d)
        sql("""CREATE FUNCTION delay_write() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN
                PERFORM pg_sleep(1.1); RETURN NEW; END $$;
                CREATE TRIGGER slow_device AFTER INSERT OR UPDATE ON devices FOR EACH ROW EXECUTE FUNCTION delay_write()""")
        call('devices/pair', ref, short_session(), 401)
        assert inventory(alice) == {'devices': []}
        assert call('pairings/status', ref, alice)['state'] == 'confirmed'
        receipt = call('devices/pair', ref, alice, 201)
        route = 'devices/' + receipt['deviceId']
        call(route, None, short_session(), 401, 'DELETE')
        assert len(inventory(alice)['devices']) == 1
        sql('DROP TRIGGER slow_device ON devices')
        call(route, None, alice, 204, 'DELETE')
        current = issue()
        sql('CREATE TRIGGER slow_approval AFTER UPDATE ON pairing FOR EACH ROW EXECUTE FUNCTION delay_write()')
        call('pairings/approve', dict(id=current['id'], fingerprint=fp), short_session(), 401)
        sql('DROP TRIGGER slow_approval ON pairing')
        assert call('pairings/status', {'id': current['id']}, device(current))['state'] == 'pending'
        print('PASS P4 session expiry during enrollment, revocation and approval rolls back writes', flush=True)

    sql('TRUNCATE pairing_attempts')
    with running(**enabled):
        # Shorten the fixture deadline before obtaining and signing a real challenge.
        # The insert succeeds, then the conditional consumption loses its deadline.
        sql("""CREATE FUNCTION cross_deadline() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN
                PERFORM pg_sleep(1.7); RETURN NEW; END $$;
                CREATE TRIGGER slow_insert AFTER INSERT ON devices FOR EACH ROW EXECUTE FUNCTION cross_deadline()""")
        current = issue()
        ref = {'id': current['id']}
        predicate = f"id=decode('{ref['id']}', 'base64')"
        call('pairings/approve', dict(ref, fingerprint=fp), alice)
        current['expiresAt'] = int(sql(f"UPDATE pairing SET expires_at=round(extract(epoch FROM clock_timestamp()))+1 WHERE {predicate} RETURNING expires_at"))
        challenge = call('pairings/status', ref, device(current))
        call('pairings/confirm', proof(current, challenge), device(current))
        call('devices/pair', ref, alice, 410)
        assert inventory(alice) == {'devices': []}
        assert sql(f"SELECT state='expired' AND accepted IS NULL AND secret_digest IS NULL FROM pairing WHERE {predicate}") == 't'
        sql('DROP TRIGGER slow_insert ON devices')
        print('PASS P4 conditional enrollment expiry is 410, with no device or residual proof', flush=True)

        for action, expected in [('approve', 404), ('confirm', 401), ('cancel', 410)]:
            current = issue()
            ref = {'id': current['id']}
            predicate = f"id=decode('{ref['id']}', 'base64')"
            if action != 'approve':
                call('pairings/approve', dict(ref, fingerprint=fp), alice)
            sql("CREATE TRIGGER slow_transition AFTER UPDATE ON pairing FOR EACH ROW WHEN (NEW.state IN ('approved','confirmed','cancelled') AND NEW.state <> OLD.state) EXECUTE FUNCTION cross_deadline()")
            current['expiresAt'] = int(sql(f"UPDATE pairing SET expires_at=round(extract(epoch FROM clock_timestamp()))+1 WHERE {predicate} RETURNING expires_at"))
            body, who = ref, alice
            if action == 'approve':
                body = dict(ref, fingerprint=fp)
            elif action == 'confirm':
                who = device(current)
                body = proof(current, call('pairings/status', ref, who))
            call('pairings/' + action, body, who, expected)
            sql('DROP TRIGGER slow_transition ON pairing')
            assert sql(f"SELECT state='expired' AND secret_digest IS NULL AND accepted IS NULL FROM pairing WHERE {predicate}") == 't'
        print('PASS P4 late approval, confirmation and cancellation deny by principal', flush=True)

    sql('TRUNCATE pairing_attempts')
    with running(**enabled):
        ref, d, signed = approve_new(alice)
        call('pairings/confirm', signed, d)
        # Each statement fits the PostgreSQL deadline, but the old four-second
        # application timer fires during the deferred trigger inside COMMIT.
        sql("""CREATE FUNCTION slow_commit() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN
                PERFORM pg_sleep(1.45); RETURN NEW; END $$;
                CREATE TRIGGER slow_device AFTER INSERT ON devices FOR EACH ROW EXECUTE FUNCTION slow_commit();
                CREATE TRIGGER slow_consume AFTER UPDATE ON pairing FOR EACH ROW WHEN (NEW.state='enrolled')
                    EXECUTE FUNCTION slow_commit();
                CREATE CONSTRAINT TRIGGER slow_ack AFTER INSERT ON devices DEFERRABLE INITIALLY DEFERRED
                    FOR EACH ROW EXECUTE FUNCTION slow_commit()""")
        status, raw, _ = request('POST', '/v1/devices/pair', headers | source | alice, json.dumps(ref))
        devices = inventory(alice)['devices']
        assert len(devices) == 1 and status == 201, ('committed devices', len(devices), 'HTTP', status)
        assert json.loads(raw)['deviceId'] == devices[0]['deviceId']
        sql('DROP TRIGGER slow_device ON devices; DROP TRIGGER slow_consume ON pairing; DROP TRIGGER slow_ack ON devices')
        call('devices/' + devices[0]['deviceId'], None, alice, 204, 'DELETE')
        print('PASS P4 delayed successful COMMIT returns its receipt, not a timer error', flush=True)

        ref, d, signed = approve_new(alice)
        call('pairings/confirm', signed, d)
        sql("""CREATE FUNCTION reject_commit() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN
                RAISE EXCEPTION 'fixture deferred rejection'; END $$;
                CREATE CONSTRAINT TRIGGER reject_commit AFTER INSERT ON devices DEFERRABLE INITIALLY DEFERRED
                    FOR EACH ROW EXECUTE FUNCTION reject_commit()""")
        call('devices/pair', ref, alice, 503)
        sql('DROP TRIGGER reject_commit ON devices')
        assert inventory(alice) == {'devices': []}
        # Terminate only this fixture connection inside COMMIT. The client cannot
        # infer success or rollback from the missing acknowledgement.
        sql("""CREATE FUNCTION lose_ack() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN
                PERFORM pg_terminate_backend(pg_backend_pid()); RETURN NEW; END $$;
                CREATE CONSTRAINT TRIGGER lose_ack AFTER INSERT ON devices DEFERRABLE INITIALLY DEFERRED
                    FOR EACH ROW EXECUTE FUNCTION lose_ack()""")
        call('devices/pair', ref, alice, 504)
        sql('DROP TRIGGER lose_ack ON devices')
        assert inventory(alice) == {'devices': []}
        print('PASS P4 lost COMMIT acknowledgement is ambiguous, not a claimed rollback', flush=True)

        # A saturated invalid-credential budget is not authority to block valid
        # credentials, and a valid request does not clear a source's failures.
        for _ in range(5):
            assert request('POST', invalid, source)[0] == 401
        call('pairings/status', {'id': 'bad'}, bad | source, 400)
        call('pairings/status', ref, bad | source, 429)
        call('pairings/cancel', ref, d, 204)
        assert request('POST', invalid, source)[0] == 429
        print('PASS P4 source throttling counts invalid credentials only, preserving cancellation', flush=True)
