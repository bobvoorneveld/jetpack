BEGIN;
-- Existing device rows lack verified keys. Preserve their foreign keys, but never
-- present them as P4 enrollments.
ALTER TABLE public.devices
    ADD COLUMN public_key bytea CHECK (octet_length(public_key) = 32),
    ADD COLUMN fingerprint bytea GENERATED ALWAYS AS (sha256(public_key)) STORED,
    ADD COLUMN name text,
    ADD COLUMN model text,
    ADD COLUMN revoked_at timestamptz,
    ADD CHECK (num_nonnulls(public_key, name, model) IN (0, 3));
CREATE UNIQUE INDEX one_active_binding ON public.devices(fingerprint) WHERE revoked_at IS NULL;
CREATE TABLE public.pairing_attempts (
    bucket bytea NOT NULL CHECK (octet_length(bucket) = 32),
    attempted_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX pairing_window ON public.pairing_attempts(attempted_at);
CREATE TABLE public.pairing (
    id bytea PRIMARY KEY CHECK (octet_length(id) = 16),
    public_key bytea NOT NULL CHECK (octet_length(public_key) = 32),
    fingerprint bytea GENERATED ALWAYS AS (sha256(public_key)) STORED,
    name text NOT NULL, model text NOT NULL, audience text NOT NULL,
    code text UNIQUE CHECK (code ~ '^[0-9]{8}$'),
    secret_digest bytea CHECK (octet_length(secret_digest) = 32),
    expires_at bigint NOT NULL,
    state text NOT NULL DEFAULT 'pending' CHECK (state IN
        ('pending','approved','confirmed','expired','cancelled','enrolled','conflict')),
    account uuid REFERENCES public.users(id) ON DELETE CASCADE,
    approval bytea UNIQUE CHECK (octet_length(approval) = 16),
    nonce bytea CHECK (octet_length(nonce) = 32),
    comparison text CHECK (comparison ~ '^[0-9]{6}$'),
    failures integer NOT NULL DEFAULT 0 CHECK (failures BETWEEN 0 AND 5),
    accepted bytea CHECK (octet_length(accepted) = 64),
    CHECK ((state = 'pending') = (code IS NOT NULL)),
    CHECK ((state IN ('pending','approved','confirmed')) = (secret_digest IS NOT NULL)),
    CHECK ((state = 'confirmed') = (accepted IS NOT NULL)),
    CHECK (state NOT IN ('approved','confirmed','enrolled') OR account IS NOT NULL),
    CHECK (state <> 'pending' OR account IS NULL),
    CHECK (num_nonnulls(approval,nonce,comparison) = CASE WHEN state IN ('approved','confirmed') THEN 3 ELSE 0 END)
);
CREATE INDEX live_pairing ON public.pairing(expires_at) WHERE secret_digest IS NOT NULL;
-- The application must be able to set this binding once, never transfer it.
CREATE FUNCTION public.pin_pairing_approval() RETURNS trigger LANGUAGE plpgsql
SET search_path = pg_catalog AS $$
BEGIN
    IF (OLD.account IS NOT NULL AND NEW.account IS DISTINCT FROM OLD.account)
       OR (OLD.approval IS NOT NULL AND NEW.approval IS NOT NULL AND
           (OLD.approval, OLD.nonce, OLD.comparison) IS DISTINCT FROM
           (NEW.approval, NEW.nonce, NEW.comparison)) THEN
        RAISE EXCEPTION 'immutable pairing approval' USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END $$;
CREATE TRIGGER pin_approval BEFORE UPDATE ON public.pairing
    FOR EACH ROW EXECUTE FUNCTION public.pin_pairing_approval();
COMMIT;
