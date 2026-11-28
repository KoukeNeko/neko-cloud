# Neko Cloud

[![CI](https://github.com/KoukeNeko/neko-cloud/actions/workflows/ci.yml/badge.svg)](https://github.com/KoukeNeko/neko-cloud/actions/workflows/ci.yml)

A self-hosted NAS app: one server (`nekod`, Go + PostgreSQL) with a Web Admin, and two Windows apps (Rust + WinUI 3): Neko Cloud for Files and Backup, and Neko 相片 for photos.

- Your files stay where they are, in the same folders. Neko Cloud only indexes them. A moved file keeps its ID, so it stays in its albums.
- PostgreSQL is the only database, and it also holds the job queue (`FOR UPDATE SKIP LOCKED`). No Redis.
- Deleting a file moves it to `.neko-trash/` inside the library. Nothing is erased on the first delete.

```
shared/    Single source of truth: API contract, rules, golden fixtures, Web core & codegen
server/    nekod: REST API, Web Admin (embedded), job workers
windows/   Neko Cloud for Windows (windows-reactor / WinUI 3)
android/   Neko Cloud for Android (Kotlin / Jetpack Compose)
apple/     Neko Cloud for iOS, iPadOS and macOS (SwiftUI)
design/    UI mockups (open design/android/index.html?state=light|dark)
```

## Install (Docker)

Images for `linux/amd64` and `linux/arm64` are published to `ghcr.io/koukeneko/neko-cloud` on every push to `master` (`latest`) and for each `v*` tag. You need Docker with Compose v2 (Synology Container Manager, QNAP Container Station, Unraid and plain Linux all work).

```sh
curl -fsSLO https://raw.githubusercontent.com/KoukeNeko/neko-cloud/master/docker-compose.yml
curl -fsSL https://raw.githubusercontent.com/KoukeNeko/neko-cloud/master/.env.example -o .env
# edit .env: NEKO_DB_PASSWORD, and NEKO_MEDIA = the folder that holds your photos and files
docker compose up -d
```

Open `http://<this machine>:8080`. The first visit walks you through setup:

1. **Create the admin account.** From outside your LAN this also asks for a setup code, printed in `docker compose logs nekod`.
2. **Choose folders.** The page browses the folders under `/media` (your `NEKO_MEDIA`) like a file manager: open folders, tick as many as you like from anywhere. Files stay where they are.
3. **Connect devices.** Pair a phone by QR code, or copy the address for the desktop apps.

You can reopen setup any time from 管理 → 總覽 while there is no storage yet, or at `#/welcome`.

**Folders on more than one disk.** The container only sees what is mounted. Point `NEKO_MEDIA` at a folder that holds everything (Synology `/volume1`, QNAP `/share`, Unraid `/mnt/user`), or mount the others under `/media` with an override file, which Compose picks up on its own:

```sh
curl -fsSL https://raw.githubusercontent.com/KoukeNeko/neko-cloud/master/docker-compose.override.example.yml -o docker-compose.override.yml
# edit the left side of each line, e.g. /mnt/disk2/photos:/media/disk2-photos
docker compose up -d
```

They then appear under `/media` in setup, ready to tick.

| Volume | Holds | Back it up? |
|---|---|---|
| `${NEKO_MEDIA}` → `/media` | Your own folders. Neko Cloud reads them and writes uploads, backups and `.neko-trash/` into them. | Yes, it's your data |
| `pgdata` | PostgreSQL: accounts, albums, shares, people, the file index | Yes (`docker compose exec db pg_dump -U neko neko`) |
| `nekodata` → `/data` | Thumbnails and the place-name table | No, they are rebuilt |
| `mlmodels` | ML models (only with the `ml` profile) | No |

To upgrade: `docker compose pull && docker compose up -d`. To pin a version, set `NEKO_VERSION=0.2.0` in `.env`.

Compose listens on `NEKO_BIND` (`.env.example` uses `0.0.0.0:8080` so phones on your LAN can reach it). Optional profiles: `worker` (a second indexing box; it needs the same `/media` and `/data` mounts), `ml` (content search and people; set `NEKO_ML_URL=http://ml:3003`), and `tailscale` / `caddy` for remote access (set `NEKO_TRUST_PROXY=1`; see [docs/remote-access.md](docs/remote-access.md)).

To build from this checkout instead of pulling, run `docker compose up -d --build`. [Kiri](https://github.com/libracoder/kiri) works too: `kiri build -t ghcr.io/koukeneko/neko-cloud ./server && kiri compose up -d`.

## CI

[`.github/workflows/ci.yml`](.github/workflows/ci.yml) runs on every push and pull request:

- **Server**: `go vet` and `go test` against PostgreSQL 17, with ffmpeg.
- **Web and shared**: the generated platform code matches `shared/contract.json`, the conformance tests pass, and every web script parses.
- **Android**: unit tests and a debug APK (uploaded as an artifact).
- **Apple**: iOS Simulator and macOS builds, unsigned.
- **Windows**: `cargo test` and a release build (uploaded as an artifact).
- **Container images**: built for amd64 and arm64 and pushed to GHCR; pull requests only build.
- **Docker install end to end**: a fresh `docker compose up` from `.env.example` with real photos in `/media`. A browser (Playwright) creates the admin, picks folders from several places and typed paths, and finishes setup. The job then checks the photos are indexed, the container reports healthy, and the data survives `down`/`up`. Screenshots are uploaded as an artifact.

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
| `NEKO_ML_URL` | empty (no content search or people) |
| `NEKO_GEONAMES` | the GeoNames `cities15000.zip` URL |
| `NEKO_TRUST_PROXY` | `0`. Set to `1` to trust forwarding headers from configured proxy peers |
| `NEKO_TRUSTED_PROXIES` | `127.0.0.1/32,::1/128`. Use a comma-separated list of your proxies' IPs or CIDRs |
| `NEKO_MEDIA_ROOT` | `/media`. Where the setup page's folder picker starts (your home folder if it doesn't exist) |

### Place names

nekod names photo locations offline. On first start it downloads the GeoNames cities table (about 3 MB) into `NEKO_DATA/geonames` and gives each photo with GPS the nearest city within 40 km, in Traditional Chinese where GeoNames has a name. Photos are only looked up locally; no location leaves the NAS. If the download fails it retries an hour later. To run without internet, put `cities15000.txt` in that folder yourself.

### ML service (content search and people)

`ml/` is a small Python service. nekod sends it 512 px thumbnails and search text; it never reads the NAS. It uses CLIP (`clip-ViT-B-32` with its multilingual text model, so Chinese queries work) and OpenCV YuNet + SFace for faces. Everything runs on the CPU. The first start downloads about 1 GB of models.

```powershell
cd ml; uv venv; uv pip install -r requirements.txt
$env:NEKO_ML_LISTEN="127.0.0.1:3003"; .venv\Scripts\python.exe server.py
# then start nekod with $env:NEKO_ML_URL="http://127.0.0.1:3003"
```

With compose: `NEKO_ML_URL=http://ml:3003 docker compose --profile ml up -d`. Photos indexed before the ML service existed are queued on the next start.

Tests: `$env:NEKO_TEST_DATABASE_URL="postgres://postgres@localhost:5432/neko_test"; go test ./...`

## Windows apps

There are two apps, built from the same crate. Both sign in with a nekod address (e.g. `nas.local:8080`) and share the saved session.

```powershell
cd windows; cargo run --release                  # Neko Cloud (NAS)
cd windows; cargo run --release --bin neko-photos # Neko 相片
```

**Neko Cloud** manages the NAS. Its 開啟相片 item opens `neko-photos.exe` from the same folder.

- **Files**: browse, download, upload (drag files onto the window), create folders, move to trash.
- **Backup**: copy a local folder to a library under this PC's name, following the backup rules below. Files the server already has are skipped, and nothing on the server is overwritten.
- **在檔案總管開啟** (Open in File Explorer): opens the current folder in the Neko Cloud drive (below).

**Neko Cloud in File Explorer** works like Google Drive: after you sign in, **Neko Cloud** appears in Explorer's navigation pane at `%USERPROFILE%\Neko Cloud`, with one folder per library. It is run by `neko-drive.exe`, a background process with no window. The app starts it after sign-in, and it also starts when you sign in to Windows (`HKCU\...\Run\NekoDrive`).

- Folders are listed from the NAS the first time you open them. Files are placeholders (the cloud icon in the Status column) and download when something opens them. Use Explorer's **Free up space** to make a file cloud-only again.
- New files and folders, edits, renames and moves are sent to the NAS after the file has been unchanged for 2 seconds. Deleting a file, or moving it to the Recycle Bin, moves it to the library's `.neko-trash/`.
- Changes made on the NAS show up within 30 seconds in folders you have opened. Only items that are in sync are updated or removed, so edits that haven't been uploaded yet are never overwritten.
- Signing out of Neko Cloud disconnects the drive and removes it from Explorer. The folder and any downloaded files stay on disk.
- Log: `%LOCALAPPDATA%\NekoCloud\drive.log`. To remove the drive by hand, run `neko-drive.exe --unregister`.

**Neko 相片** is the photo gallery:

- Library: justified rows grouped by day, adjustable tile size, and a year/month rail that jumps to a month. Filter by 全部 / 相片 / 影片.
- Search box in the title bar: matches the file name or folder.
- Favourites, albums, and a **Folders** view per photo library with a breadcrumb.
- **地點** (Places): a map of photos that have a GPS location. Nearby photos merge into one pin; zoom in to split them, drag to pan. Clicking a pin lists its photos by day. Pins are named after the folder most of their photos sit in. The map tiles come from OpenStreetMap (`tile.openstreetmap.org`) and are cached in `%LOCALAPPDATA%\NekoCloud\tiles`, so the Windows PC asks OSM for the areas you look at; the photos and their locations never leave your NAS.
- Viewer: previous/next, play video, favourite, add to an album, delete.
- **最近刪除** (Recently deleted): delete moves the file to `.neko-trash/`. From here you can restore it to its original path or delete it permanently.
- Drag photos onto the window to import them: in a folder view they go to that folder, otherwise to `匯入/` in the first photo library.

Photo API additions: `GET /api/photos/months`, `GET /api/photos/favorites`, `PUT|DELETE /api/photos/{id}/favorite`, `DELETE /api/photos/{id}` (add `?permanent=1` for an already-deleted photo), `POST /api/photos/{id}/restore`, `GET /api/photos/deleted`, `GET /api/photos/places` (every photo with `lat`/`lon`). Locations come from EXIF GPS (JPEG/TIFF) and the ISO 6709 tag in phone videos; a rescan fills them in for photos indexed before this existed. `GET /api/photos` takes `kind`, `fav`, `lib`, `dir`, `q`, `person` and `place`.

More photo API:

- `GET /api/photos/search?q=` matches file names, folders, place names and named people, then adds CLIP content matches when the ML service is on (`smart: true`).
- `GET /api/photos/memories`: "N 年前的今天" (within ±3 days) and trips (runs of days whose photos were mostly taken at one place other than the usual one).
- `GET /api/photos/duplicates`: groups of files with the same SHA-256.
- `GET /api/photos/{id}/motion`: the video part of a Google/Samsung motion photo (embedded MP4), or the paired video of an iPhone Live Photo (same file name, video ≤ 4 s, hidden from the timeline). Assets with one have `motion: true`.
- `GET /api/people`, `PUT /api/people/{id}` (`name`, `hidden`), `POST /api/people/{id}/merge` (`into`), `GET /api/people/{id}/face`.
- Shared albums: `PUT /api/albums/{id}` renames; `POST /api/albums/{id}/members` (`username`) and `DELETE /api/albums/{id}/members/{user}`. Members can view and add photos; only the owner removes photos, renames, deletes or manages members. A member deleting the album leaves it. `GET /api/users` lists usernames for the picker.
- Share links: `POST /api/shares` with `album` or `ids` and optional `days` returns `{token, path}`; `GET /api/shares`, `DELETE /api/shares/{token}`. Anyone with `/s/{token}` can view and download those photos without signing in. The page never shows NAS paths and sends no referrer.

RAW files (`.dng .arw .cr2 .cr3 .nef .raf`) get thumbnails from their largest embedded JPEG preview. HEIC and CR3 files have their EXIF date and GPS read from the EXIF block inside the container.

## Android app

Needs JDK 17+ and the Android SDK with platform 37.2 (`sdkmanager "platforms;android-37.2"`). Put `sdk.dir=...` in `android/local.properties`.

```powershell
cd android; .\gradlew.bat assembleDebug   # app\build\outputs\apk\debug\app-debug.apk
```

Sign in with the nekod address. On the emulator, run `adb reverse tcp:8080 tcp:8080` and use `127.0.0.1:8080`.

- **相片**: the timeline grouped by day, with paging and an offline cache of the first page. Filter by 全部 / 相片 / 影片 / 我的最愛, plus search over file names and folders. Long-press to select (or select a whole day), then share, add to an album or delete.
- **Viewer**: zooms out of its tile, with the place and time as the title and a filmstrip; swipe between photos, pinch and double-tap to zoom, play video (Media3), favourite, share, add to an album, an info sheet with a map, and delete. Recently deleted adds restore and permanent delete.
- **相簿**: albums (create, add, remove, delete), favourites, videos, 地點 (an OSM map with clustered pins), recently deleted, and a folder view for each photo library.
- **檔案**: browse libraries, open files in another app, keep a copy on the phone, share, rename, move, delete, upload files or media, take a photo, and create folders.
- **備份**: automatic backup of chosen phone folders (default: Camera), placed by the backup rules below (**備份位置** in backup settings). It runs about 5 s after a new photo appears and every 15 minutes, over Wi-Fi only by default. Videos wait for charging. Originals keep their GPS (`ACCESS_MEDIA_LOCATION`) and are dated by when they were taken. Files the NAS already has count as backed up. **騰出空間** verifies that the NAS still contains the same original bytes before offering to delete them in Android's confirmation dialog.
- Light and dark theme, drawn edge-to-edge, with frosted-glass bars over scrolling content (Haze).
- Timeline extras: pinch to change the grid from 2 to 7 columns, a fast-scroll rail with month labels on the right edge, place names in day headers, and a memories row at the top that plays as a story (tap to skip, hold to pause).
- **Search**: with no text it shows people, places and content suggestions; typed text uses smart search.
- **人物** (people): rename, merge, hide, and open a person's photos. **重複項目** (duplicates): keep one per group and move the rest to Recently deleted.
- **Sharing**: create a share link from a selection or an album (forever, 7 or 30 days), and manage links under 分享連結. Album owners invite other NAS users from the album's member row.
- **編輯** (edit) in the viewer: crop with aspect ratios, rotate, flip, light/contrast/saturation/warmth, and filters. Saving uploads a copy next to the original (`<name>-edited.jpg`) with the original's date and GPS. The original is never changed.
- Motion and Live Photos play from the **動態** button in the viewer.

## Apple app (iOS, iPadOS, macOS)

One multiplatform SwiftUI target with native controls (tab bar, navigation bars, lists). Needs Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen); `project.yml` is the source of the Xcode project.

```sh
cd apple && xcodegen generate && open NekoCloud.xcodeproj
```

Sign in with the nekod address. On a phone, use the Mac's or NAS's LAN address (e.g. `192.168.1.10:8080`); iOS asks for local network access the first time.

- **相片**: laid out as in Apple Photos: 年 / 月 / 全部, with the newest photos at the bottom; tapping a year or month card opens 全部 at that month. Pinch to step between 3, 5 and 7 columns, long-press a photo for a menu, filter (全部 / 相片 / 影片 / 我的最愛), and search with people and places.
- **選取**: share files, make a share link (永久 / 7 天 / 30 天), add to an album, delete, or remove from an album.
- **Viewer**: zooms out of its tile, with the place and time as the title and a filmstrip; swipe between photos, pinch, double-tap and drag to zoom, play videos and motion photos, favourite, add to an album, share, delete, and an info sheet with a map. Recently deleted adds restore and permanent delete.
- **相簿**: the latest albums, 我的最愛, 影片, 人物, 地點 (a map with a dot per spot), recently deleted, share links, duplicates, album shelves and photo folders. People can be renamed, merged and hidden.
- **檔案**: storage with disk usage, search by file name, browse, Quick Look preview, share, upload, new folder, rename and delete.
- **備份**: back up the photo library by the backup rules below, when the app opens and as a background task.
- Photos the NAS cannot make a thumbnail for (HEIC without HEIF support in ffmpeg) are shown from the original.
- The session token is kept in the Keychain.

## Backup rules

Every device that backs up (each phone, each PC) is registered with nekod under a name you choose, so you can tell from the folder which device a file came from. nekod applies the rule, so the Android and Windows apps place files the same way:

```
<library>/<folder>/[yyyy/MM/]<name>
```

- **Folder**: by default `手機備份/<device name>` for phones and `電腦備份/<device name>` for PCs, or any folder you type.
- **年／月資料夾** (year/month folders): sort files by when they were taken. When off, a PC backup keeps its own subfolders.
- **依拍攝日期改名** (rename by capture date): photos and videos become `IMG_yyyyMMdd_HHmmss.<ext>`. Other files keep their names. A Live Photo's picture and video keep a matching name.
- The capture time comes from EXIF, then the time the phone reports, then the file's modified time.
- An existing file is never overwritten. If the name is taken by an identical file, the upload is skipped; otherwise the new file gets `_1`, `_2`, ….
- nekod remembers what each device has sent, so reinstalling the app doesn't upload everything again.
- Changing the rules affects new files only; nothing already on the NAS is moved.
- Older installs keep their old place: Android keeps `手機備份/<model>` without date folders, and Windows keeps the folder it was using.

API: `GET /api/backup/devices`, `GET|PUT|DELETE /api/backup/devices/{id}` (`name`, `platform`, `library`, `folder`, `byMonth`, `rename`; the client picks the UUID; deleting keeps the files), `POST /api/backup/devices/{id}/check` (`items: [{source, size}]` → `done: [bool]`), `PUT /api/backup/devices/{id}/upload?source=&name=` with the file as the body and optional `X-Taken` (RFC 3339) and `X-Mtime` headers. It returns `{path, skipped}`.

Backup checks accept an optional `sha256` on each item. `contentChecked: true` confirms digest-aware checks are supported. With `verify: true`, send up to 25 items with digests. The server checks their stored bytes and includes `verified: true` in the response.

## Not done yet

- The new photo features (memories, people, sharing, editing, smart search) are in nekod and the Android app. The Apple app has people and sharing but not memories or editing; the Web Admin and Windows apps show none of them.
- Apple app: no drag-to-select, no File Provider drive in Files or Finder, and no backup settings beyond device name and library.
- Backup on Windows dates files without EXIF by their modified time. There's no backup client for the web yet.
- People: face clustering is greedy (threshold 0.42) and hasn't been tried on a real photo library yet. Expect to merge people by hand.
- Smart albums, HDR, and near-duplicate (visually similar) detection. Duplicates are exact copies only.
- Editing saves a copy; there is no undo history on the original and no video editing.
- Places: no time filter, and no mouse-wheel zoom on Windows (use the + / − buttons). HEIC thumbnails need an ffmpeg build with HEIF support.
- Recently deleted is never emptied automatically. Files deleted from the Files page go to `.neko-trash/` but do not appear in Recently deleted.
- Explorer drive:
  - You can't move items between libraries, or rename or delete a library folder.
  - Items placed directly in the `Neko Cloud` folder, outside any library, aren't uploaded.
  - It checks for NAS changes by polling every 30 s, because nekod has no change feed.
  - If the same file changes on both sides, the last upload wins.
  - It uses a stock folder icon.
  - It doesn't show sync progress or a tray icon.
- XMP sidecars.
- Per-library permissions: every user sees every library. Albums are private unless shared.
- Automatic rescans: you run Rescan by hand.
- The Windows client stores its session token in plain text in `%APPDATA%\NekoCloud`.
