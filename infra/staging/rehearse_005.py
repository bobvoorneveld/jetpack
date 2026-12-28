"""Synthetic #28 SQL rehearsal. Run with Python 3 + cryptography, local postgres:16.
Arguments: reviewed runbook and 005 SQL file. No host database or Docker network.
"""
import argparse
from contextlib import contextmanager
from hashlib import sha256
from pathlib import Path
import re
import secrets
import subprocess

from cryptography.hazmat.primitives.ciphers.aead import AESGCM

ROOT = Path(__file__).resolve().parents[2]
OWNER = 'jetpack.rehearsal28=' + secrets.token_hex(12)
APP = 'jetpack_api'
MIG = 'jetpack_migrator'


def require(ok, message):
    if not ok:
        raise RuntimeError(message)


def docker(*args, data=b'', failure=None):
    result = subprocess.run(['docker', '--host=unix:///var/run/docker.sock', *args],
                            input=data, capture_output=True, timeout=60)
    if failure:
        require(result.returncode and failure.encode() in result.stderr,
                'expected rejection: ' + failure)
    elif result.returncode:
        # Avoid dumping SQL, fixture data or secrets on failure.
        code = re.search(rb'(?:ERROR|FATAL):\s+([A-Z0-9]{5}):', result.stderr)
        raise RuntimeError(f'{args[0]} failed: ' + (code[1].decode() if code else 'setup/client'))
    return result.stdout


BOOT = r'''
set -eu
umask 077
cd /var/lib/postgresql/data
read -r password
printf '%s\n' "$password" > pw
initdb -D db -U postgres --auth=scram-sha-256 --pwfile=pw >/dev/null
printf 'hostssl all all 127.0.0.1/32 scram-sha-256\nhostnossl all all 127.0.0.1/32 reject\n' > db/pg_hba.conf
for cert in localhost unrelated; do
  openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=$cert" \
    -addext "subjectAltName=DNS:$cert" -keyout "$cert.key" -out "$cert.crt" 2>/dev/null
done
printf '*:*:*:postgres:%s\n' "$password" > pass
while read -r role secret; do printf '*:*:*:%s:%s\n' "$role" "$secret" >> pass; done
pg_ctl -D db -l server.log -w start -o "-h 127.0.0.1 -k $PWD -c ssl=on -c ssl_cert_file=$PWD/localhost.crt -c ssl_key_file=$PWD/localhost.key -c log_statement=none -c log_min_error_statement=panic"
'''


class Cluster:
    def __init__(self, cid):
        self.cid = cid

    def client(self, *args, role='postgres', db='jetpack', data=b'', failure=None, **options):
        env = dict(PGHOST='localhost', PGHOSTADDR='127.0.0.1', PGPORT='5432',
                   PGDATABASE=db, PGUSER=role, PGSSLMODE='verify-full',
                   PGSSLROOTCERT='localhost.crt', PGPASSFILE='pass')
        env.update(options)
        flags = [x for k, v in env.items() for x in ('-e', k + '=' + v)]
        return docker('exec', '-i', *flags, self.cid, *args, data=data, failure=failure)

    def sql(self, text, role='postgres', **options):
        return self.client('psql', '-XqAt', '-v', 'ON_ERROR_STOP=1', '-v', 'VERBOSITY=verbose',
                           data=text.encode(), role=role, **options).decode().strip()

    def check(self, test, role='postgres'):
        require(self.sql('SELECT ' + test, role) == 't', test)


@contextmanager
def cluster(image, setup):
    cid = docker('run', '--pull=never', '--rm', '-d', '--network=none', '--label', OWNER,
                 '--cpus=0.5', '--memory=256m', '--user=postgres', '--workdir=/var/lib/postgresql/data',
                 '--tmpfs=/var/lib/postgresql/data:rw,mode=1777,size=128m', '--entrypoint=sleep',
                 image, '900').decode().strip()
    try:
        db = Cluster(cid)
        passwords = {r: secrets.token_hex(24) for r in ('postgres', MIG, APP)}
        lines = [passwords['postgres'], *(r + ' ' + passwords[r] for r in (MIG, APP))]
        docker('exec', '-i', cid, 'sh', '-c', BOOT, data=('\n'.join(lines)+'\n').encode())
        db.sql('CREATE DATABASE jetpack;', db='postgres')
        for role in (MIG, APP):
            db.sql(f"CREATE ROLE {role} LOGIN PASSWORD '{passwords[role]}';")
        db.sql(setup)
        db.check("NOT has_schema_privilege('public','USAGE WITH GRANT OPTION')", MIG)
        db.check("has_schema_privilege('public','USAGE')", APP)
        for role in passwords:
            db.check(f"current_user='{role}' AND ssl AND current_setting('server_version_num')::int / 10000 = 16 FROM pg_stat_ssl WHERE pid=pg_backend_pid()", role)
        db.sql('SELECT 1', PGHOST='wrong.invalid', failure='does not match host name')
        db.sql('SELECT 1', PGSSLROOTCERT='unrelated.crt', failure='certificate verify failed')
        db.sql('SELECT 1', PGSSLMODE='disable', failure='no encryption')
        print(db.sql('SHOW server_version'), 'TLS verified, rejected wrong host/CA/plaintext', flush=True)
        yield db
    finally:
        if cid in docker('ps', '-aq', '--no-trunc', '--filter', 'label='+OWNER).decode().split():
            docker('rm', '-f', cid)


SEED = """
INSERT INTO users SELECT gen_random_uuid() FROM generate_series(1,2);
INSERT INTO devices(user_id) SELECT id FROM users;
INSERT INTO email_credentials SELECT id, id::text||'@example.invalid',
  '$argon2id$v=19$synthetic-'||id, false, NULL FROM users;
UPDATE email_credentials SET must_change_password=true, temporary_expires_at=now()+interval '1 day'
  WHERE user_id=(SELECT id FROM users ORDER BY id LIMIT 1);
INSERT INTO passkeys SELECT id::text, id, sha256(uuid_send(id)), 7 FROM users;
INSERT INTO sessions SELECT sha256(uuid_send(id)), id, NULL, now()+interval '1 day', NULL FROM users;
INSERT INTO sessions SELECT sha256(uuid_send(id)), user_id, id, now()+interval '1 day', NULL FROM devices LIMIT 1;
INSERT INTO sessions SELECT sha256(uuid_send(gen_random_uuid())), id, NULL, now()-interval '1 day', NULL FROM users LIMIT 1;
INSERT INTO sessions SELECT sha256(uuid_send(gen_random_uuid())), id, NULL, now()+interval '1 day', now() FROM users LIMIT 1;
"""


def snapshot(db, tables, legacy=False):
    result = {}
    for table in tables:
        cols = 'id,user_id' if legacy and table == 'devices' else '*'
        rows = db.sql(f'SELECT to_jsonb(t) FROM (SELECT {cols} FROM {table}) t ORDER BY 1')
        result[table] = (len(rows.splitlines()), sha256(rows.encode()).hexdigest())
    return result


def restore(source, image, setup, grants, expected, p4=False):
    # Transient authenticated encryption, not a retained backup or age key test.
    key = AESGCM(AESGCM.generate_key(bit_length=256))
    nonce = secrets.token_bytes(12)
    archive = key.encrypt(nonce, source.client('pg_dump', '-Fc', '--no-owner', '--no-acl'), None)
    with cluster(image, setup) as target:
        target.client('pg_restore', '--dbname=jetpack', '--role='+MIG, '--no-owner',
                      '--no-acl', '--exit-on-error', '--single-transaction',
                      data=key.decrypt(nonce, archive, None))
        target.sql(grants, MIG)
        require(snapshot(target, expected) == expected, 'restore mismatch')
        privileges(target, p4)
        require(snapshot(target, expected) == expected, 'probe mutated restore')
        print('restored', '005' if p4 else '004', 'complete-row SHA256',
              sha256(repr(expected).encode()).hexdigest(), 'encrypted bytes', len(archive))
        # Recovery is not a rollback: close all recovered sessions before any reuse.
        target.sql('UPDATE sessions SET revoked_at=now() WHERE revoked_at IS NULL', APP)
        target.check('count(*)=0 FROM sessions WHERE revoked_at IS NULL', APP)


P4 = """
INSERT INTO pairing(id, public_key, name, model, audience, code, secret_digest, expires_at)
 VALUES (uuid_send(gen_random_uuid()), sha256('fixture'), 'Test', 'Lite', 'test.invalid',
 '12345678', sha256('placeholder'), 2000000000);
INSERT INTO pairing_attempts(bucket) VALUES (sha256('bucket'));
UPDATE pairing SET state='approved', code=NULL, approval=uuid_send(gen_random_uuid()),
 nonce=sha256('nonce'), comparison='123456', account=(SELECT user_id FROM passkeys ORDER BY user_id LIMIT 1);
INSERT INTO devices(user_id, public_key, name, model) SELECT account, public_key, name, model FROM pairing;
UPDATE devices SET revoked_at=now() WHERE public_key IS NOT NULL;
INSERT INTO devices(user_id, public_key, name, model) SELECT account, public_key, name, model FROM pairing;
"""


def privileges(db, p4):
    db.check("""NOT (rolsuper OR rolcreaterole OR rolcreatedb OR rolreplication OR rolbypassrls)
      AND NOT EXISTS (SELECT FROM pg_auth_members WHERE member=pg_roles.oid)
      AND NOT has_schema_privilege('public','CREATE')
      AND NOT has_database_privilege('jetpack','CREATE,TEMP')
      AND current_setting('transaction_isolation')='read committed'
      FROM pg_roles WHERE rolname=current_user""", APP)
    db.check("bool_and(tableowner='jetpack_migrator') FROM pg_tables WHERE schemaname='public'")
    db.sql("""BEGIN;
      INSERT INTO sessions(token_digest,user_id,expires_at)
        SELECT sha256('probe'),user_id,now() FROM email_credentials LIMIT 1;
      UPDATE sessions SET revoked_at=now();
      UPDATE email_credentials SET password_hash=password_hash, must_change_password=false, temporary_expires_at=NULL;
      INSERT INTO passkeys SELECT 'probe',user_id,public_key,0 FROM passkeys LIMIT 1;
      UPDATE passkeys SET sign_count=sign_count+1;
      ROLLBACK;""", APP)
    denied = ['CREATE TABLE public.extra(i int)', 'INSERT INTO users DEFAULT VALUES',
              'DELETE FROM email_credentials', 'UPDATE sessions SET user_id=gen_random_uuid()',
              'UPDATE devices SET user_id=gen_random_uuid()', 'DELETE FROM devices']
    if p4:
        denied += ['UPDATE devices SET public_key=NULL', 'UPDATE pairing SET public_key=NULL',
                   'DELETE FROM pairing', 'UPDATE pairing_attempts SET attempted_at=now()',
                   'ALTER TABLE devices DROP COLUMN model', 'TRUNCATE devices CASCADE']
        db.check("""count(*)=2 AND count(*) FILTER(WHERE revoked_at IS NULL)=1
          AND bool_and(fingerprint=sha256(public_key)) FROM devices WHERE public_key IS NOT NULL""", APP)
        db.check('count(*)=1 FROM pairing_attempts', APP)
        db.sql('BEGIN; DELETE FROM pairing_attempts; UPDATE pairing SET failures=1; ROLLBACK;', APP)
        db.sql('UPDATE pairing SET account=(SELECT user_id FROM passkeys ORDER BY user_id DESC LIMIT 1)',
               APP, failure='23514')
        db.sql('INSERT INTO devices(user_id, public_key, name, model) SELECT account, public_key, name, model FROM pairing',
               APP, failure='23505')
    else:
        denied.append('INSERT INTO devices(user_id) VALUES(gen_random_uuid())')
        db.check("to_regclass('public.pairing') IS NULL")
    for statement in denied:
        db.sql('BEGIN; '+statement+'; ROLLBACK;', APP, failure='42501')
    db.sql('''INSERT INTO sessions SELECT sha256('cross'),u.id,d.id,now(),NULL
              FROM users u JOIN devices d ON u.id<>d.user_id LIMIT 1''', MIG, failure='23503')
    print(len(denied), 'app denials 42501; permitted writes, role boundary, cross-owner FK OK')


def run(args):
    guide = args.guide.read_bytes()
    print('runbook', sha256(guide).hexdigest())
    base, pairing = re.findall(r'```sql\n(.*?)```', guide.decode(), re.S)
    setup, grants = base.split('-- Object owner', 1)
    # Schema owner grants USAGE; migrator owns tables, not schema public.
    grants = grants.split('\n', 1)[1]
    usage = 'GRANT USAGE ON SCHEMA public TO jetpack_api;'
    require(usage in setup and usage not in grants, 'schema owner must grant USAGE')
    files = sorted((ROOT/'apps/api/infra/migrations').glob('00[1-4]_*.sql'))
    require(len(files) == 4, 'expected 001-004')
    migrations = [f.read_bytes() for f in files + [args.migration]]
    for file, data in zip(files + [args.migration], migrations):
        digest = sha256(data).hexdigest()
        print(file.name, digest)
        if file in files:
            require(digest in guide.decode(), 'unreviewed baseline')
    image = docker('image', 'inspect', 'postgres:16', '--format', '{{.Id}}').decode().strip()
    print(OWNER, image)
    with cluster(image, setup) as db:
        for data in migrations[:4]:
            db.sql(data.decode(), MIG)
        db.sql(grants, MIG)
        db.sql(SEED, MIG)
        tables = ['users', 'devices', 'email_credentials', 'passkeys', 'sessions']
        before = snapshot(db, tables)
        require([v[0] for v in before.values()] == [2,2,2,2,5], 'seed counts')
        db.check("to_regclass('public.pairing') IS NULL AND to_regclass('public.pairing_attempts') IS NULL")
        privileges(db, False)
        restore(db, image, setup, grants, before)
        if not args.omit_005:
            db.sql(migrations[4].decode(), MIG)
        db.check("to_regclass('public.pairing') IS NOT NULL AND to_regclass('public.pairing_attempts') IS NOT NULL")
        require(snapshot(db, tables, legacy=True) == before, '004 data changed')
        db.check('count(*)=2 AND bool_and(num_nonnulls(public_key,fingerprint,name,model,revoked_at)=0) FROM devices')
        print('004 complete rows preserved (incl. legacy device IDs/owners):', {k:v[0] for k,v in before.items()})
        db.sql(pairing, MIG)
        db.sql(P4, APP)
        after = snapshot(db, tables + ['pairing', 'pairing_attempts'])
        require([v[0] for v in after.values()] == [2,4,2,2,5,1,1], '005 counts')
        privileges(db, True)
        restore(db, image, setup, grants + pairing, after, True)
        require(snapshot(db, after) == after, 'source changed')
        print('005 source unchanged; restored sessions revoked on both targets')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('guide', type=Path)
    parser.add_argument('migration', type=Path)
    parser.add_argument('--omit-005', action='store_true', help='negative control: expect failure')
    try:
        run(parser.parse_args())
    finally:
        require(not docker('ps', '-aq', '--filter', 'label='+OWNER), 'owned containers remain')
        print('owned containers remaining: 0')
