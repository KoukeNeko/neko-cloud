// GENERATED FROM shared/contract.json — DO NOT EDIT BY HAND. Run `node shared/gen.mjs`.

export declare const API_PREFIX: string;

export declare const NekoRules: Readonly<{
  apiPrefix: string;
  deviceNameMaxLen: number;
  deviceNameForbiddenChars: string;
  deviceNameForbiddenPrefix: string;
  mobileBackupPrefix: string;
  desktopBackupPrefix: string;
  trashDir: string;
  defaultTimelineLimit: number;
  maxTimelineLimit: number;
  maxBackupCheckBatch: number;
  maxShareAssets: number;
  uploadChunkBytes: number;
  albumNameMaxLen: number;
  personNameMaxLen: number;
  aspectRatioMin: number;
  aspectRatioMax: number;
  aspectRatioDefault: number;
  imageExtensions: ReadonlySet<string>;
  videoExtensions: ReadonlySet<string>;
}>;

export declare const ApiPaths: Readonly<{
  health: string;
  serverUpdateStatus: string;
  serverUpdateApply: string;
  setupStatus: string;
  setup: string;
  login: string;
  logout: string;
  me: string;
  changePassword: string;
  sessions: string;
  sessionDelete: (id: string) => string;
  pairCreate: string;
  pairStatus: (id: string) => string;
  pairApprove: (id: string) => string;
  pairReject: (id: string) => string;
  pairClaim: string;
  pairPoll: string;
  libraries: string;
  librariesRescan: string;
  libraryMembers: (id: string) => string;
  libraryMemberPut: (id: string) => string;
  libraryMemberDelete: (id: string, user: string) => string;
  files: string;
  fileStat: string;
  fileDownload: string;
  filePreview: string;
  fileArchive: string;
  fileUpload: string;
  uploadPart: (id: string) => string;
  fileMkdir: string;
  fileMove: string;
  fileDelete: string;
  fileSearch: string;
  fileRecent: string;
  fileStarred: string;
  fileStar: string;
  fileUnstar: string;
  fileTrash: string;
  fileTrashEmpty: string;
  fileRestore: string;
  fileCopy: string;
  fileVersions: string;
  fileVersionRestore: string;
  fileZip: string;
  backupDevices: string;
  backupDevice: (id: string) => string;
  backupDevicePut: (id: string) => string;
  backupDeviceDelete: (id: string) => string;
  backupCheck: (id: string) => string;
  backupUpload: (id: string) => string;
  photosTimeline: string;
  photosMonths: string;
  photosStatus: string;
  photosFavorites: string;
  photosDeleted: string;
  photosPlaces: string;
  photosCollections: string;
  photoFavoritePut: (id: string) => string;
  photoFavoriteDelete: (id: string) => string;
  photoDelete: (id: string) => string;
  photoRestore: (id: string) => string;
  photo: (id: string) => string;
  photoThumb: (id: string) => string;
  photoOriginal: (id: string) => string;
  photosMemories: string;
  photosDuplicates: string;
  photosDuplicatesDismiss: string;
  photosSearch: string;
  photoMotion: (id: string) => string;
  photoInfo: (id: string) => string;
  people: string;
  person: (id: string) => string;
  personUpdate: (id: string) => string;
  faceAssign: (id: string) => string;
  personMerge: (id: string) => string;
  personFace: (id: string) => string;
  albums: string;
  albumCreate: string;
  album: (id: string) => string;
  albumRename: (id: string) => string;
  albumDelete: (id: string) => string;
  albumAddAssets: (id: string) => string;
  albumRemoveAsset: (id: string, asset: string) => string;
  albumAddMember: (id: string) => string;
  albumRemoveMember: (id: string, user: string) => string;
  users: string;
  shares: string;
  shareCreate: string;
  shareDelete: (token: string) => string;
  publicShare: (token: string) => string;
  publicShareFile: (token: string, asset: string, what: string) => string;
  publicShareDownload: (token: string) => string;
  publicSharePreview: (token: string) => string;
  publicShareArchive: (token: string) => string;
  publicShareZip: (token: string) => string;
  publicShareUnlock: (token: string) => string;
  shareUpdate: (token: string) => string;
  fileOpened: string;
  fileActivity: string;
  fileMembers: string;
  fileMemberAdd: string;
  fileMemberRemove: string;
  filesSharedWithMe: string;
  activityFeed: string;
  activityRecent: string;
  music: string;
  musicSources: string;
  musicAlbums: string;
  musicAlbum: (id: string) => string;
  musicArtists: string;
  musicArtist: (id: string) => string;
  musicTracks: string;
  musicCover: (id: string) => string;
  musicStream: (id: string) => string;
  musicLyrics: (id: string) => string;
  musicFavoritePut: (id: string) => string;
  musicFavoriteDelete: (id: string) => string;
  musicPlay: (id: string) => string;
  playlists: string;
  playlistCreate: string;
  playlist: (id: string) => string;
  playlistRename: (id: string) => string;
  playlistDelete: (id: string) => string;
  playlistAddItems: (id: string) => string;
  playlistReorder: (id: string) => string;
  playlistRemoveItem: (id: string, item: string) => string;
}>;

export interface User {
  id: string;
  username: string;
  isAdmin?: boolean;
}

export interface Session {
  server: string;
  token: string;
  username: string;
  serverId?: string;
  lanServer?: string;
}

export interface HealthStatus {
  status: string;
  version?: string;
  serverId?: string;
  proof?: string;
  wan?: string;
}

export interface ServerUpdateStatus {
  current: string;
  latest: string;
  available: boolean;
  ready: boolean;
  state: string;
  target: string;
  background?: string;
}

export interface SetupStatus {
  needsSetup: boolean;
  version?: string;
  requiresToken?: boolean;
}

export interface LoginReply {
  token: string;
  expiresAt?: string | null;
  user: User;
  serverId?: string;
  lanServer?: string;
}

export interface SessionInfo {
  id: string;
  userId?: string;
  username?: string;
  deviceName?: string;
  platform?: string;
  lastIp?: string;
  via?: string;
  createdAt?: string;
  lastSeenAt?: string;
  expiresAt?: string;
  current?: boolean;
}

export interface PairCreateReply {
  id: string;
  code: string;
  uri: string;
  expiresAt: string;
  wanServer?: string;
  lanServer?: string;
  requireApproval?: boolean;
}

export interface PairClaimReply {
  status: string;
  id?: string;
  verifyCode?: string;
  pollToken?: string | null;
  expiresAt?: string | null;
  token?: string | null;
  user?: User | null;
  serverId?: string;
  wanServer?: string;
  lanServer?: string;
}

export interface PairStatusReply {
  id: string;
  status: string;
  username?: string;
  deviceName?: string;
  platform?: string;
  ip?: string;
  via?: string;
  verifyCode?: string;
  expiresAt?: string;
}

export interface PairLink {
  wan: string;
  lan: string;
  code: string;
}

export interface Library {
  id: string;
  name: string;
  path?: string;
  photos: boolean;
  total?: number;
  free?: number;
  role?: string;
}

export interface PhotoIndexStatus {
  indexed: number;
  total?: number | null;
  scanning: boolean;
}

export interface LibraryMember {
  id: string;
  username: string;
  canEdit: boolean;
}

export interface LibraryMembers {
  owner?: string | null;
  members?: LibraryMember[];
}

export interface Entry {
  name: string;
  path: string;
  dir: boolean;
  size: number;
  mtime: string;
  lib?: string;
  asset?: string;
  starred?: boolean;
  owner?: string;
  items?: number | null;
  shared?: boolean;
}

export interface TrashItem {
  name: string;
  path: string;
  dir: boolean;
  size: number;
  mtime: string;
  lib: string;
  from: string;
  deletedAt: string;
}

export interface Listing {
  path?: string;
  entries?: Entry[];
}

export interface Asset {
  id: string;
  libraryId: string;
  path: string;
  kind: string;
  size: number;
  takenAt?: string | null;
  width?: number | null;
  height?: number | null;
  durationMs?: number | null;
  thumbReady: boolean;
  deletedAt?: string | null;
  lat?: number | null;
  lon?: number | null;
  place?: string | null;
  motion?: boolean;
}

export interface Timeline {
  assets?: Asset[];
  next?: string;
}

export interface Month {
  month: string;
  count: number;
  cursor: string;
}

export interface Album {
  id: string;
  name: string;
  count: number;
  coverId?: string | null;
  owner: string;
  mine: boolean;
  shared: boolean;
  updatedAt?: string;
  from?: string | null;
  to?: string | null;
  members?: string[];
}

export interface SmartCollection {
  count: number;
  coverId?: string | null;
  names?: string[];
  faces?: string[];
  spots?: number[][];
}

export interface Collections {
  favorites: SmartCollection;
  videos: SmartCollection;
  places: SmartCollection;
  people: SmartCollection;
}

export interface AlbumDetail {
  id: string;
  name: string;
  assets?: Asset[];
  owner: string;
  mine: boolean;
  members?: string[];
}

export interface Person {
  id: string;
  name: string;
  count: number;
  hidden: boolean;
}

export interface People {
  people?: Person[];
  enabled: boolean;
}

export interface SearchResult {
  assets?: Asset[];
  smart?: boolean;
}

export interface Share {
  token: string;
  title: string;
  albumId?: string | null;
  count: number;
  createdAt: string;
  expiresAt?: string | null;
  path: string;
  url?: string;
  lib?: string | null;
  file?: string | null;
  hasPassword?: boolean;
  allowDownload?: boolean;
  views?: number;
}

export interface PublicAsset {
  id: string;
  name: string;
  kind: string;
  takenAt?: string | null;
  width?: number | null;
  height?: number | null;
  durationMs?: number | null;
  place?: string | null;
}

export interface PublicShare {
  title: string;
  assets?: PublicAsset[];
}

export interface Memory {
  kind: string;
  title: string;
  subtitle: string;
  assets?: Asset[];
}

export interface Duplicates {
  groups?: Asset[][];
}

export interface BackupDeviceInfo {
  id: string;
  name: string;
  platform: string;
  library?: string | null;
  folder: string;
  defaultFolder: string;
  byMonth: boolean;
  rename: boolean;
  lastSeen?: string | null;
  items: number;
}

export interface BackupCheckItem {
  source: string;
  size: number;
  sha256?: string;
}

export interface BackupCheckReply {
  done?: boolean[];
  assets?: string[];
  contentChecked?: boolean;
  verified?: boolean;
}

export interface BackupUploadReply {
  path: string;
  skipped: boolean;
}

export interface IdReply {
  id: string;
  name?: string | null;
}

export interface ApiErrorBody {
  error: string;
}
