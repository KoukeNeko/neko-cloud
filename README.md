# Neko Cloud

A self-hosted NAS app: one server (`nekod`, Go + PostgreSQL) with a Web Admin, and two Windows apps (Rust + WinUI 3): Neko Cloud for Files and Backup, and Neko 相片 for photos.

- Your files stay where they are, in the same folders. Neko Cloud only indexes them. A moved file keeps its ID, so it stays in its albums.
- PostgreSQL is the only database, and it also holds the job queue (`FOR UPDATE SKIP LOCKED`). No Redis.
- Deleting a file moves it to `.neko-trash/` inside the library. Nothing is erased on the first delete.

```
server/    nekod: REST API, Web Admin (embedded), job workers
windows/   Neko Cloud for Windows (windows-reactor / WinUI 3)
```

## Run with Kiri (or Docker)

[Kiri](https://github.com/libracoder/kiri) is Docker-compatible: it ships a `kiri` Docker context and its own `kiri compose`. On Windows it runs on WSL 2.

1. Put the folders you want to serve under `./media`, or change the `./media:/media` bind mount in `docker-compose.yml`.
2. Set a database password:

   ```powershell
   $env:NEKO_DB_PASSWORD = "something-long"
   ```

3. Build the image and start everything:

   ```powershell
   kiri build -t neko-cloud/nekod ./server
   kiri compose up -d
   ```

   With Docker it is `docker compose up -d --build`. Running `docker --context kiri compose up -d` also works.
4. Open `http://localhost:8080`. The first visit asks you to create the admin account.
5. In **Storage**, add libraries by their path *inside the container*, e.g. `/media/photos`. Keep "索引相片與影片" ticked for libraries that should show up in the timeline.

A separate indexing/thumbnail worker is optional: `docker compose --profile worker up -d`. The Kiri README does not say whether compose profiles, `build:` or healthcheck conditions are supported. That is why step 3 builds the image first; nekod also retries the database for 30 s on its own. It needs the same `/media` and `/data` mounts as nekod.

## Run without containers (Windows dev)

```powershell
scoop install go postgresql ffmpeg
pg_ctl start -D $env:USERPROFILE\scoop\apps\postgresql\current\data
createdb -U postgres neko
cd server; go run .
```

| Variable | Default |
|---|---|
| `NEKO_DATABASE_URL` | `postgres://postgres@localhost:5432/neko` |
| `NEKO_LISTEN` | `:8080` |
| `NEKO_DATA` (thumbnails) | `./data` |
| `NEKO_ROLE` | `all` (`api` or `worker` to split) |
| `NEKO_WORKERS` | half the CPU count |
| `NEKO_FFMPEG` / `NEKO_FFPROBE` | `ffmpeg` / `ffprobe` |

Tests: `$env:NEKO_TEST_DATABASE_URL="postgres://postgres@localhost:5432/neko_test"; go test ./...`

## Windows apps

There are two apps, built from the same crate. Both sign in with a nekod address (e.g. `nas.local:8080`) and share the saved session.

```powershell
cd windows; cargo run --release                  # Neko Cloud (NAS)
cd windows; cargo run --release --bin neko-photos # Neko 相片
```

**Neko Cloud** manages the NAS. Its 開啟相片 item opens `neko-photos.exe` from the same folder.

- **Files**: browse, download, upload (drag files onto the window), create folders, move to trash.
- **Backup**: copy a local folder to a library. Files the server already has are skipped, and nothing on the server is overwritten.

**Neko 相片** is the photo gallery:

- Library: justified rows grouped by day, adjustable tile size, and a year/month rail that jumps to a month. Filter by 全部 / 相片 / 影片.
- Search box in the title bar: matches the file name or folder.
- Favourites, albums, and a **Folders** view per photo library with a breadcrumb.
- **地點** (Places): a map of photos that have a GPS location. Nearby photos merge into one pin; zoom in to split them, drag to pan. Clicking a pin lists its photos by day. Pins are named after the folder most of their photos sit in. The map tiles come from OpenStreetMap (`tile.openstreetmap.org`) and are cached in `%LOCALAPPDATA%\NekoCloud\tiles`, so the Windows PC asks OSM for the areas you look at; the photos and their locations never leave your NAS.
- Viewer: previous/next, play video, favourite, add to an album, delete.
- **最近刪除** (Recently deleted): delete moves the file to `.neko-trash/`. From here you can restore it to its original path or delete it permanently.
- Drag photos onto the window to import them: in a folder view they go to that folder, otherwise to `匯入/` in the first photo library.

Photo API additions: `GET /api/photos/months`, `GET /api/photos/favorites`, `PUT|DELETE /api/photos/{id}/favorite`, `DELETE /api/photos/{id}` (add `?permanent=1` for an already-deleted photo), `POST /api/photos/{id}/restore`, `GET /api/photos/deleted`, `GET /api/photos/places` (every photo with `lat`/`lon`). Locations come from EXIF GPS (JPEG/TIFF) and the ISO 6709 tag in phone videos; a rescan fills them in for photos indexed before this existed. `GET /api/photos` takes `kind`, `fav`, `lib`, `dir` and `q`.

## Not done yet

- AI worker and search: people, places, memories, and content search. Search covers file names and folders only.
- Live Photos, RAW/HDR handling, editing, smart albums, duplicate detection, and shared/family libraries.
- Places: no place names (no reverse geocoding), no HEIC locations, no time filter, and no mouse-wheel zoom (use the + / − buttons).
- Recently deleted is never emptied automatically. Files deleted from the Files page go to `.neko-trash/` but do not appear in Recently deleted.
- XMP sidecars.
- Per-library permissions: every user sees every library. Albums are private.
- Automatic rescans: you run Rescan by hand.
- HEIC capture dates.
- The macOS and iOS apps.
- The Windows client stores its session token in plain text in `%APPDATA%\NekoCloud`.
