BEGIN;
CREATE TABLE public.passkeys (
    credential_id text PRIMARY KEY CHECK (length(credential_id) BETWEEN 1 AND 1366 AND credential_id ~ '^[A-Za-z0-9_-]+$'),
    user_id uuid NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
    public_key bytea NOT NULL CHECK (octet_length(public_key) BETWEEN 1 AND 1024),
    sign_count bigint NOT NULL CHECK (sign_count BETWEEN 0 AND 4294967295)
);
CREATE INDEX passkeys_user_id ON public.passkeys(user_id);
COMMIT;
