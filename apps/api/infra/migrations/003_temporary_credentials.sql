BEGIN;
ALTER TABLE public.email_credentials
    ADD COLUMN must_change_password boolean NOT NULL DEFAULT false,
    ADD COLUMN temporary_expires_at timestamptz,
    ADD CONSTRAINT temporary_password_expiry CHECK (
        must_change_password = (temporary_expires_at IS NOT NULL)
        AND (temporary_expires_at IS NULL OR isfinite(temporary_expires_at))
    );
COMMIT;
