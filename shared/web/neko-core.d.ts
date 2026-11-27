export * from "./contract.js";
import type {
  Album,
  AlbumDetail,
  Asset,
  Collections,
  Duplicates,
  HealthStatus,
  IdReply,
  Library,
  Listing,
  LoginReply,
  Memory,
  Month,
  People,
  PublicShare,
  SearchResult,
  SetupStatus,
  Share,
  Timeline,
  User,
} from "./contract.js";

export declare function isLocalHost(host: string): boolean;
export declare function normalizeServer(s: string): string;
export declare function parsePairUri(raw: string): { wan: string; lan: string; code: string } | null;
export declare function validateDeviceName(name: string): string | null;
export declare function defaultBackupFolder(platform: string, name: string): string;
export declare function assetName(path: string): string;
export declare function assetFolder(path: string): string;
export declare function assetIsVideo(asset: Pick<Asset, "kind">): boolean;
export declare function assetAspect(width?: number | null, height?: number | null): number;
export declare function isMediaFile(name: string): boolean;
export declare function fmtBytes(n: number): string;
export declare function fmtDuration(ms?: number | null): string;

export interface JustifiedRow {
  start: number;
  end: number;
  height: number;
}
export declare function justifyRows(aspects: number[], width: number, target: number, gap: number): JustifiedRow[];

export interface GeoCluster {
  x: number;
  y: number;
  members: number[];
}
export declare const geo: Readonly<{
  TILE: number;
  MIN_ZOOM: number;
  MAX_ZOOM: number;
  project(lat: number, lon: number): [number, number];
  world(z: number): number;
  cluster(points: [number, number][], z: number, radius: number): GeoCluster[];
  fit(points: [number, number][], w: number, h: number): { zoom: number; center: [number, number] };
  placeLabel(paths: Iterable<string>): string;
}>;

export declare class ApiError extends Error {
  code: number;
  constructor(message: string, code?: number);
}

export interface NekoClientOptions {
  baseUrl?: string;
  token?: string | null;
  onUnauthorized?: () => void;
  fetchImpl?: typeof fetch;
}

export interface TimelineQuery {
  cursor?: string;
  kind?: "image" | "video";
  fav?: boolean;
  q?: string;
  lib?: string;
  dir?: string;
  person?: string;
  place?: string;
  limit?: number;
}

export declare class NekoClient {
  baseUrl: string;
  token: string | null;
  onUnauthorized: (() => void) | null;
  constructor(opts?: NekoClientOptions);
  url(path: string, query?: Record<string, string | number | boolean | null | undefined>): string;
  thumbUrl(id: string): string;
  originalUrl(id: string): string;
  motionUrl(id: string): string;
  faceUrl(id: string): string;
  downloadUrl(lib: string, path: string): string;
  shareUrl(share: Pick<Share, "path" | "url">): string;
  request<T = unknown>(
    method: string,
    path: string,
    opts?: { query?: Record<string, unknown>; body?: unknown; signal?: AbortSignal; headers?: Record<string, string> },
  ): Promise<T>;
  health(): Promise<HealthStatus>;
  setupStatus(): Promise<SetupStatus>;
  login(username: string, password: string): Promise<LoginReply>;
  logout(): Promise<null>;
  me(): Promise<User>;
  libraries(): Promise<Library[]>;
  listFiles(lib: string, path?: string): Promise<Listing>;
  mkdir(lib: string, path: string): Promise<null>;
  moveFile(lib: string, from: string, to: string): Promise<null>;
  deleteFile(lib: string, path: string, permanent?: boolean): Promise<null>;
  timeline(query?: TimelineQuery): Promise<Timeline>;
  months(): Promise<Month[]>;
  favoriteIds(): Promise<string[]>;
  setFavorite(id: string, on: boolean): Promise<null>;
  deletePhoto(id: string, permanent?: boolean): Promise<null>;
  restorePhoto(id: string): Promise<null>;
  deleted(): Promise<Timeline>;
  places(): Promise<Timeline>;
  collections(): Promise<Collections>;
  memories(): Promise<Memory[]>;
  duplicates(): Promise<Duplicates>;
  search(q: string): Promise<SearchResult>;
  people(): Promise<People>;
  renamePerson(id: string, name: string): Promise<null>;
  hidePerson(id: string, hidden: boolean): Promise<null>;
  mergePerson(id: string, into: string): Promise<null>;
  albums(): Promise<Album[]>;
  album(id: string): Promise<AlbumDetail>;
  createAlbum(name: string): Promise<IdReply>;
  renameAlbum(id: string, name: string): Promise<null>;
  deleteAlbum(id: string): Promise<null>;
  addToAlbum(id: string, ids: string[]): Promise<null>;
  removeFromAlbum(id: string, asset: string): Promise<null>;
  addAlbumMember(id: string, username: string): Promise<null>;
  removeAlbumMember(id: string, user: string): Promise<null>;
  users(): Promise<string[]>;
  shares(): Promise<Share[]>;
  createShare(opts?: { albumId?: string; ids?: string[]; title?: string; days?: number }): Promise<Share>;
  deleteShare(token: string): Promise<null>;
  publicShare(token: string): Promise<PublicShare>;
}

export declare class Marks {
  deleted: Set<string>;
  favs: Set<string>;
  favsLoaded: boolean;
  loadFavs(client: NekoClient): Promise<void>;
  toggleFav(client: NekoClient, id: string): Promise<void>;
}

export declare class Feed {
  assets: Asset[];
  next: string;
  done: boolean;
  loading: boolean;
  error: string | null;
  readonly visible: Asset[];
  constructor(loadPage: (cursor?: string) => Promise<Timeline>, marks?: Marks | null);
  more(): Promise<void>;
  reload(): Promise<void>;
  loadUntil(month: string, maxPages?: number): Promise<number>;
}
