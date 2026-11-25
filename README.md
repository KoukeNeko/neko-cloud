# Neko Cloud

A self-hosted NAS app: one server (`nekod`, Go + PostgreSQL) with a Web Admin, and a Windows client (Rust + WinUI 3) that covers Photos, Files and Backup.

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

## Windows client

```powershell
cd windows; cargo run --release
```

Sign in with a nekod address (e.g. `nas.local:8080`).

- **Photos**: a timeline grouped by month, plus albums.
- **Files**: browse, download, upload (drag files onto the window), create folders, move to trash.
- **Backup**: copy a local folder to a library. Files the server already has are skipped, and nothing on the server is overwritten.

## Not done yet

- AI worker and search.
- XMP sidecars.
- Per-library permissions: every user sees every library. Albums are private.
- Automatic rescans: you run Rescan by hand.
- HEIC capture dates.
- The macOS and iOS apps.
- The Windows client stores its session token in plain text in `%APPDATA%\NekoCloud`.
