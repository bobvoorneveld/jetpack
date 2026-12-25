BEGIN;
CREATE TABLE public.users (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid()
);
CREATE TABLE public.devices (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
    UNIQUE (user_id, id)
);
CREATE TABLE public.sessions (
    token_digest bytea PRIMARY KEY CHECK (octet_length(token_digest) = 32),
    user_id uuid NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
    device_id uuid,
    expires_at timestamptz NOT NULL,
    revoked_at timestamptz,
    FOREIGN KEY (user_id, device_id) REFERENCES public.devices(user_id, id) ON DELETE CASCADE
);
COMMIT;
