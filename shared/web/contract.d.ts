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
  setupStatus: string;
  setup: string;
  login: string;
  logout: string;
  me: string;
  changePassword: string;
  libraries: string;
  libraryMembers: (id: string) => string;
  libraryMemberPut: (id: string) => string;
  libraryMemberDelete: (id: string, user: string) => string;
  files: string;
  fileStat: string;
  fileDownload: string;
  fileUpload: string;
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
  photosSearch: string;
  photoMotion: (id: string) => string;
  people: string;
  personUpdate: (id: string) => string;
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
  publicShareZip: (token: string) => string;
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
}

export interface HealthStatus {
  status: string;
  version?: string;
}

export interface SetupStatus {
  needsSetup: boolean;
  version?: string;
}

export interface LoginReply {
  token: string;
  expiresAt?: string | null;
  user: User;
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
  lib?: string | null;
  file?: string | null;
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
}

export interface BackupCheckReply {
  done?: boolean[];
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
