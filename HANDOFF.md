# Handoff: Apple platforms (macOS / iPadOS / iOS)

Written 2026-11-27, when development moved from Windows to a Mac. Read `README.md` first for the server and its API.

## Where things stand

| Part | State |
|---|---|
| `server/` (nekod, Go + PostgreSQL) | Working. All tests pass with a test DB. |
| `android/` (Kotlin, Jetpack Compose, Material 3 Expressive) | The most complete client. Use it as the reference for every Apple screen. |
| `windows/` (Rust, WinUI 3) | Files, backup, an Explorer drive, and a photo app. |
| `ml/` (Python: CLIP and faces) | Optional. Without it there is no content search and no people. |
| Apple apps | **Nothing yet.** This handoff is the starting point. |

Recent Android work, newest first (`git log` has the rest):

- **Albums tab.** A swipeable cover of the latest albums. Photo tiles for 我的最愛, 影片 and 人物, and a 地點 map with a dot per spot. Album shelves and the NAS folders.
- **Files tab.** A home with search, storage cards, recent files, pinned folders, offline copies and transfers. The full browser is the separate 所有檔案 page; its app bar button switches library.
- **Navigation.** A tab bar with no panel, only a fade of the page colour. You can slide a finger along it to switch tabs, with haptics. Pages slide in from the right, and each page draws its own app bar.
- **Photo viewer.** Pinch zooms about the fingers, panning stays inside the photo's edges, and an editor saves a new copy.

## Run the server on the Mac

```sh
brew install go postgresql@17 ffmpeg
brew services start postgresql@17
createdb neko && createdb neko_test     # if `postgres` role is missing: createuser -s postgres
cd server && go run .                    # http://localhost:8080; first visit creates the admin
NEKO_TEST_DATABASE_URL=postgres://postgres@localhost:5432/neko_test go test ./...
```

To test from a phone, it must reach the Mac. Use the Mac's LAN IP, e.g. `192.168.x.x:8080`.

- The Windows dev data, test libraries and test account did **not** move. Make a new admin, then add a library in Web Admin → Storage that points at a local folder.
- ML (optional): `cd ml && uv venv && uv pip install -r requirements.txt && NEKO_ML_LISTEN=127.0.0.1:3003 .venv/bin/python server.py`. Then start nekod with `NEKO_ML_URL=http://127.0.0.1:3003`.

## API essentials for a new client

- **Sign in.** `POST /api/login {username, password}` returns `{token, expiresAt, user}`, valid for 30 days. Send `Authorization: Bearer <token>` on every call. Keep the token in the Keychain.
- **Errors** are JSON with a Traditional Chinese message, which is safe to show as is.
- **Thumbnails.** `GET /api/photos/{id}/thumb` is a 512 px JPEG and returns 404 until it is generated. **Don't cache non-2xx responses.** Android had a bug where a cached 404 kept a thumbnail blank.
- **Main reads:**
  - `GET /api/photos/timeline` (keyset `cursor`, filters `kind`, `fav`, `lib`, `dir`, `q`, `person`, `place`)
  - `GET /api/photos/months`
  - `GET /api/albums`, newest change first, with `updatedAt`, `from`, `to` and `members`
  - `GET /api/photos/collections`: counts and covers for favorites, videos, places and people in one call. Places also has `spots: [lat, lon, n]` for the map.
  - `GET /api/libraries`, which includes `total` and `free` for the disk
  - `GET /api/files?lib=&path=`
- **Writes.** Uploads are `PUT /api/files/upload?lib=&path=` with the raw body, atomic and `409` if the name exists. Phone backup uses `/api/backup/devices/{id}`: `PUT` sets up the device, `POST …/check` skips files the server already has, and `PUT …/upload` sends a file.
- **The full route list** is in `server/http.go`, from line 80. The JSON shapes the Android app uses are in `android/app/src/main/java/cloud/neko/app/Api.kt`, the quickest reference for Swift `Codable` types.

## Android → Apple map

| Android file | What it is | Apple equivalent |
|---|---|---|
| `Api.kt` | HTTP client, models, session | `URLSession` + `Codable`, token in Keychain |
| `Photos.kt`, `Common.kt` | Timeline grid, app bar, tab bar | `LazyVGrid`, custom tab bar |
| `ViewerScreen.kt`, `Editor.kt` | Viewer (zoom, swipe, video, motion photos), editor | `TabView(.page)` + `MagnifyGesture`, `AVPlayer` |
| `Albums.kt` | Albums home, album, collections | SwiftUI |
| `Files.kt` | Files home + 所有檔案 browser, uploads, offline copies | SwiftUI; on macOS/iPadOS consider **File Provider** (like the Windows Explorer drive) |
| `Places.kt` | MapLibre map with OpenFreeMap tiles, dots | MapKit (no key needed) |
| `People.kt`, `Memories.kt`, `Sharing.kt` | People, memories/stories, share links | SwiftUI |
| `Backup.kt`, `BackupUi.kt` | Automatic camera backup | PhotoKit + `BGProcessingTask` on iOS |

## Design rules the user has set

- Reply in **Traditional Chinese**. All UI copy is Traditional Chinese.
- Dark first, page background `#0F1113`, accent `#60CDFF`. Light mode exists too (`android/.../Theme.kt`).
- **Glass only for backgrounds.** Don't turn the whole UI into iOS-style chrome.
- Material 3 Expressive on Android. On Apple, use native components with the same layout and hierarchy.
- The app bar and tab bar have no panel, only a fade of the page colour. Pages draw their own app bar.
- Mockups go in a scratch folder as HTML first. The user picks a direction from three versions, then it gets implemented. The `design/` folder has older mockups.

## Working rules

- **Commits:** no attribution lines; describe what changed for the user. Small focused commits.
- **No code smells:** reuse existing helpers, keep one source of truth (e.g. the shared `peopleSQL`), add a test for new server endpoints, and don't add dead fields.
- Don't change phone or system settings (Wi-Fi etc.) without asking.
- Never put credentials in the repo or in chat output.

## Suggested first steps

1. Get nekod running on the Mac and sign in to Web Admin.
2. Create an Xcode **multiplatform SwiftUI** app in `apple/` that targets iOS, iPadOS and macOS.
3. Build the client layer first: `Api` with login, the timeline and thumbnails, then a photo grid and the viewer. That proves the path from end to end.
4. Then add tabs in Android's order: 相片, 相簿, 檔案, 備份.

## Known gaps

- The cover photo on the Albums tab uses the 512 px thumb, so it looks soft at full width. A larger rendition endpoint would fix it.
- Files search walks folders from the client, up to 300 per library. The server needs a search endpoint.
- "最近" on the Files tab and its pinned folders are stored on each device, not synced.
- The `外接硬碟 USB` test library on the Windows box pointed at a missing path. That was data, not a bug.
