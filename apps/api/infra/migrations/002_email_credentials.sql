BEGIN;
CREATE TABLE public.email_credentials (
    user_id uuid PRIMARY KEY REFERENCES public.users(id) ON DELETE CASCADE,
    email text NOT NULL UNIQUE CHECK (email <> '' AND email = lower(email) AND email !~ '[[:space:]]'),
    password_hash text NOT NULL CHECK (password_hash LIKE '$argon2id$v=19$%')
);
COMMIT;
