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
ALTER TABLE libraries ADD COLUMN IF NOT EXISTS photo_folder text NOT NULL DEFAULT '';
-- Files on disk the photo and music scans track, as of the last file-index pass; NULL until counted.
ALTER TABLE libraries ADD COLUMN IF NOT EXISTS photo_files int;
ALTER TABLE libraries ADD COLUMN IF NOT EXISTS music_files int;

-- Photo scope follows the existing library and asset IDs, including when files are moved or restored.
CREATE OR REPLACE FUNCTION guard_photo_folder() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE in_scope boolean;
BEGIN
    IF NEW.missing OR NEW.deleted_at IS NOT NULL THEN RETURN NEW; END IF;
    SELECT photos AND (photo_folder = '' OR starts_with(NEW.rel_path, photo_folder || '/'))
      INTO in_scope FROM libraries WHERE id = NEW.library_id;
    IF in_scope = false THEN
        IF TG_OP = 'INSERT' THEN RETURN NULL; END IF;
        NEW.missing := true;
    END IF;
    RETURN NEW;
END
$$;
CREATE INDEX IF NOT EXISTS assets_timeline ON assets (taken_at DESC, id) WHERE NOT missing;
CREATE INDEX IF NOT EXISTS assets_sha ON assets (sha256);
-- Photos "Recently deleted": the file sits at trash_path until restored to rel_path.
ALTER TABLE assets ADD COLUMN IF NOT EXISTS deleted_at timestamptz;
ALTER TABLE assets ADD COLUMN IF NOT EXISTS trash_path text;
CREATE OR REPLACE TRIGGER guard_photo_folder
BEFORE INSERT OR UPDATE OF rel_path, library_id, missing, deleted_at ON assets
FOR EACH ROW EXECUTE FUNCTION guard_photo_folder();
-- Trashed and current photos may have the same original path, but keep separate IDs.
CREATE UNIQUE INDEX IF NOT EXISTS assets_current_path ON assets (library_id, rel_path) WHERE deleted_at IS NULL;
ALTER TABLE assets DROP CONSTRAINT IF EXISTS assets_library_id_rel_path_key;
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
-- Who put each photo into an album (a shared album shows 「mom 加入的 38」).
ALTER TABLE album_assets ADD COLUMN IF NOT EXISTS added_by uuid REFERENCES users(id) ON DELETE SET NULL;

-- Photo pairs a user marked 「不是重複」 in Duplicates (a < b), so they never group again.
CREATE TABLE IF NOT EXISTS duplicate_dismissals (
    user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    a       uuid NOT NULL REFERENCES assets(id) ON DELETE CASCADE,
    b       uuid NOT NULL REFERENCES assets(id) ON DELETE CASCADE,
    PRIMARY KEY (user_id, a, b)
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

-- Library access. A library belongs to its owner; NULL (every library made before owners
-- existed) means admins only. Members get view or edit access. Admins see everything.
ALTER TABLE libraries ADD COLUMN IF NOT EXISTS owner_id uuid REFERENCES users(id) ON DELETE SET NULL;
-- The libraries a user listens to as music; NULL is every library they can see. Shared by all their devices.
ALTER TABLE users ADD COLUMN IF NOT EXISTS music_libs uuid[];
CREATE TABLE IF NOT EXISTS library_members (
    library_id uuid NOT NULL REFERENCES libraries(id) ON DELETE CASCADE,
    user_id    uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    can_edit   boolean NOT NULL DEFAULT false,
    PRIMARY KEY (library_id, user_id)
);
-- lib_role is the one access rule: 'owner', 'edit', 'view', or NULL for no access.
CREATE OR REPLACE FUNCTION lib_role(lib uuid, uid uuid) RETURNS text LANGUAGE sql STABLE AS $$
    SELECT CASE
        WHEN (SELECT is_admin FROM users WHERE id = uid) OR (SELECT owner_id FROM libraries WHERE id = lib) = uid THEN 'owner'
        ELSE (SELECT CASE WHEN can_edit THEN 'edit' ELSE 'view' END FROM library_members WHERE library_id = lib AND user_id = uid)
    END
$$;

-- File share links point at a file or folder inside a library instead of photos.
ALTER TABLE shares ADD COLUMN IF NOT EXISTS library_id uuid REFERENCES libraries(id) ON DELETE CASCADE;
ALTER TABLE shares ADD COLUMN IF NOT EXISTS rel_path text;

-- Files trash: where each item in a library's .neko-trash came from, so it can go back there.
CREATE TABLE IF NOT EXISTS trash_files (
    library_id uuid NOT NULL REFERENCES libraries(id) ON DELETE CASCADE,
    trash_path text NOT NULL,
    orig_path  text NOT NULL,
    deleted_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (library_id, trash_path)
);

-- Starred files and folders, per user. Paths follow moves made through the API.
CREATE TABLE IF NOT EXISTS starred_files (
    user_id    uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    library_id uuid NOT NULL REFERENCES libraries(id) ON DELETE CASCADE,
    rel_path   text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (user_id, library_id, rel_path)
);

-- Every file and folder of every library (Neko's own .neko* folders excluded), for search and
-- "recent". Kept current by writes through the API and rebuilt periodically (index.go).
CREATE EXTENSION IF NOT EXISTS pg_trgm;
CREATE TABLE IF NOT EXISTS file_index (
    library_id uuid NOT NULL REFERENCES libraries(id) ON DELETE CASCADE,
    rel_path   text COLLATE "C" NOT NULL, -- byte order, so a folder's subtree is one key range
    name       text NOT NULL,
    dir        boolean NOT NULL,
    size       bigint NOT NULL,
    mtime      timestamptz NOT NULL,
    PRIMARY KEY (library_id, rel_path)
);
CREATE INDEX IF NOT EXISTS file_index_name ON file_index USING gin (lower(name) gin_trgm_ops);
CREATE INDEX IF NOT EXISTS file_index_recent ON file_index (mtime DESC) WHERE NOT dir;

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
ALTER TABLE backup_items ADD COLUMN IF NOT EXISTS library_id uuid REFERENCES libraries(id) ON DELETE CASCADE;
ALTER TABLE backup_items ADD COLUMN IF NOT EXISTS sha256 text;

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
ALTER TABLE jobs ADD COLUMN IF NOT EXISTS lease_id uuid;
CREATE INDEX IF NOT EXISTS jobs_running ON jobs (updated_at) WHERE status = 'running';

CREATE TABLE IF NOT EXISTS workers (
    name      text PRIMARY KEY,
    last_seen timestamptz NOT NULL
);
ALTER TABLE workers ADD COLUMN IF NOT EXISTS role text NOT NULL DEFAULT '';
ALTER TABLE workers ADD COLUMN IF NOT EXISTS version text NOT NULL DEFAULT '';

-- Persistent server identity and remote-access settings.
CREATE TABLE IF NOT EXISTS server_meta (
    key   text PRIMARY KEY,
    value text NOT NULL
);

-- Device session tracking for single-device revocation and 30-day idle expiry.
ALTER TABLE sessions ADD COLUMN IF NOT EXISTS id uuid NOT NULL DEFAULT gen_random_uuid();
CREATE UNIQUE INDEX IF NOT EXISTS sessions_id_idx ON sessions (id);
ALTER TABLE sessions ADD COLUMN IF NOT EXISTS device_name text NOT NULL DEFAULT '';
ALTER TABLE sessions ADD COLUMN IF NOT EXISTS platform text NOT NULL DEFAULT '';
ALTER TABLE sessions ADD COLUMN IF NOT EXISTS last_ip text NOT NULL DEFAULT '';
ALTER TABLE sessions ADD COLUMN IF NOT EXISTS via text NOT NULL DEFAULT 'lan';
ALTER TABLE sessions ADD COLUMN IF NOT EXISTS last_seen_at timestamptz NOT NULL DEFAULT now();

-- Short-lived single-use QR pairing codes (stored only as SHA-256 hashes).
CREATE TABLE IF NOT EXISTS pairing_codes (
    id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    code_hash        text NOT NULL UNIQUE,
    poll_hash        text,
    user_id          uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    created_by       uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    require_approval boolean NOT NULL DEFAULT true,
    status           text NOT NULL DEFAULT 'open', -- open | pending | approved | rejected
    verify_code      text NOT NULL DEFAULT '',
    device_name      text NOT NULL DEFAULT '',
    platform         text NOT NULL DEFAULT '',
    claim_ip         text NOT NULL DEFAULT '',
    claim_via        text NOT NULL DEFAULT 'lan',
    issued_token     text,
    created_at       timestamptz NOT NULL DEFAULT now(),
    expires_at       timestamptz NOT NULL
);
CREATE INDEX IF NOT EXISTS pairing_codes_expires ON pairing_codes (expires_at);

-- ---- Files: activity, owners, per-item sharing, link options ----
-- Who did what to which item (open, upload, modify, mkdir, copy, move, rename, delete, restore,
-- link, share). Paths follow moves made through the API, like stars.
CREATE TABLE IF NOT EXISTS file_activity (
    id         bigserial PRIMARY KEY,
    user_id    uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    library_id uuid NOT NULL REFERENCES libraries(id) ON DELETE CASCADE,
    rel_path   text NOT NULL,
    dir        boolean NOT NULL DEFAULT false,
    action     text NOT NULL,
    detail     text NOT NULL DEFAULT '',
    at         timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS file_activity_at ON file_activity (at DESC);
CREATE INDEX IF NOT EXISTS file_activity_item ON file_activity (library_id, rel_path);
-- Who created each file or folder through Neko; anything else belongs to the library's owner.
CREATE TABLE IF NOT EXISTS file_owners (
    library_id uuid NOT NULL REFERENCES libraries(id) ON DELETE CASCADE,
    rel_path   text NOT NULL,
    user_id    uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    created_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (library_id, rel_path)
);
-- One file or folder shared read-only with another user, without access to the rest of the library.
CREATE TABLE IF NOT EXISTS item_shares (
    library_id uuid NOT NULL REFERENCES libraries(id) ON DELETE CASCADE,
    rel_path   text NOT NULL,
    user_id    uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    shared_by  uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    created_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (library_id, rel_path, user_id)
);
CREATE INDEX IF NOT EXISTS item_shares_user ON item_shares (user_id);
ALTER TABLE library_members ADD COLUMN IF NOT EXISTS created_at timestamptz NOT NULL DEFAULT now();
ALTER TABLE album_members ADD COLUMN IF NOT EXISTS created_at timestamptz NOT NULL DEFAULT now();
-- Public links: optional password (bcrypt, never returned), preview-only mode and a view counter.
ALTER TABLE shares ADD COLUMN IF NOT EXISTS password_hash text;
ALTER TABLE shares ADD COLUMN IF NOT EXISTS allow_download boolean NOT NULL DEFAULT true;
ALTER TABLE shares ADD COLUMN IF NOT EXISTS views int NOT NULL DEFAULT 0;

-- Music (music.go): one row per audio file; albums and artists are groups of these (album_id,
-- artist_id hash the album artist + album names). ready once its tags have been read.
CREATE TABLE IF NOT EXISTS tracks (
    id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    library_id   uuid NOT NULL REFERENCES libraries(id) ON DELETE CASCADE,
    rel_path     text NOT NULL,
    size         bigint NOT NULL,
    mtime        timestamptz NOT NULL,
    ready        boolean NOT NULL DEFAULT false,
    missing      boolean NOT NULL DEFAULT false,
    title        text NOT NULL DEFAULT '',
    artist       text NOT NULL DEFAULT '',
    album_artist text NOT NULL DEFAULT '',
    album        text NOT NULL DEFAULT '',
    album_id     text NOT NULL DEFAULT '',
    artist_id    text NOT NULL DEFAULT '',
    track_no     int NOT NULL DEFAULT 0,
    disc_no      int NOT NULL DEFAULT 0,
    year         int NOT NULL DEFAULT 0,
    genre        text NOT NULL DEFAULT '',
    duration_ms  int NOT NULL DEFAULT 0,
    codec        text NOT NULL DEFAULT '',
    sample_rate  int NOT NULL DEFAULT 0,
    bit_depth    int NOT NULL DEFAULT 0,
    bitrate      int NOT NULL DEFAULT 0,
    lyrics       text NOT NULL DEFAULT '',
    has_cover    boolean NOT NULL DEFAULT false,
    created_at   timestamptz NOT NULL DEFAULT now(),
    UNIQUE (library_id, rel_path)
);
-- NULL until index_track reads the tags; '' when they give no full date.
ALTER TABLE tracks ADD COLUMN IF NOT EXISTS released text;
-- Lyrics found online (lyrics.go), so each song asks the providers once. source '' with no lines
-- remembers that nothing matched, until fetched_at is old enough to try again.
CREATE TABLE IF NOT EXISTS track_lyrics (
    track_id   uuid PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE,
    source     text NOT NULL,
    body       jsonb NOT NULL,
    fetched_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS tracks_album ON tracks (album_id);
CREATE INDEX IF NOT EXISTS tracks_artist ON tracks (artist_id);
CREATE TABLE IF NOT EXISTS track_favorites (
    user_id    uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    track_id   uuid NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
    created_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (user_id, track_id)
);
-- One row per listen (counted by the client once a track has played a while), for 最近播放 and 最常播放.
CREATE TABLE IF NOT EXISTS track_plays (
    user_id   uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    track_id  uuid NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
    played_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS track_plays_user_time ON track_plays (user_id, played_at DESC);
CREATE INDEX IF NOT EXISTS track_plays_user_track ON track_plays (user_id, track_id);
CREATE TABLE IF NOT EXISTS playlists (
    id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    owner_id   uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    name       text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now()
);
-- Items, not tracks: the same song may appear twice; pos orders them.
CREATE TABLE IF NOT EXISTS playlist_items (
    id          bigserial PRIMARY KEY,
    playlist_id uuid NOT NULL REFERENCES playlists(id) ON DELETE CASCADE,
    track_id    uuid NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
    pos         int NOT NULL,
    added_at    timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS playlist_items_order ON playlist_items (playlist_id, pos);
