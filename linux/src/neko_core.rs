//! GENERATED FROM shared/contract.json — DO NOT EDIT BY HAND. Run `node shared/gen.mjs`.

#![allow(dead_code)]

use serde::{Deserialize, Deserializer, Serialize};

/// Treats JSON `null` as `T::default()` so omitted or null Go slices/fields never fail to decode.
fn null_as_default<'de, D, T>(d: D) -> Result<T, D::Error>
where
    D: Deserializer<'de>,
    T: Default + Deserialize<'de>,
{
    Ok(Option::<T>::deserialize(d)?.unwrap_or_default())
}

/// Shared business rules and protocol limits from shared/contract.json.
pub mod rules {
    pub const API_PREFIX: &str = "/api";
    pub const DEVICE_NAME_MAX_LEN: usize = 64;
    pub const DEVICE_NAME_FORBIDDEN_CHARS: &str = "/\\:*?\"<>|";
    pub const DEVICE_NAME_FORBIDDEN_PREFIX: &str = ".";
    pub const MOBILE_BACKUP_PREFIX: &str = "手機備份";
    pub const DESKTOP_BACKUP_PREFIX: &str = "電腦備份";
    pub const TRASH_DIR: &str = ".neko-trash";
    pub const DEFAULT_TIMELINE_LIMIT: usize = 300;
    pub const MAX_TIMELINE_LIMIT: usize = 500;
    pub const MAX_BACKUP_CHECK_BATCH: usize = 5000;
    pub const MAX_SHARE_ASSETS: usize = 5000;
    pub const UPLOAD_CHUNK_BYTES: u64 = 67108864;
    pub const ALBUM_NAME_MAX_LEN: usize = 200;
    pub const PERSON_NAME_MAX_LEN: usize = 100;
    pub const ASPECT_RATIO_MIN: f64 = 0.4;
    pub const ASPECT_RATIO_MAX: f64 = 3.0;
    pub const ASPECT_RATIO_DEFAULT: f64 = 1.3333333333333333;
    pub const IMAGE_EXTENSIONS: &[&str] = &[".jpg", ".jpeg", ".png", ".heic", ".heif", ".webp", ".gif", ".tif", ".tiff", ".avif", ".dng", ".arw", ".cr2", ".cr3", ".nef", ".raf"];
    pub const VIDEO_EXTENSIONS: &[&str] = &[".mp4", ".mov", ".m4v", ".mkv", ".avi", ".webm"];
}

/// Authoritative REST API paths (relative to /api).
pub mod paths {
    pub const HEALTH: &str = "/health";
    pub const SERVER_UPDATE_STATUS: &str = "/admin/updates";
    pub const SERVER_UPDATE_APPLY: &str = "/admin/updates";
    pub const SETUP_STATUS: &str = "/setup";
    pub const SETUP: &str = "/setup";
    pub const LOGIN: &str = "/login";
    pub const LOGOUT: &str = "/logout";
    pub const ME: &str = "/me";
    pub const CHANGE_PASSWORD: &str = "/me/password";
    pub const SESSIONS: &str = "/sessions";
    pub fn session_delete(id: &str) -> String { format!("/sessions/{id}") }
    pub const PAIR_CREATE: &str = "/pair/create";
    pub fn pair_status(id: &str) -> String { format!("/pair/{id}") }
    pub fn pair_approve(id: &str) -> String { format!("/pair/{id}/approve") }
    pub fn pair_reject(id: &str) -> String { format!("/pair/{id}/reject") }
    pub const PAIR_CLAIM: &str = "/pair/claim";
    pub const PAIR_POLL: &str = "/pair/poll";
    pub const LIBRARIES: &str = "/libraries";
    pub const LIBRARIES_RESCAN: &str = "/libraries/rescan";
    pub fn library_members(id: &str) -> String { format!("/libraries/{id}/members") }
    pub fn library_member_put(id: &str) -> String { format!("/libraries/{id}/members") }
    pub fn library_member_delete(id: &str, user: &str) -> String { format!("/libraries/{id}/members/{user}") }
    pub const FILES: &str = "/files";
    pub const FILE_STAT: &str = "/files/stat";
    pub const FILE_DOWNLOAD: &str = "/files/download";
    pub const FILE_PREVIEW: &str = "/files/preview";
    pub const FILE_ARCHIVE: &str = "/files/archive";
    pub const FILE_UPLOAD: &str = "/files/upload";
    pub fn upload_part(id: &str) -> String { format!("/uploads/{id}") }
    pub const FILE_MKDIR: &str = "/files/mkdir";
    pub const FILE_MOVE: &str = "/files/move";
    pub const FILE_DELETE: &str = "/files";
    pub const FILE_SEARCH: &str = "/files/search";
    pub const FILE_RECENT: &str = "/files/recent";
    pub const FILE_STARRED: &str = "/files/starred";
    pub const FILE_STAR: &str = "/files/starred";
    pub const FILE_UNSTAR: &str = "/files/starred";
    pub const FILE_TRASH: &str = "/files/trash";
    pub const FILE_TRASH_EMPTY: &str = "/files/trash";
    pub const FILE_RESTORE: &str = "/files/restore";
    pub const FILE_COPY: &str = "/files/copy";
    pub const FILE_VERSIONS: &str = "/files/versions";
    pub const FILE_VERSION_RESTORE: &str = "/files/versions/restore";
    pub const FILE_ZIP: &str = "/files/zip";
    pub const BACKUP_DEVICES: &str = "/backup/devices";
    pub fn backup_device(id: &str) -> String { format!("/backup/devices/{id}") }
    pub fn backup_device_put(id: &str) -> String { format!("/backup/devices/{id}") }
    pub fn backup_device_delete(id: &str) -> String { format!("/backup/devices/{id}") }
    pub fn backup_check(id: &str) -> String { format!("/backup/devices/{id}/check") }
    pub fn backup_upload(id: &str) -> String { format!("/backup/devices/{id}/upload") }
    pub const PHOTOS_TIMELINE: &str = "/photos/timeline";
    pub const PHOTOS_MONTHS: &str = "/photos/months";
    pub const PHOTOS_STATUS: &str = "/photos/status";
    pub const PHOTOS_FAVORITES: &str = "/photos/favorites";
    pub const PHOTOS_DELETED: &str = "/photos/deleted";
    pub const PHOTOS_PLACES: &str = "/photos/places";
    pub const PHOTOS_COLLECTIONS: &str = "/photos/collections";
    pub fn photo_favorite_put(id: &str) -> String { format!("/photos/{id}/favorite") }
    pub fn photo_favorite_delete(id: &str) -> String { format!("/photos/{id}/favorite") }
    pub fn photo_delete(id: &str) -> String { format!("/photos/{id}") }
    pub fn photo_restore(id: &str) -> String { format!("/photos/{id}/restore") }
    pub fn photo(id: &str) -> String { format!("/photos/{id}") }
    pub fn photo_thumb(id: &str) -> String { format!("/photos/{id}/thumb") }
    pub fn photo_original(id: &str) -> String { format!("/photos/{id}/original") }
    pub const PHOTOS_MEMORIES: &str = "/photos/memories";
    pub const PHOTOS_DUPLICATES: &str = "/photos/duplicates";
    pub const PHOTOS_DUPLICATES_DISMISS: &str = "/photos/duplicates/dismiss";
    pub const PHOTOS_SEARCH: &str = "/photos/search";
    pub fn photo_motion(id: &str) -> String { format!("/photos/{id}/motion") }
    pub fn photo_info(id: &str) -> String { format!("/photos/{id}/info") }
    pub const PEOPLE: &str = "/people";
    pub fn person(id: &str) -> String { format!("/people/{id}") }
    pub fn person_update(id: &str) -> String { format!("/people/{id}") }
    pub fn face_assign(id: &str) -> String { format!("/faces/{id}") }
    pub fn person_merge(id: &str) -> String { format!("/people/{id}/merge") }
    pub fn person_face(id: &str) -> String { format!("/people/{id}/face") }
    pub const ALBUMS: &str = "/albums";
    pub const ALBUM_CREATE: &str = "/albums";
    pub fn album(id: &str) -> String { format!("/albums/{id}") }
    pub fn album_rename(id: &str) -> String { format!("/albums/{id}") }
    pub fn album_delete(id: &str) -> String { format!("/albums/{id}") }
    pub fn album_add_assets(id: &str) -> String { format!("/albums/{id}/assets") }
    pub fn album_remove_asset(id: &str, asset: &str) -> String { format!("/albums/{id}/assets/{asset}") }
    pub fn album_add_member(id: &str) -> String { format!("/albums/{id}/members") }
    pub fn album_remove_member(id: &str, user: &str) -> String { format!("/albums/{id}/members/{user}") }
    pub const USERS: &str = "/users";
    pub const SHARES: &str = "/shares";
    pub const SHARE_CREATE: &str = "/shares";
    pub fn share_delete(token: &str) -> String { format!("/shares/{token}") }
    pub fn public_share(token: &str) -> String { format!("/s/{token}") }
    pub fn public_share_file(token: &str, asset: &str, what: &str) -> String { format!("/s/{token}/{asset}/{what}") }
    pub fn public_share_download(token: &str) -> String { format!("/s/{token}/file") }
    pub fn public_share_preview(token: &str) -> String { format!("/s/{token}/preview") }
    pub fn public_share_archive(token: &str) -> String { format!("/s/{token}/archive") }
    pub fn public_share_zip(token: &str) -> String { format!("/s/{token}/zip") }
    pub fn public_share_unlock(token: &str) -> String { format!("/s/{token}/unlock") }
    pub fn share_update(token: &str) -> String { format!("/shares/{token}") }
    pub const FILE_OPENED: &str = "/files/opened";
    pub const FILE_ACTIVITY: &str = "/files/activity";
    pub const FILE_MEMBERS: &str = "/files/members";
    pub const FILE_MEMBER_ADD: &str = "/files/members";
    pub const FILE_MEMBER_REMOVE: &str = "/files/members";
    pub const FILES_SHARED_WITH_ME: &str = "/files/shared";
    pub const ACTIVITY_FEED: &str = "/activity";
    pub const ACTIVITY_RECENT: &str = "/activity/recent";
    pub const MUSIC: &str = "/music";
    pub const MUSIC_SOURCES: &str = "/music/sources";
    pub const MUSIC_ALBUMS: &str = "/music/albums";
    pub fn music_album(id: &str) -> String { format!("/music/albums/{id}") }
    pub const MUSIC_ARTISTS: &str = "/music/artists";
    pub fn music_artist(id: &str) -> String { format!("/music/artists/{id}") }
    pub const MUSIC_TRACKS: &str = "/music/tracks";
    pub fn music_cover(id: &str) -> String { format!("/music/tracks/{id}/cover") }
    pub fn music_stream(id: &str) -> String { format!("/music/tracks/{id}/stream") }
    pub fn music_lyrics(id: &str) -> String { format!("/music/tracks/{id}/lyrics") }
    pub fn music_favorite_put(id: &str) -> String { format!("/music/tracks/{id}/favorite") }
    pub fn music_favorite_delete(id: &str) -> String { format!("/music/tracks/{id}/favorite") }
    pub fn music_play(id: &str) -> String { format!("/music/tracks/{id}/play") }
    pub const PLAYLISTS: &str = "/music/playlists";
    pub const PLAYLIST_CREATE: &str = "/music/playlists";
    pub fn playlist(id: &str) -> String { format!("/music/playlists/{id}") }
    pub fn playlist_rename(id: &str) -> String { format!("/music/playlists/{id}") }
    pub fn playlist_delete(id: &str) -> String { format!("/music/playlists/{id}") }
    pub fn playlist_add_items(id: &str) -> String { format!("/music/playlists/{id}/items") }
    pub fn playlist_reorder(id: &str) -> String { format!("/music/playlists/{id}/items") }
    pub fn playlist_remove_item(id: &str, item: &str) -> String { format!("/music/playlists/{id}/items/{item}") }
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct User {
    #[serde(default)]
    pub id: String,
    pub username: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub is_admin: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Session {
    pub server: String,
    pub token: String,
    pub username: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub server_id: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub lan_server: String,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HealthStatus {
    pub status: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub version: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub server_id: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub proof: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub wan: String,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ServerUpdateStatus {
    pub current: String,
    pub latest: String,
    pub available: bool,
    pub ready: bool,
    pub state: String,
    pub target: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub background: String,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SetupStatus {
    pub needs_setup: bool,
    #[serde(default, deserialize_with = "null_as_default")]
    pub version: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub requires_token: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LoginReply {
    pub token: String,
    #[serde(default)]
    pub expires_at: Option<String>,
    pub user: User,
    #[serde(default, deserialize_with = "null_as_default")]
    pub server_id: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub lan_server: String,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SessionInfo {
    pub id: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub user_id: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub username: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub device_name: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub platform: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub last_ip: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub via: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub created_at: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub last_seen_at: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub expires_at: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub current: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PairCreateReply {
    pub id: String,
    pub code: String,
    pub uri: String,
    pub expires_at: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub wan_server: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub lan_server: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub require_approval: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PairClaimReply {
    pub status: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub id: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub verify_code: String,
    #[serde(default)]
    pub poll_token: Option<String>,
    #[serde(default)]
    pub expires_at: Option<String>,
    #[serde(default)]
    pub token: Option<String>,
    #[serde(default)]
    pub user: Option<User>,
    #[serde(default, deserialize_with = "null_as_default")]
    pub server_id: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub wan_server: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub lan_server: String,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PairStatusReply {
    pub id: String,
    pub status: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub username: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub device_name: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub platform: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub ip: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub via: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub verify_code: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub expires_at: String,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PairLink {
    #[serde(default)]
    pub wan: String,
    #[serde(default)]
    pub lan: String,
    pub code: String,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Library {
    pub id: String,
    pub name: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub path: String,
    #[serde(default)]
    pub photos: bool,
    #[serde(default, deserialize_with = "null_as_default")]
    pub total: u64,
    #[serde(default, deserialize_with = "null_as_default")]
    pub free: u64,
    #[serde(default, deserialize_with = "null_as_default")]
    pub role: String,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PhotoIndexStatus {
    pub indexed: u32,
    #[serde(default)]
    pub total: Option<u32>,
    #[serde(default)]
    pub scanning: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LibraryMember {
    pub id: String,
    pub username: String,
    #[serde(default)]
    pub can_edit: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LibraryMembers {
    #[serde(default)]
    pub owner: Option<String>,
    #[serde(default, deserialize_with = "null_as_default")]
    pub members: Vec<LibraryMember>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Entry {
    pub name: String,
    pub path: String,
    #[serde(default)]
    pub dir: bool,
    #[serde(default)]
    pub size: u64,
    #[serde(default)]
    pub mtime: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub lib: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub asset: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub starred: bool,
    #[serde(default, deserialize_with = "null_as_default")]
    pub owner: String,
    #[serde(default)]
    pub items: Option<u32>,
    #[serde(default, deserialize_with = "null_as_default")]
    pub shared: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TrashItem {
    pub name: String,
    pub path: String,
    #[serde(default)]
    pub dir: bool,
    #[serde(default)]
    pub size: u64,
    #[serde(default)]
    pub mtime: String,
    pub lib: String,
    pub from: String,
    pub deleted_at: String,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Listing {
    #[serde(default, deserialize_with = "null_as_default")]
    pub path: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub entries: Vec<Entry>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Asset {
    pub id: String,
    #[serde(default)]
    pub library_id: String,
    pub path: String,
    pub kind: String,
    #[serde(default)]
    pub size: u64,
    #[serde(default)]
    pub taken_at: Option<String>,
    #[serde(default)]
    pub width: Option<u32>,
    #[serde(default)]
    pub height: Option<u32>,
    #[serde(default)]
    pub duration_ms: Option<u64>,
    #[serde(default)]
    pub thumb_ready: bool,
    #[serde(default)]
    pub deleted_at: Option<String>,
    #[serde(default)]
    pub lat: Option<f64>,
    #[serde(default)]
    pub lon: Option<f64>,
    #[serde(default)]
    pub place: Option<String>,
    #[serde(default, deserialize_with = "null_as_default")]
    pub motion: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Timeline {
    #[serde(default, deserialize_with = "null_as_default")]
    pub assets: Vec<Asset>,
    #[serde(default, deserialize_with = "null_as_default")]
    pub next: String,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Month {
    pub month: String,
    #[serde(default)]
    pub count: u64,
    pub cursor: String,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Album {
    pub id: String,
    pub name: String,
    #[serde(default)]
    pub count: u64,
    #[serde(default)]
    pub cover_id: Option<String>,
    #[serde(default)]
    pub owner: String,
    #[serde(default = "default_true")]
    pub mine: bool,
    #[serde(default)]
    pub shared: bool,
    #[serde(default, deserialize_with = "null_as_default")]
    pub updated_at: String,
    #[serde(default)]
    pub from: Option<String>,
    #[serde(default)]
    pub to: Option<String>,
    #[serde(default, deserialize_with = "null_as_default")]
    pub members: Vec<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SmartCollection {
    #[serde(default)]
    pub count: u64,
    #[serde(default)]
    pub cover_id: Option<String>,
    #[serde(default, deserialize_with = "null_as_default")]
    pub names: Vec<String>,
    #[serde(default, deserialize_with = "null_as_default")]
    pub faces: Vec<String>,
    #[serde(default, deserialize_with = "null_as_default")]
    pub spots: Vec<Vec<f64>>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Collections {
    #[serde(default)]
    pub favorites: SmartCollection,
    #[serde(default)]
    pub videos: SmartCollection,
    #[serde(default)]
    pub places: SmartCollection,
    #[serde(default)]
    pub people: SmartCollection,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AlbumDetail {
    pub id: String,
    pub name: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub assets: Vec<Asset>,
    #[serde(default)]
    pub owner: String,
    #[serde(default = "default_true")]
    pub mine: bool,
    #[serde(default, deserialize_with = "null_as_default")]
    pub members: Vec<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Person {
    pub id: String,
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub count: u64,
    #[serde(default)]
    pub hidden: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct People {
    #[serde(default, deserialize_with = "null_as_default")]
    pub people: Vec<Person>,
    #[serde(default)]
    pub enabled: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SearchResult {
    #[serde(default, deserialize_with = "null_as_default")]
    pub assets: Vec<Asset>,
    #[serde(default, deserialize_with = "null_as_default")]
    pub smart: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Share {
    pub token: String,
    pub title: String,
    #[serde(default)]
    pub album_id: Option<String>,
    #[serde(default)]
    pub count: u64,
    #[serde(default)]
    pub created_at: String,
    #[serde(default)]
    pub expires_at: Option<String>,
    pub path: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub url: String,
    #[serde(default)]
    pub lib: Option<String>,
    #[serde(default)]
    pub file: Option<String>,
    #[serde(default, deserialize_with = "null_as_default")]
    pub has_password: bool,
    #[serde(default, deserialize_with = "null_as_default")]
    pub allow_download: bool,
    #[serde(default, deserialize_with = "null_as_default")]
    pub views: u64,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PublicAsset {
    pub id: String,
    pub name: String,
    pub kind: String,
    #[serde(default)]
    pub taken_at: Option<String>,
    #[serde(default)]
    pub width: Option<u32>,
    #[serde(default)]
    pub height: Option<u32>,
    #[serde(default)]
    pub duration_ms: Option<u64>,
    #[serde(default)]
    pub place: Option<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PublicShare {
    pub title: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub assets: Vec<PublicAsset>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Memory {
    pub kind: String,
    pub title: String,
    pub subtitle: String,
    #[serde(default, deserialize_with = "null_as_default")]
    pub assets: Vec<Asset>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Duplicates {
    #[serde(default, deserialize_with = "null_as_default")]
    pub groups: Vec<Vec<Asset>>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BackupDeviceInfo {
    pub id: String,
    pub name: String,
    pub platform: String,
    #[serde(default)]
    pub library: Option<String>,
    #[serde(default)]
    pub folder: String,
    #[serde(default)]
    pub default_folder: String,
    #[serde(default)]
    pub by_month: bool,
    #[serde(default)]
    pub rename: bool,
    #[serde(default)]
    pub last_seen: Option<String>,
    #[serde(default)]
    pub items: u64,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BackupCheckItem {
    pub source: String,
    pub size: u64,
    #[serde(default, deserialize_with = "null_as_default")]
    pub sha256: String,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BackupCheckReply {
    #[serde(default, deserialize_with = "null_as_default")]
    pub done: Vec<bool>,
    #[serde(default, deserialize_with = "null_as_default")]
    pub assets: Vec<String>,
    #[serde(default, deserialize_with = "null_as_default")]
    pub content_checked: bool,
    #[serde(default, deserialize_with = "null_as_default")]
    pub verified: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BackupUploadReply {
    pub path: String,
    #[serde(default)]
    pub skipped: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct IdReply {
    pub id: String,
    #[serde(default)]
    pub name: Option<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ApiErrorBody {
    pub error: String,
}

fn default_true() -> bool { true }

impl Asset {
    pub fn name(&self) -> &str {
        self.path.rsplit('/').next().unwrap_or(&self.path)
    }
    pub fn folder(&self) -> &str {
        self.path.rsplit_once('/').map(|(d, _)| d).unwrap_or("")
    }
    pub fn is_video(&self) -> bool {
        self.kind == "video"
    }
    /// Display aspect ratio (width / height); 4:3 until the server has probed the file.
    pub fn aspect(&self) -> f64 {
        asset_aspect(self.width, self.height)
    }
}

/// True for loopback, RFC1918 private IPs, CGNAT, .local/.lan/.home.arpa, or single-label hostnames.
pub fn is_local_host(host: &str) -> bool {
    let h = host.trim().to_ascii_lowercase();
    let h = h.trim_start_matches('[').trim_end_matches(']');
    if h.is_empty() || h == "localhost" || h == "::1" {
        return true;
    }
    if h.ends_with(".local") || h.ends_with(".lan") || h.ends_with(".home.arpa") {
        return true;
    }
    if !h.contains('.') && !h.contains(':') {
        return true;
    }
    let parts: Vec<&str> = h.split('.').collect();
    if parts.len() == 4 {
        if let (Ok(a), Ok(b), Ok(_), Ok(_)) = (parts[0].parse::<u8>(), parts[1].parse::<u8>(), parts[2].parse::<u8>(), parts[3].parse::<u8>()) {
            if a == 127 || a == 10 || (a == 192 && b == 168) || (a == 172 && (16..=31).contains(&b)) || (a == 100 && (64..=127).contains(&b)) {
                return true;
            }
        }
    }
    false
}

/// "nas.local:8080" -> "http://nas.local:8080", "cloud.example.com" -> "https://cloud.example.com"
pub fn normalize_server(s: &str) -> String {
    let s = s.trim().trim_end_matches('/');
    if s.starts_with("http://") || s.starts_with("https://") {
        return s.to_string();
    }
    let auth = s.split('/').next().unwrap_or("");
    let host = if let Some(rest) = auth.strip_prefix('[') {
        rest.split(']').next().unwrap_or(rest)
    } else {
        auth.split(':').next().unwrap_or(auth)
    };
    if is_local_host(host) { format!("http://{s}") } else { format!("https://{s}") }
}

fn pct_decode(s: &str) -> String {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'%' && i + 2 < b.len() {
            if let Ok(v) = u8::from_str_radix(&s[i + 1..i + 3], 16) {
                out.push(v);
                i += 3;
                continue;
            }
        } else if b[i] == b'+' {
            out.push(b' ');
            i += 1;
            continue;
        }
        out.push(b[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// Parses a nekocloud://pair?w=...&l=...&c=... pairing URI. Returns None if invalid.
pub fn parse_pair_uri(raw: &str) -> Option<PairLink> {
    let s = raw.trim();
    let q = s.strip_prefix("nekocloud://pair?")?;
    let (mut wan, mut lan, mut code) = (String::new(), String::new(), String::new());
    for part in q.split('&') {
        if let Some((k, v)) = part.split_once('=') {
            let val = pct_decode(v).trim().to_string();
            match k {
                "w" if !val.is_empty() => wan = normalize_server(&val),
                "l" if !val.is_empty() => lan = normalize_server(&val),
                "c" => code = val,
                _ => {}
            }
        }
    }
    if code.is_empty() || (wan.is_empty() && lan.is_empty()) { return None; }
    Some(PairLink { wan, lan, code })
}

/// Same device name validation rule as nekod's validDeviceName. Returns None if valid.
pub fn validate_device_name(name: &str) -> Option<&'static str> {
    let n = name.trim();
    if n.is_empty()
        || n.chars().count() > rules::DEVICE_NAME_MAX_LEN
        || n.starts_with(rules::DEVICE_NAME_FORBIDDEN_PREFIX)
        || n.chars().any(|c| rules::DEVICE_NAME_FORBIDDEN_CHARS.contains(c))
    {
        Some("裝置名稱需為 1 到 64 個字，不能有 / \\ : * ? \" < > | 或以 . 開頭")
    } else {
        None
    }
}

/// Default backup folder inside a library, matching nekod's defaultBackupFolder.
pub fn default_backup_folder(platform: &str, name: &str) -> String {
    let prefix = if platform == "android" || platform == "ios" {
        rules::MOBILE_BACKUP_PREFIX
    } else {
        rules::DESKTOP_BACKUP_PREFIX
    };
    format!("{prefix}/{name}")
}

/// Clamped display aspect ratio (width / height); 4:3 until probed.
pub fn asset_aspect(width: Option<u32>, height: Option<u32>) -> f64 {
    match (width, height) {
        (Some(w), Some(h)) if w > 0 && h > 0 => (w as f64 / h as f64).clamp(rules::ASPECT_RATIO_MIN, rules::ASPECT_RATIO_MAX),
        _ => rules::ASPECT_RATIO_DEFAULT,
    }
}

pub fn is_media_file(name: &str) -> bool {
    let Some(dot) = name.rfind('.') else { return false };
    let ext = name[dot..].to_ascii_lowercase();
    rules::IMAGE_EXTENSIONS.contains(&ext.as_str()) || rules::VIDEO_EXTENSIONS.contains(&ext.as_str())
}

pub fn fmt_bytes(n: u64) -> String {
    const U: [&str; 5] = ["B", "KB", "MB", "GB", "TB"];
    let mut v = n as f64;
    let mut i = 0;
    while v >= 1024.0 && i < U.len() - 1 {
        v /= 1024.0;
        i += 1;
    }
    if i == 0 { format!("{n} B") } else { format!("{v:.1} {}", U[i]) }
}

pub fn fmt_duration(ms: Option<u64>) -> String {
    let t = ms.unwrap_or(0) / 1000;
    format!("{}:{:02}", t / 60, t % 60)
}
