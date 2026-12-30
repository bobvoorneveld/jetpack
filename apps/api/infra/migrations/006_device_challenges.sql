BEGIN;
CREATE TABLE public.device_challenges (
    nonce bytea PRIMARY KEY CHECK (octet_length(nonce) = 32),
    user_id uuid NOT NULL,
    device_id uuid NOT NULL,
    fingerprint bytea NOT NULL CHECK (octet_length(fingerprint) = 32),
    audience text NOT NULL,
    expires_at bigint NOT NULL,
    FOREIGN KEY (user_id, device_id) REFERENCES public.devices(user_id, id) ON DELETE CASCADE
);
CREATE INDEX device_challenge_expiry ON public.device_challenges(expires_at);
COMMIT;
