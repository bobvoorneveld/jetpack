"""Exercise only a disposable PostgreSQL cluster and the local API binary."""
from contextlib import contextmanager
from concurrent.futures import ThreadPoolExecutor
import http.client
import hashlib
import json
import tempfile
import uuid
import os
from pathlib import Path
import secrets
import shutil
import socket
import sys
import subprocess as sp
import time

ROOT = Path(__file__).resolve().parents[1]

API_PORT = int(os.environ.get('JETPACK_TEST_PORT', '28135'))
if not 1024 <= API_PORT <= 65535 or API_PORT == 18080:
    raise ValueError('Use a dedicated non-staging loopback port')


def docker(*args, data=None, env=None):
    return sp.run(['docker', '--host=unix:///var/run/docker.sock', *args], input=data, text=True, check=True,
                  stdout=sp.PIPE, env=env).stdout.strip()


def check(cluster):
    def sql(statement):
        return docker('exec', '-i', cluster, 'psql', '-XAtq', '-v', 'ON_ERROR_STOP=1',
                      '-U', 'fixture', '-d', 'identity', data=statement)

    for _ in range(100):
        if sp.run(['docker', '--host=unix:///var/run/docker.sock', 'exec', cluster, 'pg_isready', '-q', '-h', '127.0.0.1',
                   '-U', 'fixture', '-d', 'identity']).returncode == 0:
            break
        time.sleep(.2)
    else:
        raise RuntimeError('PostgreSQL startup timeout')
    for migration in sorted((ROOT / 'infra/migrations').glob('*.sql')):
        if migration.name == '001_identity.sql':
            sql("""CREATE SCHEMA shadow;
                CREATE TABLE shadow.users (id uuid PRIMARY KEY);
                CREATE TABLE shadow.devices (user_id uuid, id uuid, UNIQUE (user_id, id));
                SET search_path = shadow, public;
                """ + migration.read_text())
            assert sql("SELECT count(*) FROM pg_tables WHERE schemaname='public'") == '3', '001 created tables outside public'
            assert sql("""SELECT count(*) FROM pg_constraint c JOIN pg_class target ON target.oid=c.confrelid
                          WHERE c.contype='f' AND c.connamespace='public'::regnamespace
                          AND target.relnamespace='public'::regnamespace""") == '3', '001 foreign keys outside public'
            print('PASS identity tables and references ignore shadow schema', flush=True)
        else:
            sql(migration.read_text())
    tables = sql("SELECT tablename FROM pg_tables WHERE schemaname='public' ORDER BY 1")
    assert tables.splitlines() == ['device_challenges', 'devices', 'email_credentials', 'mission_chunks', 'missions', 'pairing', 'pairing_attempts', 'passkeys', 'sessions', 'users'], repr(tables)
    print('PASS identity and Mission migrations on empty database', flush=True)

    # Independently upgrade a populated 006 database inside the disposable cluster.
    sql('CREATE DATABASE upgrade')
    def upgrade(statement):
        return sql('\\connect upgrade\n' + statement)

    migrations = ROOT / 'infra/migrations'
    for path in sorted(migrations.glob('00[1-6]_*.sql')):
        upgrade(path.read_text())
    existing = uuid.uuid4()
    upgrade(f"""INSERT INTO users VALUES ('{existing}');
        INSERT INTO email_credentials(user_id,email,password_hash)
            VALUES ('{existing}', 'upgrade@example.invalid', '$argon2id$v=19$synthetic');
        INSERT INTO passkeys VALUES ('synthetic','{existing}','key',42);
        INSERT INTO devices(user_id) VALUES ('{existing}');
        INSERT INTO sessions SELECT sha256('upgrade'),user_id,id,now(),NULL FROM devices;""")
    snapshot = """SELECT row_to_json(u),row_to_json(e),row_to_json(p),row_to_json(d),row_to_json(s)
        FROM users u JOIN email_credentials e ON e.user_id=u.id JOIN passkeys p ON p.user_id=u.id
        JOIN devices d ON d.user_id=u.id JOIN sessions s ON s.device_id=d.id"""
    before = upgrade(snapshot)
    upgrade((migrations / '007_missions.sql').read_text())
    assert upgrade('SELECT count(*) FROM public.missions') == '0'
    from mission_smoke import MISSION, ORIGINAL, exercise_upload
    upgrade(f"""INSERT INTO public.missions
        SELECT user_id,'{MISSION}',id,1,0,1700000000123,91000,7,decode('{ORIGINAL.hex()}','hex') FROM devices""")
    upgrade((migrations / '008_mission_chunks.sql').read_text())
    assert before and upgrade(snapshot) == before
    assert upgrade("SELECT encode(original,'hex') FROM public.missions") == ORIGINAL.hex()
    assert upgrade('SELECT count(*) FROM public.mission_chunks') == '0'
    print('PASS Mission upgrade preserves accounts, credentials, devices and sessions', flush=True)
    api_secret = secrets.token_hex(24)
    sql(f"""CREATE ROLE jetpack_api LOGIN PASSWORD '{api_secret}';
GRANT USAGE ON SCHEMA public TO jetpack_api;
GRANT SELECT, INSERT ON public.missions TO jetpack_api;
GRANT SELECT, INSERT, DELETE ON public.mission_chunks TO jetpack_api;
GRANT SELECT, INSERT, DELETE ON public.device_challenges TO jetpack_api;
GRANT SELECT, INSERT, UPDATE (state, code, secret_digest, account, approval, nonce, comparison, accepted, failures)
    ON public.pairing TO jetpack_api;
GRANT INSERT (user_id, public_key, name, model) ON public.devices TO jetpack_api;
GRANT SELECT, INSERT, DELETE ON public.pairing_attempts TO jetpack_api;
GRANT SELECT, UPDATE (revoked_at) ON public.devices TO jetpack_api;
GRANT SELECT ON public.sessions, public.email_credentials, public.passkeys TO jetpack_api;
GRANT INSERT (token_digest, user_id, device_id, expires_at), UPDATE (revoked_at) ON public.sessions TO jetpack_api;
GRANT UPDATE (password_hash, must_change_password, temporary_expires_at) ON public.email_credentials TO jetpack_api;
GRANT INSERT (credential_id, user_id, public_key, sign_count), UPDATE (sign_count) ON public.passkeys TO jetpack_api;
    """)
    user = uuid.uuid4()
    token = secrets.token_hex(32)

    def rejected(statement, violation):
        result = sql(f"""DO $$ BEGIN
            {statement};
            EXCEPTION WHEN {violation} THEN RETURN;
            END $$;
            SELECT count(*) FROM sessions;""")
        assert result == '0', f'expected {violation}, stored {result} invalid sessions'

    sql(f"INSERT INTO users VALUES ('{user}')")
    rejected(f"INSERT INTO sessions VALUES ('short','{user}',NULL,now())", 'check_violation')
    print('PASS digest length')
    other, device = uuid.uuid4(), uuid.uuid4()
    sql(f"INSERT INTO users VALUES ('{other}'); INSERT INTO devices VALUES ('{device}','{user}')")
    rejected(f"INSERT INTO sessions VALUES (sha256('wrong'),'{other}','{device}',now())",
             'foreign_key_violation')
    print('PASS device ownership')
    # Same synthetic Argon2id fixture as EmailAuthTests.
    phc = '$argon2id$v=19$m=65536,t=3,p=1$SiOXRybiJPz/PlnN9XqBmw$bc7LPfF/IpxRMo8ex7FzDCBC883FjeLnhFrbah901J0'
    sql(f"INSERT INTO email_credentials VALUES ('{user}','alice@example.test','{phc}')")
    for address, encoded, violation in [('alice@example.test', phc, 'unique_violation'),
                                        (' Bob@example.test ', phc, 'check_violation'),
                                        ('bob@example.test', 'invalid', 'check_violation')]:
        sql(f"""DO $$ BEGIN
            INSERT INTO email_credentials VALUES ('{other}','{address}','{encoded}');
            RAISE EXCEPTION 'invalid credential accepted';
            EXCEPTION WHEN {violation} THEN RETURN;
            END $$;""")
    sql(f"INSERT INTO email_credentials VALUES ('{other}','bob@example.test','{phc}')")
    print('PASS unique normalized credentials and hash type')
    columns = sql("SELECT column_name FROM information_schema.columns WHERE table_schema='public' AND table_name='email_credentials'")
    assert {'must_change_password', 'temporary_expires_at'} <= set(columns.splitlines()), 'temporary credential fields missing'
    sql("""DO $$ BEGIN
        UPDATE email_credentials SET must_change_password=true;
        RAISE EXCEPTION 'missing expiry accepted';
        EXCEPTION WHEN check_violation THEN RETURN;
        END $$;""")
    print('PASS temporary credentials require expiry')
    sql(f"""INSERT INTO sessions(token_digest,user_id,expires_at)
            VALUES (decode('{hashlib.sha256(token.encode()).hexdigest()}','hex'),'{user}',now()+interval '10 minutes');""")
    port = docker('port', cluster, '5432/tcp').removeprefix('127.0.0.1:')
    assert port.isdecimal(), port

    def request(method, path, headers, body=None):
        conn = http.client.HTTPConnection('127.0.0.1', API_PORT, timeout=10)
        try:
            conn.request(method, path, body=body, headers=headers)
            response = conn.getresponse()
            if response.status == 429 and (path.startswith(('/v1/pairings', '/v1/devices/')) or path == '/internal/pairing/invalid'):
                assert 1 <= int(response.getheader('Retry-After')) <= 300
            if path.startswith('/v1/') or path == '/internal/pairing/invalid':
                assert response.getheader('Cache-Control') == 'no-store', (path, response.status)
            return response.status, response.read(), response.getheader('Set-Cookie')
        finally:
            conn.close()

    def get(path, bearer):
        return request('GET', path, {'Authorization': 'Bearer ' + bearer})[:2]

    origin = 'https://localhost:8443'
    browser_port = None
    if os.environ.get('JETPACK_BROWSER_TEST') == '1':
        with socket.socket() as probe:
            probe.bind(('127.0.0.1', 0))
            browser_port = probe.getsockname()[1]
        origin = f'https://localhost:{browser_port}'
    enabled = dict(JETPACK_WEBAUTHN_PYTHON=sys.executable, JETPACK_EMAIL_AUTH='1', JETPACK_AUTH_ORIGIN=origin)
    headers = {'Origin': origin, 'X-Jetpack-CSRF': '1', 'Content-Type': 'application/json'}

    def login(email=' Alice@EXAMPLE.test ', secret='synthetic-only', expected=204):
        payload = json.dumps({'email': email, 'password': secret})
        status, body, cookie = request('POST', '/v1/auth/login', headers, payload)
        assert status == expected, f'login: expected {expected}, got {status}'
        assert not body
        if expected != 204:
            assert cookie is None
            return
        field, *attributes = cookie.split('; ')
        assert set(attributes) == {'Secure', 'HttpOnly', 'Path=/', 'SameSite=Strict', 'Max-Age=28800'}
        assert field.startswith('__Host-jetpack=')
        return field

    def me(cookie, owner=None):
        status, body, _ = request('GET', '/v1/me', {'Cookie': cookie})
        if owner is None:
            assert status == 401
        else:
            assert status == 200 and json.loads(body) == {'id': str(owner).upper()}

    def digest(cookie):
        raw = cookie.split('=', 1)[1]
        assert len(raw) == 43
        return hashlib.sha256(raw.encode()).hexdigest()

    with tempfile.NamedTemporaryFile(mode='w') as ca:
        ca.write(docker('exec', cluster, 'cat', '/tmp/pg.pem') + '\n')
        ca.flush()
        env = dict(JETPACK_TEST_PORT=str(API_PORT), JETPACK_EMAIL_AUTH='', JETPACK_AUTH_ORIGIN='', PGHOST='localhost', PGPORT=port, PGDATABASE='identity',
                   PGUSER='jetpack_api', PGPASSWORD=api_secret, PGSSLROOTCERT=ca.name)

        @contextmanager
        def running(binary=ROOT / '.build/debug/JetpackAPI', **overrides):
            server = sp.Popen([binary], env=env | overrides)
            try:
                for _ in range(100):
                    assert server.poll() is None, 'API exited'
                    try:
                        if get('/health', 'probe')[0] == 200:
                            break
                    except ConnectionRefusedError:
                        time.sleep(.05)
                else:
                    raise RuntimeError('API startup timeout')
                assert server.poll() is None
                yield
            finally:
                server.terminate()
                try:
                    server.wait(timeout=5)
                except sp.TimeoutExpired:
                    server.kill()
                    server.wait()

        if browser_port is not None:
            # Trust only this ephemeral leaf's SPKI in an isolated Chromium process.
            # Never install a CA or weaken the host/browser trust store.
            import base64
            with tempfile.TemporaryDirectory() as directory:
                cert, key = Path(directory) / 'browser.pem', Path(directory) / 'browser.key'
                sp.run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1',
                        '-subj', '/CN=localhost', '-addext', 'subjectAltName=DNS:localhost',
                        '-keyout', str(key), '-out', str(cert)], check=True, stdout=sp.DEVNULL, stderr=sp.DEVNULL)
                public = sp.run(['openssl', 'x509', '-in', str(cert), '-pubkey', '-noout'],
                                check=True, stdout=sp.PIPE).stdout
                der = sp.run(['openssl', 'pkey', '-pubin', '-outform', 'DER'], input=public,
                             check=True, stdout=sp.PIPE).stdout
                fingerprint = base64.b64encode(hashlib.sha256(der).digest()).decode()
                with running(**enabled):
                    sp.run(['node', str(ROOT.parent / 'web/integration/passkey.mjs')], check=True,
                           timeout=90, env=os.environ | {
                               'JETPACK_TEST_PORT': str(API_PORT), 'JETPACK_BROWSER_ORIGIN': origin,
                               'JETPACK_BROWSER_CERT': str(cert), 'JETPACK_BROWSER_KEY': str(key),
                               'JETPACK_BROWSER_SPKI': fingerprint, 'JETPACK_BROWSER_USER': str(user)})
                    assert sql(f"SELECT count(*) FROM passkeys WHERE user_id='{user}'") == '1'
                    assert sql(f"SELECT count(*) FROM sessions WHERE user_id='{user}' AND revoked_at IS NOT NULL") == '1'
                    print('PASS browser credential persisted in disposable PostgreSQL; logout revocation stored')
            return

        if not any(os.environ.get(key) == '1' for key in ('JETPACK_P3_ONLY', 'JETPACK_P4_ONLY')):
            exercise_upload(sql, running, request, token, API_PORT, enabled)
            if os.environ.get('JETPACK_UPLOAD_ONLY') == '1':
                return
            alice, bob = uuid.uuid4(), uuid.uuid4()
            sql(f"INSERT INTO users VALUES ('{alice}'), ('{bob}')")
            # nextval survives rollback, proving the insert ran before access expired.
            sql("""CREATE SEQUENCE mission_attempt;
                GRANT USAGE ON SEQUENCE mission_attempt TO jetpack_api;
                CREATE FUNCTION delay_mission() RETURNS trigger LANGUAGE plpgsql AS $$
                BEGIN
                    PERFORM nextval('mission_attempt');
                    PERFORM pg_sleep(1.1);
                    RETURN NEW;
                END $$;
                CREATE TRIGGER delay_mission AFTER INSERT ON missions FOR EACH ROW
                    WHEN (NEW.mission_id = '13345678-1234-4234-8234-123456789abc')
                    EXECUTE FUNCTION delay_mission();""")
            result = sp.run(['swift', 'test', '-j', '2', '--filter', 'syncDatabaseAccess'],
                            cwd=ROOT, timeout=120, text=True, stdout=sp.PIPE,
                            env=os.environ | env | {'JETPACK_SYNC_ALICE': str(alice), 'JETPACK_SYNC_BOB': str(bob)})
            print(result.stdout, flush=True)
            result.check_returncode()
            assert 'Completed scoped sync transaction fixture' in result.stdout, 'Swift integration test did not run'
            assert sql('SELECT is_called FROM mission_attempt') == 't'
            assert sql('SELECT count(*) FROM missions') == '2'
            print('PASS Mission durable reload, isolation and actual insert rollback', flush=True)
            sql(f"DELETE FROM users WHERE id IN ('{alice}', '{bob}')")
            if os.environ.get('JETPACK_SYNC_ONLY') == '1':
                return

        from p4_smoke import exercise
        exercise(sql, running, enabled, request, headers, user, other)
        sql(f"DELETE FROM sessions WHERE token_digest <> sha256('{token}')")
        if os.environ.get('JETPACK_P4_ONLY') == '1' or os.environ.get('JETPACK_P3_ONLY') == '1':
            return

        for overrides in ({}, {'JETPACK_AUTH_ORIGIN': origin}, {'JETPACK_EMAIL_AUTH': '1'},
                          enabled | {'JETPACK_AUTH_ORIGIN': 'http://localhost'},
                          enabled | {'PGSSLROOTCERT': ''}):
            with running(**overrides):
                login(expected=503)
        print('PASS disabled by default, incomplete or insecure configuration')

        def concurrent_reset(update, attempt=login, *args):
            # Keep the new credential uncommitted: lookup sees the old one, but
            # issuing a session must wait for the writer and recheck its result.
            before = sql('SELECT count(*) FROM sessions')
            with ThreadPoolExecutor(1) as pool, sp.Popen(
                ['docker', '--host=unix:///var/run/docker.sock', 'exec', '-i', cluster,
                 'psql', '-XAtq', '-v', 'ON_ERROR_STOP=1', '-U', 'fixture', '-d', 'identity'],
                stdin=sp.PIPE, stdout=sp.PIPE, text=True
            ) as writer:
                writer.stdin.write(f"BEGIN; UPDATE email_credentials SET {update} WHERE user_id='{user}'; SELECT 'ready';\n")
                writer.stdin.flush()
                assert writer.stdout.readline().strip() == 'ready'
                pending = pool.submit(attempt, *args, expected=401)
                deadline = time.monotonic() + 5
                waited = False
                while not pending.done():
                    if sql("SELECT 1 FROM pg_stat_activity WHERE usename='jetpack_api' AND wait_event_type='Lock'") == '1':
                        waited = True
                        break
                    assert time.monotonic() < deadline, 'login did not reach credential lock'
                writer.communicate('COMMIT;\n', timeout=5)
                assert writer.returncode == 0
                pending.result()
                assert waited, 'login returned before the credential reset committed'
            assert sql('SELECT count(*) FROM sessions') == before
            sql(f"""UPDATE email_credentials SET password_hash='{phc}', must_change_password=false,
                    temporary_expires_at=NULL WHERE user_id='{user}'""")

        with running(**enabled):
            concurrent_reset(f"password_hash='{phc[:-1]}4'")
            print('PASS concurrent hash replacement denies stale password session', flush=True)
            concurrent_reset("must_change_password=true, temporary_expires_at=now()+interval '1 hour'")
            print('PASS concurrent temporary reset denies unchanged password session', flush=True)

        with running(**enabled):
            alice = login()
            login(secret='wrong', expected=401)
            login(email='missing@example.test', expected=401)
            bob = login('bob@example.test')
            me(alice, user)
            me(bob, other)
            assert sql('SELECT count(*) FROM sessions') == '3'
            for cookie, owner in [(alice, user), (bob, other)]:
                assert sql(f"""SELECT count(*) FROM sessions WHERE user_id='{owner}' AND device_id IS NULL
                    AND revoked_at IS NULL AND token_digest=decode('{digest(cookie)}','hex')
                    AND expires_at BETWEEN now()+interval '7 hours 59 minutes' AND now()+interval '8 hours 1 minute'""") == '1'
                assert cookie.split('=', 1)[1] not in sql('SELECT row_to_json(s) FROM sessions s')
            print('PASS normalized login, Argon2id, isolated identities and digest-only sessions')
        with running(**enabled):
            me(alice, user)
            me(bob, other)
            sql(f"UPDATE sessions SET expires_at=now() WHERE token_digest=decode('{digest(bob)}','hex')")
            me(bob)
            me(alice, user)
            print('PASS persistent cookies across restart and isolated expiry')
        def logout(cookie, expected=204):
            status, body, cleared = request('POST', '/v1/auth/logout', headers | {'Cookie': cookie})
            assert status == expected, f'logout: expected {expected}, got {status}'
            assert not body
            if expected == 204:
                assert cleared.endswith('Max-Age=0')
            else:
                assert cleared is None

        with running(**enabled):
            second = login()
            active = login('bob@example.test')
            device_cookie = login()
            sql(f"UPDATE sessions SET device_id='{device}' WHERE token_digest=decode('{digest(device_cookie)}','hex')")
            me(device_cookie)
            logout(alice)
            logout(device_cookie)
            assert sql(f"SELECT count(*) FROM sessions WHERE revoked_at IS NOT NULL AND token_digest=decode('{digest(alice)}','hex')") == '1'
            assert sql('SELECT count(*) FROM sessions WHERE revoked_at IS NOT NULL') == '1'
            me(alice)
        with running(**enabled):
            me(alice)
            me(second, user)
            me(active, other)
            print('PASS durable logout, sibling, other user and device isolation')
            def pk(path, payload, cookie='', expected=200, extra=None):
                status, body, issued = request('POST', '/v1/auth/passkey/' + path,
                    headers | {'Cookie': cookie} | (extra or {}), json.dumps(payload))
                assert status == expected, (path, status, expected)
                if status >= 400:
                    assert not issued
                return json.loads(body) if body else None, issued

            password_input = {'password': 'synthetic-only'}
            options, _ = pk('register/options', password_input, second)
            creation = options['options']
            assert creation['rp']['id'] == 'localhost' and creation['challenge'] and options['challengeId']
            assert creation['authenticatorSelection']['residentKey'] == 'required'
            assert creation['authenticatorSelection']['userVerification'] == 'required'
            pk('register/options', password_input, expected=401)
            pk('register/options', password_input, alice, 401)
            pk('register/options', {'password': 'wrong'}, second, 401)
            print('PASS passkey enrollment options require active cookie and current password')
            import base64
            import cbor2
            from cryptography.hazmat.primitives.asymmetric import ec
            from cryptography.hazmat.primitives import hashes

            def b64(data):
                return base64.urlsafe_b64encode(data).rstrip(b'=').decode()

            key = ec.generate_private_key(ec.SECP256R1())
            point = key.public_key().public_numbers()
            cose = cbor2.dumps({1: 2, 3: -7, -1: 1, -2: point.x.to_bytes(32, 'big'),
                                -3: point.y.to_bytes(32, 'big')})
            identifier = secrets.token_bytes(32)
            handle = creation['user']['id']

            def proof(packet, *, site=origin, domain='localhost', uv=True, counter=1,
                      owner=handle, signer=key, challenge=None):
                register = 'rp' in packet['options']
                client = json.dumps({'type': 'webauthn.create' if register else 'webauthn.get',
                                     'challenge': challenge or packet['options']['challenge'],
                                     'origin': site, 'crossOrigin': False}).encode()
                flags = 1 | (4 if uv else 0) | (64 if register else 0)
                data = hashlib.sha256(domain.encode()).digest() + bytes([flags]) + counter.to_bytes(4, 'big')
                response = {'clientDataJSON': b64(client)}
                if register:
                    data += bytes(16) + len(identifier).to_bytes(2, 'big') + identifier + cose
                    response['attestationObject'] = b64(cbor2.dumps({'fmt': 'none', 'authData': data, 'attStmt': {}}))
                else:
                    signature = signer.sign(data + hashlib.sha256(client).digest(), ec.ECDSA(hashes.SHA256()))
                    response.update(signature=b64(signature), authenticatorData=b64(data), userHandle=owner)
                return {'credential': {'id': b64(identifier), 'rawId': b64(identifier), 'type': 'public-key',
                                       'response': response}, 'challengeId': packet['challengeId']}

            pk('register/options', password_input, device_cookie, 401)
            pk('register/options', password_input, '', 401, {'Authorization': 'Bearer ' + token})
            for invalid in [dict(uv=False), dict(site=origin+'/'), dict(domain='example.test')]:
                bad_options, _ = pk('register/options', password_input, second)
                pk('register/verify', proof(bad_options, **invalid), second, 401)
                pk('register/verify', proof(bad_options), second, 401)
            assert sql('SELECT count(*) FROM passkeys') == '0'
            registration = proof(options)
            pk('register/verify', registration, active, 401)
            pk('register/verify', registration, '', 401)
            pk('register/verify', registration, second, 204)
            pk('register/verify', registration, second, 401)
            assert sql('SELECT count(*) FROM passkeys') == '1'
            print('PASS synthetic ES256 registration and replay rejection')
            def start():
                packet, issued = pk('login/options', {})
                assert packet['options']['rpId'] == 'localhost'
                assert packet['options']['userVerification'] == 'required'
                assert not packet['options'].get('allowCredentials')
                assert 'HttpOnly' in issued and 'SameSite=Strict' in issued and 'Secure' in issued
                return packet, issued.split(';')[0]

            packet, browser = start()
            assertion = proof(packet, counter=2)
            pk('login/verify', assertion, '', 401)
            pk('login/verify', assertion, start()[1], 401)
            with ThreadPoolExecutor(2) as pool:
                outcomes = list(pool.map(lambda _: request('POST', '/v1/auth/passkey/login/verify',
                    headers | {'Cookie': browser}, json.dumps(assertion)), range(2)))
            assert sorted(x[0] for x in outcomes) == [204, 401], [x[0] for x in outcomes]
            issued, = [cookie for status, body, cookie in outcomes if status == 204 and not body]
            field, *attributes = issued.split('; ')
            assert set(attributes) == {'Secure', 'HttpOnly', 'Path=/', 'SameSite=Strict', 'Max-Age=28800'}
            me(field, user)
            logout(field)
            me(field)
            print('PASS discoverable login, browser binding, concurrent single use, session and logout')
            packet, browser = start()
            concurrent_reset("must_change_password=true, temporary_expires_at=now()+interval '1 hour'",
                             pk, 'login/verify', proof(packet, counter=3), browser)
            assert sql('SELECT sign_count FROM passkeys') == '2'
            print('PASS concurrent temporary reset denies passkey session without advancing counter', flush=True)
            for invalid in [dict(uv=False), dict(site=origin+'/'), dict(domain='example.test'),
                            dict(signer=ec.generate_private_key(ec.SECP256R1())), dict(owner=None),
                            dict(owner=b64(str(other).upper().encode())), dict(challenge=b64(secrets.token_bytes(32)))]:
                packet, browser = start()
                pk('login/verify', proof(packet, counter=3, **invalid), browser, 401)
                pk('login/verify', proof(packet, counter=3), browser, 401)
            packet, browser = start()
            pk('login/verify', proof(packet, counter=2), browser, 401)
            assert sql('SELECT sign_count FROM passkeys') == '2'
            print('PASS UV, exact origin, RP, signature, handle, challenge, failed replay and counter checks')
            for action in ('register/options','register/verify','login/options','login/verify'):
                pk(action, {}, second, 403, {'Origin': origin + '.invalid'})
                pk(action, {}, second, 403, {'X-Jetpack-CSRF': ''})
            duplicate, _ = pk('register/options', password_input, active)
            pk('register/verify', proof(duplicate), active, 401)
            assert sql('SELECT count(*) FROM passkeys') == '1'
            assert sql('SELECT user_id FROM passkeys') == str(user)
            print('PASS all endpoint CSRF and origin checks; cross-user duplicate rejected')


            pk('register/options', password_input, second, 429)
        with running(**enabled):
            failures = []
            for mutation in ('temporary reset', 'session revocation'):
                enrollment_cookie = login()
                packet, _ = pk('register/options', password_input, enrollment_cookie)
                original_identifier = identifier
                identifier = secrets.token_bytes(32)
                enrollment = proof(packet)
                identifier = original_identifier
                before = sql('SELECT count(*) FROM passkeys')
                session_match = f"token_digest=decode('{digest(enrollment_cookie)}','hex')"
                with ThreadPoolExecutor(1) as pool, sp.Popen(
                    ['docker', '--host=unix:///var/run/docker.sock', 'exec', '-i', cluster,
                     'psql', '-XAtq', '-v', 'ON_ERROR_STOP=1', '-U', 'fixture', '-d', 'identity'],
                    stdin=sp.PIPE, stdout=sp.PIPE, text=True
                ) as writer:
                    update = (f"UPDATE email_credentials SET must_change_password=true, "
                              f"temporary_expires_at=now()+interval '1 hour' WHERE user_id='{user}'"
                              if mutation == 'temporary reset' else
                              f"UPDATE sessions SET revoked_at=now() WHERE {session_match}")
                    writer.stdin.write(f"BEGIN; {update}; SELECT 'ready';\n")
                    writer.stdin.flush()
                    assert writer.stdout.readline().strip() == 'ready'
                    pending = pool.submit(request, 'POST', '/v1/auth/passkey/register/verify',
                                          headers | {'Cookie': enrollment_cookie}, json.dumps(enrollment))
                    deadline = time.monotonic() + 5
                    waited = False
                    while not pending.done():
                        if sql("SELECT 1 FROM pg_stat_activity WHERE usename='jetpack_api' AND wait_event_type='Lock'") == '1':
                            waited = True
                            break
                        assert time.monotonic() < deadline, 'enrollment did not reach eligibility lock'
                    # Match password recovery's credential-then-session lock order.
                    # Taking the session lock only after enrollment has started also
                    # catches registration holding a session lock while awaiting credentials.
                    revoke = (f"UPDATE sessions SET revoked_at=now() WHERE {session_match}; "
                              if mutation == 'temporary reset' else '')
                    writer.communicate(revoke + 'COMMIT;\n', timeout=5)
                    assert writer.returncode == 0
                    status, body, issued = pending.result()
                after = sql('SELECT count(*) FROM passkeys')
                if status != 401 or body or issued or not waited or after != before:
                    failures.append(f'{mutation}: expected waiting then 401/no credential; '
                                    f'got status={status}, waited={waited}, rows={before}->{after}')
                sql(f"""UPDATE email_credentials SET must_change_password=false,
                        temporary_expires_at=NULL WHERE user_id='{user}'""")
            assert not failures, '; '.join(failures)
            print('PASS writer-first temporary reset and session revocation deny enrollment without durable credentials', flush=True)
        with tempfile.TemporaryDirectory() as directory:
            binary = shutil.copy2(ROOT / '.build/debug/JetpackAPI', directory)
            for empty_bundle in (True, False):
                bundle = Path(directory) / 'JetpackAPI_JetpackAPI.resources'
                if empty_bundle:
                    bundle.mkdir()
                else:
                    bundle.rmdir()
                with running(binary, SWIFT_BACKTRACE='enable=no', **enabled):
                    packet, browser = start()
                    try:
                        pk('login/verify', proof(packet, counter=3), browser, 503)
                    except ConnectionError:
                        raise AssertionError('missing verifier terminated API instead of returning 503') from None
                    assert get('/health', 'probe')[0] == 200
                    assert sql('SELECT sign_count FROM passkeys') == '2'
            print('PASS missing verifier script or bundle returns 503 without terminating API', flush=True)
        with running(**enabled):
            for _ in range(30):
                pk('login/options', {})
            pk('login/options', {}, expected=429)
            pk('register/options', {'password': 'synthetic-only'}, second)
            print('PASS public options rate limited independently of password/enrollment budget')
        # A controlled worker stands in for a stalled verifier, never a deployed process.
        with tempfile.TemporaryDirectory() as directory:
            worker = Path(directory) / 'slow-verifier'
            marker = Path(directory) / 'started'
            worker.write_text(f'#!/bin/sh\n/usr/bin/touch "{marker}"\nexec /bin/sleep 2\n')
            worker.chmod(0o700)
            with running(**(enabled | {'JETPACK_WEBAUTHN_PYTHON': str(worker)})):
                packet, browser = start()
                other_packet, other_browser = start()
                with ThreadPoolExecutor(1) as pool:
                    first = pool.submit(pk, 'login/verify', proof(packet, counter=3), browser, 503)
                    deadline = time.monotonic() + 5
                    while not marker.exists():
                        assert time.monotonic() < deadline, 'worker did not start'
                        time.sleep(.01)
                    began = time.monotonic()
                    pk('login/verify', proof(other_packet, counter=3), other_browser, 429)
                    assert time.monotonic() - began < 1, 'overload queued instead of failing fast'
                    first.result()
                assert sql('SELECT sign_count FROM passkeys') == '2'
            print('PASS verifier overload rejected promptly without a queued worker')
            worker.write_text(f'#!/bin/sh\nexec /bin/sleep 8\n')
            with running(**(enabled | {'JETPACK_WEBAUTHN_PYTHON': str(worker)})):
                packet, browser = start()
                began = time.monotonic()
                pk('login/verify', proof(packet, counter=3), browser, 503)
                assert time.monotonic() - began < 6, 'stalled worker exceeded supervisor deadline'
                assert sql('SELECT sign_count FROM passkeys') == '2'
                worker.write_text(f'#!/bin/sh\nexec "{sys.executable}" "$@"\n')
                packet, browser = start()
                _, cookie = pk('login/verify', proof(packet, counter=3), browser, 204)
                me(cookie.split(';')[0], user)
            print('PASS supervisor kills stalled worker and releases admission for recovery')
        with running(**enabled):
            sql('ALTER TABLE sessions RENAME TO unavailable')
            login(expected=503)
            logout(second, 503)
            me(second)
            sql('ALTER TABLE unavailable RENAME TO sessions')
            me(second, user)
            sql('ALTER TABLE email_credentials RENAME TO unavailable')
            login(expected=503)
            sql('ALTER TABLE unavailable RENAME TO email_credentials')
            print('PASS failed credential lookup, session insert and revocation fail closed')
        with running(**(enabled | {'JETPACK_AUTH_ORIGIN': 'https://127.0.0.1:8443'})):
            headers['Origin'] = 'https://127.0.0.1:8443'
            me(login(), user)  # Password recovery remains usable with this email origin.
            for action in ('register/options', 'register/verify', 'login/options', 'login/verify'):
                pk(action, {}, expected=503)
            headers['Origin'] = origin
            print('PASS IP origin keeps password fallback but disables invalid WebAuthn RP')
        staging = 'https://staging.jetpack.bobvoorneveld.nl'
        for invalid in [staging + '.invalid', staging + '/', staging + ':443', 'https://localhost:65536']:
            with running(**(enabled | {'JETPACK_AUTH_ORIGIN': invalid})):
                login(expected=503)
        with running(**(enabled | {'JETPACK_AUTH_ORIGIN': staging})):
            login(expected=403)
            headers['Origin'] = staging
            me(login(), user)
            headers['Origin'] = origin
            print('PASS exact staging origin only; HTTP remains loopback')
        with running(**enabled):
            count = sql('SELECT count(*) FROM sessions')
            sql(f"UPDATE email_credentials SET must_change_password=true, temporary_expires_at=now()+interval '1 hour' WHERE user_id='{user}'")
            login(secret='wrong', expected=401)
            payload = json.dumps({'email': ' Alice@example.test ', 'password': 'synthetic-only'})
            status, body, cookie = request('POST', '/v1/auth/login', headers, payload)
            assert status == 403, f'temporary login expected 403, got {status}'
            assert cookie is None and json.loads(body) == {'mustChangePassword': True}
            sql(f"UPDATE email_credentials SET temporary_expires_at=now() WHERE user_id='{user}'")
            login(expected=401)
            assert sql('SELECT count(*) FROM sessions') == count
            print('PASS only valid temporary credentials receive challenge, never a session')

        replacement = secrets.token_hex(8)[:15]

        def change(new=replacement, old='synthetic-only', email=' Alice@EXAMPLE.test '):
            payload = json.dumps({'email': email, 'password': old, 'newPassword': new})
            status, body, cookie = request('POST', '/v1/auth/change-password', headers, payload)
            assert cookie is None and not body
            return status

        with running(**enabled):
            status = change()
            assert status == 401, f'expired change expected 401, got {status}'
            assert change(email='bob@example.test') == 401
            sql(f"UPDATE email_credentials SET temporary_expires_at=now()+interval '1 hour' WHERE user_id='{user}'")
            assert change(old='wrong') == 401
            assert change(new=replacement[:-1]) == 400
            sql('ALTER TABLE sessions RENAME TO unavailable')
            assert change() == 503
            sql('ALTER TABLE unavailable RENAME TO sessions')
            assert sql(f"SELECT must_change_password FROM email_credentials WHERE user_id='{user}'") == 't'
            print('PASS change requires temporary, valid, unexpired credentials; short password denied; atomic rollback')
        with running(**enabled):
            with ThreadPoolExecutor(2) as pool:
                results = list(pool.map(change, [replacement, replacement]))
            assert sorted(results) == [204, 401], results
            assert sql('SELECT count(*) FROM sessions') == count
            assert sql(f"SELECT count(*) FROM sessions WHERE user_id='{user}' AND revoked_at IS NULL") == '0'
            assert sql(f"""SELECT count(*) FROM email_credentials WHERE user_id='{user}' AND NOT must_change_password
                          AND temporary_expires_at IS NULL AND password_hash LIKE '$argon2id$v=19$m=65536,t=3,p=1$%'""") == '1'
            me(second)
            me(active, other)
            assert change() == 401
            login(expected=401)
            me(login(secret=replacement), user)
            print('PASS single-use concurrent change, old sessions revoked, other user retained, fresh login required')
        with running(**enabled):
            sql(f"UPDATE email_credentials SET must_change_password=true, temporary_expires_at=now()+interval '1 hour' WHERE user_id='{user}'")
            assert change(old=replacement, new=replacement) == 400
            assert change(old=replacement, new=secrets.token_hex(16)) == 204
            print('PASS same password denied even at minimum length')
        with running():
            me(active)
            # The password change revoked the original bearer too. Seed a fresh one.
            assert get('/v1/me', token)[0] == 401
            token = secrets.token_hex(32)
            sql(f"""DELETE FROM sessions;
                INSERT INTO sessions(token_digest,user_id,expires_at)
                VALUES (decode('{hashlib.sha256(token.encode()).hexdigest()}','hex'),'{user}',now()+interval '10 minutes');""")
            status, body = get('/v1/me', token)
            assert status == 200, f'valid digest: expected 200, got {status}'
            assert json.loads(body) == {'id': str(user).upper()}
            print('PASS live identity via TLS', flush=True)
            assert get('/v1/me', 'unknown')[0] == 401
            assert get('/v1/me', sql("SELECT encode(token_digest,'hex') FROM sessions"))[0] == 401
            for change in (f"device_id='{device}'", 'device_id=NULL, expires_at=now()',
                           "expires_at=now()+interval '10 minutes', revoked_at=now()"):
                sql('UPDATE sessions SET ' + change)
                assert get('/v1/me', token)[0] == 401, change
            sql('UPDATE sessions SET revoked_at=NULL')
            assert get('/v1/me', token)[0] == 200
            print('PASS unknown, digest replay, device, expired and revoked denied')
            sql('ALTER TABLE sessions RENAME TO unavailable')
            assert get('/v1/me', token)[0] == 401
            sql('ALTER TABLE unavailable RENAME TO sessions')
            print('PASS query failure denied')

        with running(**enabled, PGPASSWORD=secrets.token_hex(24)):
            try:
                login(expected=503)
            except TimeoutError:
                raise AssertionError('login did not fail closed within client deadline') from None
            try:
                status = get('/v1/me', token)[0]
            except TimeoutError:
                status = 'timeout'
            assert status == 401, f'bad credentials: expected 401, got {status}'
            print('PASS failed connection denied')

        with running(PGHOST='127.0.0.1'):
            assert get('/v1/me', token)[0] == 401, 'localhost cert accepted for IP'
            print('PASS TLS name mismatch denied')
        with running(PGSSLROOTCERT='/etc/ssl/certs/ca-certificates.crt'):
            assert get('/v1/me', token)[0] == 401, 'untrusted certificate accepted'
            print('PASS untrusted CA denied')


if __name__ == '__main__':
    if not __debug__:
        raise RuntimeError('Assertions required')
    with socket.socket() as probe:
        probe.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        probe.bind(('127.0.0.1', API_PORT))  # Refuse to contact another API.
    password = secrets.token_hex(24)
    container = docker('run', '-d', '--rm', '--memory=256m', '--cpus=1',
                       '-p', '127.0.0.1::5432', '-e', 'POSTGRES_PASSWORD',
                       '-e', 'POSTGRES_USER=fixture', '-e', 'POSTGRES_DB=identity',
                       'postgres:16', 'bash', '-ec', """
                       openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=localhost \
                         -addext subjectAltName=DNS:localhost -keyout /tmp/pg.key -out /tmp/pg.pem 2>/dev/null
                       chown postgres /tmp/pg.key
                       chmod 600 /tmp/pg.key
                       exec docker-entrypoint.sh postgres -c ssl=on -c ssl_cert_file=/tmp/pg.pem -c ssl_key_file=/tmp/pg.key
                       """, env=dict(os.environ, POSTGRES_PASSWORD=password))
    try:
        check(container)
    finally:
        docker('rm', '-f', container)
