BEGIN;
-- One immutable, finalized file per owner and Mission. Never transfer an
-- original to a different enrollment or make UUID collisions visible across users.
CREATE TABLE public.missions (
    user_id uuid NOT NULL,
    mission_id uuid NOT NULL,
    device_id uuid NOT NULL,
    format_major smallint NOT NULL CHECK (format_major = 1),
    format_minor smallint NOT NULL CHECK (format_minor = 0),
    start_utc_ms bigint NOT NULL CHECK (start_utc_ms >= 0),
    duration_ms bigint NOT NULL CHECK (duration_ms BETWEEN 0 AND 4294967295),
    fix_count integer NOT NULL CHECK (fix_count BETWEEN 0 AND 250000),
    original bytea NOT NULL CHECK (octet_length(original) BETWEEN 82 AND 8388608),
    PRIMARY KEY (user_id, mission_id),
    FOREIGN KEY (user_id, device_id) REFERENCES public.devices(user_id, id) ON DELETE CASCADE
);
COMMIT;
