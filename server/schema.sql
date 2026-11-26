-- Applied on every start; every statement must be idempotent.
CREATE TABLE IF NOT EXISTS users (
    id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    username      text NOT NULL UNIQUE,
    password_hash text NOT NULL,
    is_admin      boolean NOT NULL DEFAULT false,
    created_at    timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS sessions (
    token_hash text PRIMARY KEY,
    user_id    uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    created_at timestamptz NOT NULL DEFAULT now(),
    expires_at timestamptz NOT NULL
);

-- A library is a storage mount: a host folder the server may read and write.
CREATE TABLE IF NOT EXISTS libraries (
    id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    name       text NOT NULL UNIQUE,
    path       text NOT NULL,
    photos     boolean NOT NULL DEFAULT true,
    created_at timestamptz NOT NULL DEFAULT now()
);

-- One row per media file. id survives a file move (matched by sha256).
CREATE TABLE IF NOT EXISTS assets (
    id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    library_id  uuid NOT NULL REFERENCES libraries(id) ON DELETE CASCADE,
    rel_path    text NOT NULL,
    kind        text NOT NULL,            -- image | video
    size        bigint NOT NULL,
    mtime       timestamptz NOT NULL,
    sha256      text,
    taken_at    timestamptz,
    width       int,
    height      int,
    duration_ms int,
    thumb_ready boolean NOT NULL DEFAULT false,
    missing     boolean NOT NULL DEFAULT false,
    created_at  timestamptz NOT NULL DEFAULT now(),
    UNIQUE (library_id, rel_path)
);
CREATE INDEX IF NOT EXISTS assets_timeline ON assets (taken_at DESC, id) WHERE NOT missing;
CREATE INDEX IF NOT EXISTS assets_sha ON assets (sha256);
-- Photos "Recently deleted": the file sits at trash_path until restored to rel_path.
ALTER TABLE assets ADD COLUMN IF NOT EXISTS deleted_at timestamptz;
ALTER TABLE assets ADD COLUMN IF NOT EXISTS trash_path text;
-- Where it was taken (EXIF GPS / video ISO 6709 tag). geo_checked lets a rescan backfill older rows.
ALTER TABLE assets ADD COLUMN IF NOT EXISTS lat double precision;
ALTER TABLE assets ADD COLUMN IF NOT EXISTS lon double precision;
ALTER TABLE assets ADD COLUMN IF NOT EXISTS geo_checked boolean NOT NULL DEFAULT false;

-- Nearest town from the offline GeoNames table (empty string = looked up, nothing near).
ALTER TABLE assets ADD COLUMN IF NOT EXISTS place text;
-- Motion photo: byte offset of the MP4 appended to a JPEG (Google/Samsung).
ALTER TABLE assets ADD COLUMN IF NOT EXISTS motion_offset bigint;
-- Live Photo: the short video paired with an image of the same name. The video row is hidden.
ALTER TABLE assets ADD COLUMN IF NOT EXISTS live_id uuid;
ALTER TABLE assets ADD COLUMN IF NOT EXISTS hidden boolean NOT NULL DEFAULT false;
-- Machine learning (optional NEKO_ML_URL service): CLIP image embedding; ml_done once faces are stored too.
ALTER TABLE assets ADD COLUMN IF NOT EXISTS clip real[];
ALTER TABLE assets ADD COLUMN IF NOT EXISTS ml_done boolean NOT NULL DEFAULT false;

CREATE TABLE IF NOT EXISTS people (
    id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    name       text NOT NULL DEFAULT '',
    hidden     boolean NOT NULL DEFAULT false,
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS faces (
    id        uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    asset_id  uuid NOT NULL REFERENCES assets(id) ON DELETE CASCADE,
    person_id uuid REFERENCES people(id) ON DELETE SET NULL,
    box       real[] NOT NULL,        -- x, y, w, h as fractions of the thumbnail
    embedding real[] NOT NULL
);
CREATE INDEX IF NOT EXISTS faces_person ON faces (person_id);
CREATE INDEX IF NOT EXISTS faces_asset ON faces (asset_id);

CREATE TABLE IF NOT EXISTS favorites (
    user_id  uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    asset_id uuid NOT NULL REFERENCES assets(id) ON DELETE CASCADE,
    PRIMARY KEY (user_id, asset_id)
);

CREATE TABLE IF NOT EXISTS albums (
    id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    owner_id   uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    name       text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS album_assets (
    album_id uuid NOT NULL REFERENCES albums(id) ON DELETE CASCADE,
    asset_id uuid NOT NULL REFERENCES assets(id) ON DELETE CASCADE,
    added_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (album_id, asset_id)
);

-- Shared albums: members see the album and can add photos; only the owner manages it.
CREATE TABLE IF NOT EXISTS album_members (
    album_id uuid NOT NULL REFERENCES albums(id) ON DELETE CASCADE,
    user_id  uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    PRIMARY KEY (album_id, user_id)
);

-- Public share links: an album or a fixed set of photos, opened at /s/<token> without signing in.
CREATE TABLE IF NOT EXISTS shares (
    token      text PRIMARY KEY,
    owner_id   uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    album_id   uuid REFERENCES albums(id) ON DELETE CASCADE,
    asset_ids  uuid[],
    title      text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    expires_at timestamptz
);

-- Backup: each phone or PC that backs up is a device. Its settings live here so every client
-- applies the same path rule; backup_items remembers what it already sent, so a reinstall
-- doesn't upload everything again.
CREATE TABLE IF NOT EXISTS backup_devices (
    id         uuid PRIMARY KEY, -- generated by the client
    user_id    uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    name       text NOT NULL,
    platform   text NOT NULL DEFAULT '',
    library_id uuid REFERENCES libraries(id) ON DELETE SET NULL,
    folder     text NOT NULL DEFAULT '', -- '' = default folder
    by_month   bool NOT NULL DEFAULT true,
    rename     bool NOT NULL DEFAULT false,
    created_at timestamptz NOT NULL DEFAULT now(),
    last_seen  timestamptz
);
CREATE TABLE IF NOT EXISTS backup_items (
    device_id   uuid NOT NULL REFERENCES backup_devices(id) ON DELETE CASCADE,
    source      text NOT NULL,
    size        bigint NOT NULL,
    path        text NOT NULL,
    uploaded_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (device_id, source, size)
);

-- PostgreSQL-backed job queue (FOR UPDATE SKIP LOCKED), no Redis.
CREATE TABLE IF NOT EXISTS jobs (
    id         bigserial PRIMARY KEY,
    kind       text NOT NULL,
    payload    jsonb NOT NULL DEFAULT '{}',
    status     text NOT NULL DEFAULT 'queued',  -- queued | running | done | failed
    attempts   int NOT NULL DEFAULT 0,
    error      text,
    run_after  timestamptz NOT NULL DEFAULT now(),
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS jobs_queued ON jobs (run_after, id) WHERE status = 'queued';

CREATE TABLE IF NOT EXISTS workers (
    name      text PRIMARY KEY,
    last_seen timestamptz NOT NULL
);
