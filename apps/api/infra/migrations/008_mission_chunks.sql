BEGIN;
CREATE TABLE public.mission_chunks (
    user_id uuid NOT NULL,
    device_id uuid NOT NULL,
    mission_id uuid NOT NULL,
    byte_offset integer NOT NULL CHECK (byte_offset >= 0),
    ordinal integer NOT NULL CHECK (ordinal BETWEEN 0 AND 8191),
    payload bytea NOT NULL CHECK (octet_length(payload) BETWEEN 1 AND 65536),
    CHECK (byte_offset + octet_length(payload) <= 8388608),
    PRIMARY KEY (user_id, device_id, mission_id, byte_offset),
    FOREIGN KEY (user_id, device_id) REFERENCES public.devices(user_id, id) ON DELETE CASCADE
);
CREATE INDEX open_mission_uploads ON public.mission_chunks(user_id, device_id) WHERE byte_offset = 0;
COMMIT;
