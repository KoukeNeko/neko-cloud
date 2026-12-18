#!/usr/bin/env node
// Generates idiomatic native core files for Android (Kotlin), Apple (Swift),
// Windows (Rust), and Web (JS + TypeScript) from shared/contract.json.
// Zero dependencies. Run `node shared/gen.mjs --check` in CI to verify no drift.

import { readFileSync, writeFileSync, mkdirSync, existsSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const root = resolve(here, "..");
const checkOnly = process.argv.includes("--check");
const contract = JSON.parse(readFileSync(resolve(here, "contract.json"), "utf8"));

const BANNER = "GENERATED FROM shared/contract.json — DO NOT EDIT BY HAND. Run `node shared/gen.mjs`.";

const snake = (s) => s.replace(/([a-z0-9])([A-Z])/g, "$1_$2").toLowerCase();
const upperSnake = (s) => snake(s).toUpperCase();
const paramsOf = (p) => [...p.matchAll(/\{(\w+)\}/g)].map((m) => m[1]);
const escStr = (s) => JSON.stringify(s);
const fmtFloat = (n) => (Number.isInteger(n) ? `${n}.0` : String(n));

function validateContract(c) {
  const modelNames = new Set(c.models.map((m) => m.name));
  const prims = new Set(["string", "bool", "int", "count", "int64", "double"]);
  for (const m of c.models) {
    for (const f of m.fields) {
      const base = f.type.replace(/(\[\])+$/, "");
      if (!prims.has(base) && !modelNames.has(base)) {
        throw new Error(`Unknown type ${f.type} on ${m.name}.${f.name}`);
      }
    }
  }
  const epIds = new Set();
  for (const ep of c.endpoints) {
    if (epIds.has(ep.id)) throw new Error(`Duplicate endpoint id: ${ep.id}`);
    epIds.add(ep.id);
    if (!ep.path.startsWith("/")) throw new Error(`Endpoint path must start with /: ${ep.path}`);
  }
}

validateContract(contract);

// ============================================================================
// 1. Kotlin (Android)
// ============================================================================

function ktType(t) {
  if (t.endsWith("[]")) return `List<${ktType(t.slice(0, -2))}>`;
  switch (t) {
    case "string": return "String";
    case "bool": return "Boolean";
    case "int": return "Int";
    case "count":
    case "int64": return "Long";
    case "double": return "Double";
    default: return t;
  }
}

function ktDefault(f) {
  if (f.nullable) return "null";
  if (f.default === undefined) return null;
  if (Array.isArray(f.default)) return "emptyList()";
  if (typeof f.default === "string") {
    if (f.type === "string") return escStr(f.default);
    return `${f.default}()`;
  }
  if (typeof f.default === "boolean") return String(f.default);
  if (typeof f.default === "number") return f.type === "int64" || f.type === "count" ? `${f.default}L` : String(f.default);
  return null;
}

function genKotlin(c) {
  const r = c.rules;
  const lines = [
    `// ${BANNER}`,
    `@file:Suppress("unused")`,
    ``,
    `package cloud.neko.app`,
    ``,
    `import kotlinx.serialization.Serializable`,
    `import java.time.LocalDate`,
    `import java.time.OffsetDateTime`,
    `import java.time.ZoneId`,
    ``,
    `/** Shared business rules and protocol limits from shared/contract.json. */`,
    `object NekoRules {`,
    `    const val API_PREFIX = ${escStr(c.apiPrefix)}`,
    `    const val DEVICE_NAME_MAX_LEN = ${r.deviceNameMaxLen}`,
    `    const val DEVICE_NAME_FORBIDDEN_CHARS = ${escStr(r.deviceNameForbiddenChars)}`,
    `    const val DEVICE_NAME_FORBIDDEN_PREFIX = ${escStr(r.deviceNameForbiddenPrefix)}`,
    `    const val MOBILE_BACKUP_PREFIX = ${escStr(r.mobileBackupPrefix)}`,
    `    const val DESKTOP_BACKUP_PREFIX = ${escStr(r.desktopBackupPrefix)}`,
    `    const val TRASH_DIR = ${escStr(r.trashDir)}`,
    `    const val DEFAULT_TIMELINE_LIMIT = ${r.defaultTimelineLimit}`,
    `    const val MAX_TIMELINE_LIMIT = ${r.maxTimelineLimit}`,
    `    const val MAX_BACKUP_CHECK_BATCH = ${r.maxBackupCheckBatch}`,
    `    const val MAX_SHARE_ASSETS = ${r.maxShareAssets}`,
    `    const val UPLOAD_CHUNK_BYTES = ${r.uploadChunkBytes}L`,
    `    const val ALBUM_NAME_MAX_LEN = ${r.albumNameMaxLen}`,
    `    const val PERSON_NAME_MAX_LEN = ${r.personNameMaxLen}`,
    `    const val ASPECT_RATIO_MIN = ${fmtFloat(r.aspectRatioMin)}`,
    `    const val ASPECT_RATIO_MAX = ${fmtFloat(r.aspectRatioMax)}`,
    `    const val ASPECT_RATIO_DEFAULT = ${fmtFloat(r.aspectRatioDefault)}`,
    `    val IMAGE_EXTENSIONS: Set<String> = setOf(${r.imageExtensions.map(escStr).join(", ")})`,
    `    val VIDEO_EXTENSIONS: Set<String> = setOf(${r.videoExtensions.map(escStr).join(", ")})`,
    `}`,
    ``,
    `/** Authoritative REST API paths (relative to /api). */`,
    `object ApiPaths {`,
  ];

  const emittedPaths = new Set();
  for (const ep of c.endpoints) {
    const params = paramsOf(ep.path);
    if (params.length === 0) {
      const key = upperSnake(ep.id);
      if (!emittedPaths.has(key)) {
        emittedPaths.add(key);
        lines.push(`    const val ${key} = ${escStr(ep.path)}`);
      }
    } else {
      const sig = params.map((p) => `${p}: String`).join(", ");
      const expr = ep.path.replace(/\{(\w+)\}/g, "$$$1");
      lines.push(`    fun ${ep.id}(${sig}): String = "${expr}"`);
    }
  }
  lines.push(`}`, ``);

  for (const m of c.models) {
    const fieldLines = m.fields.map((f) => {
      const t = ktType(f.type) + (f.nullable ? "?" : "");
      const def = ktDefault(f);
      return `    val ${f.name}: ${t}${def !== null ? ` = ${def}` : ""},`;
    });
    if (m.name === "Asset") {
      lines.push(`@Serializable`, `data class Asset(`, ...fieldLines, `) {`);
      lines.push(`    val name: String get() = path.substringAfterLast('/')`);
      lines.push(`    val folder: String get() = path.substringBeforeLast('/', "")`);
      lines.push(`    val isVideo: Boolean get() = kind == "video"`);
      lines.push(`    val aspect: Double get() = assetAspect(width, height)`);
      lines.push(`    val day: LocalDate? get() = takenAt?.let { runCatching { OffsetDateTime.parse(it).atZoneSameInstant(ZoneId.systemDefault()).toLocalDate() }.getOrNull() }`);
      lines.push(`    val time: OffsetDateTime? get() = takenAt?.let { runCatching { OffsetDateTime.parse(it).atZoneSameInstant(ZoneId.systemDefault()).toOffsetDateTime() }.getOrNull() }`);
      lines.push(`}`, ``);
    } else {
      lines.push(`@Serializable`, `data class ${m.name}(`, ...fieldLines, `)`, ``);
    }
  }

  lines.push(
    `/** True for loopback, RFC1918 private IPs, CGNAT, .local/.lan/.home.arpa, or single-label hostnames. */`,
    `fun isLocalHost(host: String): Boolean {`,
    `    val h = host.trim().lowercase().removePrefix("[").removeSuffix("]")`,
    `    if (h.isEmpty() || h == "localhost" || h == "::1") return true`,
    `    if (h.endsWith(".local") || h.endsWith(".lan") || h.endsWith(".home.arpa")) return true`,
    `    if ('.' !in h && ':' !in h) return true`,
    `    val parts = h.split('.')`,
    `    if (parts.size == 4 && parts.all { it.isNotEmpty() && it.all(Char::isDigit) }) {`,
    `        val a = parts[0].toIntOrNull() ?: return false`,
    `        val b = parts[1].toIntOrNull() ?: return false`,
    `        if (a == 127 || a == 10) return true`,
    `        if (a == 192 && b == 168) return true`,
    `        if (a == 172 && b in 16..31) return true`,
    `        if (a == 100 && b in 64..127) return true`,
    `    }`,
    `    return false`,
    `}`,
    ``,
    `/** "nas.local:8080" -> "http://nas.local:8080", "cloud.example.com" -> "https://cloud.example.com" */`,
    `fun normalizeServer(s: String): String {`,
    `    val t = s.trim().trimEnd('/')`,
    `    if (t.startsWith("http://") || t.startsWith("https://")) return t`,
    `    val auth = t.substringBefore('/')`,
    `    val host = if (auth.startsWith("[")) auth.substring(1, auth.indexOf(']').takeIf { it > 0 } ?: auth.length) else auth.substringBefore(':')`,
    `    return (if (isLocalHost(host)) "http://" else "https://") + t`,
    `}`,
    ``,
    `/** Parses a nekocloud://pair?w=...&l=...&c=... pairing URI. Returns null if invalid. */`,
    `fun parsePairUri(raw: String): PairLink? {`,
    `    val s = raw.trim()`,
    `    val prefix = "nekocloud://pair?"`,
    `    if (!s.startsWith(prefix)) return null`,
    `    val params = mutableMapOf<String, String>()`,
    `    for (part in s.removePrefix(prefix).split('&')) {`,
    `        if (part.isEmpty()) continue`,
    `        val eq = part.indexOf('=')`,
    `        val k = if (eq >= 0) part.substring(0, eq) else part`,
    `        val v = if (eq >= 0) java.net.URLDecoder.decode(part.substring(eq + 1), "UTF-8") else ""`,
    `        params[k] = v.trim()`,
    `    }`,
    `    val code = params["c"].orEmpty()`,
    `    val wan = params["w"].orEmpty().let { if (it.isNotEmpty()) normalizeServer(it) else "" }`,
    `    val lan = params["l"].orEmpty().let { if (it.isNotEmpty()) normalizeServer(it) else "" }`,
    `    if (code.isEmpty() || (wan.isEmpty() && lan.isEmpty())) return null`,
    `    return PairLink(wan = wan, lan = lan, code = code)`,
    `}`,
    ``,
    `/** Same device name validation rule as nekod's validDeviceName. Returns null if valid. */`,
    `fun validateDeviceName(name: String): String? {`,
    `    val n = name.trim()`,
    `    val len = n.codePointCount(0, n.length)`,
    `    return if (n.isEmpty() || len > NekoRules.DEVICE_NAME_MAX_LEN || n.startsWith(NekoRules.DEVICE_NAME_FORBIDDEN_PREFIX) || n.any { it in NekoRules.DEVICE_NAME_FORBIDDEN_CHARS }) {`,
    `        "裝置名稱需為 1 到 64 個字，不能有 / \\\\ : * ? \\" < > | 或以 . 開頭"`,
    `    } else null`,
    `}`,
    ``,
    `/** Default backup folder inside a library, matching nekod's defaultBackupFolder. */`,
    `fun defaultBackupFolder(platform: String, name: String): String =`,
    `    (if (platform == "android" || platform == "ios") NekoRules.MOBILE_BACKUP_PREFIX else NekoRules.DESKTOP_BACKUP_PREFIX) + "/$name"`,
    ``,
    `/** Clamped display aspect ratio (width / height); 4:3 until probed. */`,
    `fun assetAspect(width: Int?, height: Int?): Double =`,
    `    if (width != null && height != null && width > 0 && height > 0) {`,
    `        (width.toDouble() / height.toDouble()).coerceIn(NekoRules.ASPECT_RATIO_MIN, NekoRules.ASPECT_RATIO_MAX)`,
    `    } else NekoRules.ASPECT_RATIO_DEFAULT`,
    ``,
    `fun isMediaFile(name: String): Boolean {`,
    `    val dot = name.lastIndexOf('.')`,
    `    if (dot < 0) return false`,
    `    val ext = name.substring(dot).lowercase()`,
    `    return ext in NekoRules.IMAGE_EXTENSIONS || ext in NekoRules.VIDEO_EXTENSIONS`,
    `}`,
    ``,
    `fun fmtBytes(n: Long): String {`,
    `    val u = listOf("B", "KB", "MB", "GB", "TB")`,
    `    var v = n.toDouble()`,
    `    var i = 0`,
    `    while (v >= 1024 && i < u.size - 1) { v /= 1024; i++ }`,
    `    return if (i == 0) "$n B" else String.format(java.util.Locale.US, "%.1f %s", v, u[i])`,
    `}`,
    ``,
    `fun fmtDuration(ms: Long?): String {`,
    `    val t = (ms ?: 0L) / 1000L`,
    `    return "%d:%02d".format(java.util.Locale.US, t / 60, t % 60)`,
    `}`,
    ``,
  );

  return lines.join("\n");
}

// ============================================================================
// 2. Swift (Apple: iOS / iPadOS / macOS)
// ============================================================================

function swType(t) {
  if (t.endsWith("[]")) return `[${swType(t.slice(0, -2))}]`;
  switch (t) {
    case "string": return "String";
    case "bool": return "Bool";
    case "int":
    case "count": return "Int";
    case "int64": return "Int64";
    case "double": return "Double";
    default: return t;
  }
}

function swDefault(f, isOpt) {
  if (isOpt) return "nil";
  if (f.default === undefined) return null;
  if (Array.isArray(f.default)) return "[]";
  if (typeof f.default === "string") {
    if (f.type === "string") return escStr(f.default);
    return `${f.default}()`;
  }
  if (typeof f.default === "boolean") return String(f.default);
  if (typeof f.default === "number") return String(f.default);
  return null;
}

function genSwift(c) {
  const r = c.rules;
  const lines = [
    `// ${BANNER}`,
    `import Foundation`,
    ``,
    `/** Shared business rules and protocol limits from shared/contract.json. */`,
    `enum NekoRules {`,
    `    nonisolated static let apiPrefix = ${escStr(c.apiPrefix)}`,
    `    nonisolated static let deviceNameMaxLen = ${r.deviceNameMaxLen}`,
    `    nonisolated static let deviceNameForbiddenChars = ${escStr(r.deviceNameForbiddenChars)}`,
    `    nonisolated static let deviceNameForbiddenPrefix = ${escStr(r.deviceNameForbiddenPrefix)}`,
    `    nonisolated static let mobileBackupPrefix = ${escStr(r.mobileBackupPrefix)}`,
    `    nonisolated static let desktopBackupPrefix = ${escStr(r.desktopBackupPrefix)}`,
    `    nonisolated static let trashDir = ${escStr(r.trashDir)}`,
    `    nonisolated static let defaultTimelineLimit = ${r.defaultTimelineLimit}`,
    `    nonisolated static let maxTimelineLimit = ${r.maxTimelineLimit}`,
    `    nonisolated static let maxBackupCheckBatch = ${r.maxBackupCheckBatch}`,
    `    nonisolated static let maxShareAssets = ${r.maxShareAssets}`,
    `    nonisolated static let uploadChunkBytes: Int64 = ${r.uploadChunkBytes}`,
    `    nonisolated static let albumNameMaxLen = ${r.albumNameMaxLen}`,
    `    nonisolated static let personNameMaxLen = ${r.personNameMaxLen}`,
    `    nonisolated static let aspectRatioMin: Double = ${fmtFloat(r.aspectRatioMin)}`,
    `    nonisolated static let aspectRatioMax: Double = ${fmtFloat(r.aspectRatioMax)}`,
    `    nonisolated static let aspectRatioDefault: Double = ${fmtFloat(r.aspectRatioDefault)}`,
    `    nonisolated static let imageExtensions: Set<String> = [${r.imageExtensions.map(escStr).join(", ")}]`,
    `    nonisolated static let videoExtensions: Set<String> = [${r.videoExtensions.map(escStr).join(", ")}]`,
    `}`,
    ``,
    `/** Authoritative REST API paths (relative to /api). */`,
    `enum ApiPaths {`,
  ];

  for (const ep of c.endpoints) {
    const params = paramsOf(ep.path);
    if (params.length === 0) {
      lines.push(`    nonisolated static let ${ep.id} = ${escStr(ep.path)}`);
    } else {
      const sig = params.map((p) => `_ ${p}: String`).join(", ");
      const expr = ep.path.replace(/\{(\w+)\}/g, "\\($1)");
      lines.push(`    nonisolated static func ${ep.id}(${sig}) -> String { "${expr}" }`);
    }
  }
  lines.push(`}`, ``);

  for (const m of c.models) {
    const protos = ["Codable", "Sendable", "Hashable"];
    if (m.identifiable) protos.push("Identifiable");
    // nonisolated: plain data, so the app can decode replies off the main actor.
    lines.push(`nonisolated struct ${m.name}: ${protos.join(", ")} {`);
    for (const f of m.fields) {
      const isOpt = Boolean(f.nullable || f.wireOptional);
      const t = swType(f.type) + (isOpt ? "?" : "");
      const def = swDefault(f, isOpt);
      const kw = (isOpt || def !== null) ? "var" : "let";
      // Use `var` when a default exists so memberwise init keeps default args and zero-arg init works for SmartCollection/Collections.
      const decl = def !== null ? `    ${kw} ${f.name}: ${t} = ${def}` : `    let ${f.name}: ${t}`;
      lines.push(decl);
    }
    if (m.identifiable && m.identifiable !== "id") {
      lines.push(`    var id: String { ${m.identifiable} }`);
    }
    if (m.name === "Asset") {
      lines.push(
        ``,
        `    var name: String { path.split(separator: "/").last.map(String.init) ?? path }`,
        `    var folder: String { path.contains("/") ? String(path[..<path.lastIndex(of: "/")!]) : "" }`,
        `    var isVideo: Bool { kind == "video" }`,
        `    var aspect: Double { assetAspect(width: width, height: height) }`,
        `    var date: Date? { takenAt.flatMap(parseDate) }`,
        `    var day: Date? { date.map { Calendar.current.startOfDay(for: $0) } }`,
      );
    }
    lines.push(`}`, ``);
  }

  lines.push(
    `// Built once: ISO8601DateFormatter is thread-safe, and making one per call dominated sorting long lists.`,
    `nonisolated(unsafe) private let isoFractional: ISO8601DateFormatter = {`,
    `    let f = ISO8601DateFormatter()`,
    `    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]`,
    `    return f`,
    `}()`,
    `nonisolated(unsafe) private let isoPlain = ISO8601DateFormatter()`,
    ``,
    `nonisolated func parseDate(_ s: String) -> Date? {`,
    `    isoFractional.date(from: s) ?? isoPlain.date(from: s)`,
    `}`,
    ``,
    `/** True for loopback, RFC1918 private IPs, CGNAT, .local/.lan/.home.arpa, or single-label hostnames. */`,
    `nonisolated func isLocalHost(_ host: String) -> Bool {`,
    `    var h = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()`,
    `    if h.hasPrefix("[") { h.removeFirst() }`,
    `    if h.hasSuffix("]") { h.removeLast() }`,
    `    if h.isEmpty || h == "localhost" || h == "::1" { return true }`,
    `    if h.hasSuffix(".local") || h.hasSuffix(".lan") || h.hasSuffix(".home.arpa") { return true }`,
    `    if !h.contains(".") && !h.contains(":") { return true }`,
    `    let parts = h.split(separator: ".")`,
    `    if parts.count == 4, let a = Int(parts[0]), let b = Int(parts[1]), Int(parts[2]) != nil, Int(parts[3]) != nil {`,
    `        if a == 127 || a == 10 { return true }`,
    `        if a == 192 && b == 168 { return true }`,
    `        if a == 172 && (16...31).contains(b) { return true }`,
    `        if a == 100 && (64...127).contains(b) { return true }`,
    `    }`,
    `    return false`,
    `}`,
    ``,
    `/** "nas.local:8080" -> "http://nas.local:8080", "cloud.example.com" -> "https://cloud.example.com" */`,
    `nonisolated func normalizeServer(_ s: String) -> String {`,
    `    var t = s.trimmingCharacters(in: .whitespacesAndNewlines)`,
    `    while t.hasSuffix("/") { t.removeLast() }`,
    `    if t.hasPrefix("http://") || t.hasPrefix("https://") { return t }`,
    `    let auth = String(t.split(separator: "/", maxSplits: 1).first ?? "")`,
    `    let host: String`,
    `    if auth.hasPrefix("["), let end = auth.firstIndex(of: "]") {`,
    `        host = String(auth[auth.index(after: auth.startIndex)..<end])`,
    `    } else {`,
    `        host = String(auth.split(separator: ":", maxSplits: 1).first ?? "")`,
    `    }`,
    `    return (isLocalHost(host) ? "http://" : "https://") + t`,
    `}`,
    ``,
    `/** Parses a nekocloud://pair?w=...&l=...&c=... pairing URI. Returns nil if invalid. */`,
    `nonisolated func parsePairUri(_ raw: String) -> PairLink? {`,
    `    let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)`,
    `    guard s.hasPrefix("nekocloud://pair?"), let comps = URLComponents(string: s) else { return nil }`,
    `    let items = Dictionary(uniqueKeysWithValues: (comps.queryItems ?? []).map { ($0.name, ($0.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) })`,
    `    let code = items["c"] ?? ""`,
    `    let wan = (items["w"] ?? "").isEmpty ? "" : normalizeServer(items["w"]!)`,
    `    let lan = (items["l"] ?? "").isEmpty ? "" : normalizeServer(items["l"]!)`,
    `    guard !code.isEmpty && (!wan.isEmpty || !lan.isEmpty) else { return nil }`,
    `    return PairLink(wan: wan, lan: lan, code: code)`,
    `}`,
    ``,
    `/** Same device name validation rule as nekod's validDeviceName. Returns nil if valid. */`,
    `nonisolated func validateDeviceName(_ name: String) -> String? {`,
    `    let n = name.trimmingCharacters(in: .whitespacesAndNewlines)`,
    `    let forbidden = CharacterSet(charactersIn: NekoRules.deviceNameForbiddenChars)`,
    `    if n.isEmpty || n.unicodeScalars.count > NekoRules.deviceNameMaxLen || n.hasPrefix(NekoRules.deviceNameForbiddenPrefix) || n.unicodeScalars.contains(where: { forbidden.contains($0) }) {`,
    `        return "裝置名稱須為 1 到 64 個字元，不能包含 / \\\\ : * ? \\" < > |，也不能以 . 開頭。"`,
    `    }`,
    `    return nil`,
    `}`,
    ``,
    `/** Default backup folder inside a library, matching nekod's defaultBackupFolder. */`,
    `nonisolated func defaultBackupFolder(platform: String, name: String) -> String {`,
    `    let prefix = (platform == "android" || platform == "ios") ? NekoRules.mobileBackupPrefix : NekoRules.desktopBackupPrefix`,
    `    return "\\(prefix)/\\(name)"`,
    `}`,
    ``,
    `/** Clamped display aspect ratio (width / height); 4:3 until probed. */`,
    `nonisolated func assetAspect(width: Int?, height: Int?) -> Double {`,
    `    if let w = width, let h = height, w > 0, h > 0 {`,
    `        return min(max(Double(w) / Double(h), NekoRules.aspectRatioMin), NekoRules.aspectRatioMax)`,
    `    }`,
    `    return NekoRules.aspectRatioDefault`,
    `}`,
    ``,
    `nonisolated func isMediaFile(_ name: String) -> Bool {`,
    `    guard let dot = name.lastIndex(of: ".") else { return false }`,
    `    let ext = String(name[dot...]).lowercased()`,
    `    return NekoRules.imageExtensions.contains(ext) || NekoRules.videoExtensions.contains(ext)`,
    `}`,
    ``,
    `nonisolated func fmtBytes(_ n: Int64) -> String {`,
    `    let u = ["B", "KB", "MB", "GB", "TB"]`,
    `    var v = Double(n); var i = 0`,
    `    while v >= 1024 && i < u.count - 1 { v /= 1024; i += 1 }`,
    `    return i == 0 ? "\\(n) B" : String(format: "%.1f %@", v, u[i])`,
    `}`,
    ``,
    `nonisolated func fmtDuration(_ ms: Int64?) -> String {`,
    `    let t = (ms ?? 0) / 1000`,
    `    return String(format: "%d:%02d", t / 60, t % 60)`,
    `}`,
    ``,
  );

  return lines.join("\n");
}

// ============================================================================
// 3. Rust (Windows — and ready for future core crate reuse)
// ============================================================================

function rsType(t) {
  if (t.endsWith("[]")) return `Vec<${rsType(t.slice(0, -2))}>`;
  switch (t) {
    case "string": return "String";
    case "bool": return "bool";
    case "int": return "u32";
    case "count":
    case "int64": return "u64";
    case "double": return "f64";
    default: return t;
  }
}

function genRust(c) {
  const r = c.rules;
  const lines = [
    `//! ${BANNER}`,
    ``,
    `#![allow(dead_code)]`,
    ``,
    `use serde::{Deserialize, Deserializer, Serialize};`,
    ``,
    `/// Treats JSON \`null\` as \`T::default()\` so omitted or null Go slices/fields never fail to decode.`,
    `fn null_as_default<'de, D, T>(d: D) -> Result<T, D::Error>`,
    `where`,
    `    D: Deserializer<'de>,`,
    `    T: Default + Deserialize<'de>,`,
    `{`,
    `    Ok(Option::<T>::deserialize(d)?.unwrap_or_default())`,
    `}`,
    ``,
    `/// Shared business rules and protocol limits from shared/contract.json.`,
    `pub mod rules {`,
    `    pub const API_PREFIX: &str = ${escStr(c.apiPrefix)};`,
    `    pub const DEVICE_NAME_MAX_LEN: usize = ${r.deviceNameMaxLen};`,
    `    pub const DEVICE_NAME_FORBIDDEN_CHARS: &str = ${escStr(r.deviceNameForbiddenChars)};`,
    `    pub const DEVICE_NAME_FORBIDDEN_PREFIX: &str = ${escStr(r.deviceNameForbiddenPrefix)};`,
    `    pub const MOBILE_BACKUP_PREFIX: &str = ${escStr(r.mobileBackupPrefix)};`,
    `    pub const DESKTOP_BACKUP_PREFIX: &str = ${escStr(r.desktopBackupPrefix)};`,
    `    pub const TRASH_DIR: &str = ${escStr(r.trashDir)};`,
    `    pub const DEFAULT_TIMELINE_LIMIT: usize = ${r.defaultTimelineLimit};`,
    `    pub const MAX_TIMELINE_LIMIT: usize = ${r.maxTimelineLimit};`,
    `    pub const MAX_BACKUP_CHECK_BATCH: usize = ${r.maxBackupCheckBatch};`,
    `    pub const MAX_SHARE_ASSETS: usize = ${r.maxShareAssets};`,
    `    pub const UPLOAD_CHUNK_BYTES: u64 = ${r.uploadChunkBytes};`,
    `    pub const ALBUM_NAME_MAX_LEN: usize = ${r.albumNameMaxLen};`,
    `    pub const PERSON_NAME_MAX_LEN: usize = ${r.personNameMaxLen};`,
    `    pub const ASPECT_RATIO_MIN: f64 = ${fmtFloat(r.aspectRatioMin)};`,
    `    pub const ASPECT_RATIO_MAX: f64 = ${fmtFloat(r.aspectRatioMax)};`,
    `    pub const ASPECT_RATIO_DEFAULT: f64 = ${fmtFloat(r.aspectRatioDefault)};`,
    `    pub const IMAGE_EXTENSIONS: &[&str] = &[${r.imageExtensions.map(escStr).join(", ")}];`,
    `    pub const VIDEO_EXTENSIONS: &[&str] = &[${r.videoExtensions.map(escStr).join(", ")}];`,
    `}`,
    ``,
    `/// Authoritative REST API paths (relative to /api).`,
    `pub mod paths {`,
  ];

  for (const ep of c.endpoints) {
    const params = paramsOf(ep.path);
    if (params.length === 0) {
      lines.push(`    pub const ${upperSnake(ep.id)}: &str = ${escStr(ep.path)};`);
    } else {
      const sig = params.map((p) => `${p}: &str`).join(", ");
      lines.push(`    pub fn ${snake(ep.id)}(${sig}) -> String { format!(${escStr(ep.path)}) }`);
    }
  }
  lines.push(`}`, ``);

  for (const m of c.models) {
    lines.push(`#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]`);
    lines.push(`#[serde(rename_all = "camelCase")]`);
    lines.push(`pub struct ${m.name} {`);
    for (const f of m.fields) {
      const fieldName = snake(f.name);
      const t = f.nullable ? `Option<${rsType(f.type)}>` : rsType(f.type);
      const needsDefault = Boolean(f.nullable || f.wireOptional || f.default !== undefined);
      if (f.wireOptional && !f.nullable) {
        lines.push(`    #[serde(default, deserialize_with = "null_as_default")]`);
      } else if (needsDefault) {
        if (f.default === true) {
          lines.push(`    #[serde(default = "default_true")]`);
        } else {
          lines.push(`    #[serde(default)]`);
        }
      }
      lines.push(`    pub ${fieldName}: ${t},`);
    }
    lines.push(`}`, ``);
  }

  lines.push(
    `fn default_true() -> bool { true }`,
    ``,
    `impl Asset {`,
    `    pub fn name(&self) -> &str {`,
    `        self.path.rsplit('/').next().unwrap_or(&self.path)`,
    `    }`,
    `    pub fn folder(&self) -> &str {`,
    `        self.path.rsplit_once('/').map(|(d, _)| d).unwrap_or("")`,
    `    }`,
    `    pub fn is_video(&self) -> bool {`,
    `        self.kind == "video"`,
    `    }`,
    `    /// Display aspect ratio (width / height); 4:3 until the server has probed the file.`,
    `    pub fn aspect(&self) -> f64 {`,
    `        asset_aspect(self.width, self.height)`,
    `    }`,
    `}`,
    ``,
    `/// True for loopback, RFC1918 private IPs, CGNAT, .local/.lan/.home.arpa, or single-label hostnames.`,
    `pub fn is_local_host(host: &str) -> bool {`,
    `    let h = host.trim().to_ascii_lowercase();`,
    `    let h = h.trim_start_matches('[').trim_end_matches(']');`,
    `    if h.is_empty() || h == "localhost" || h == "::1" {`,
    `        return true;`,
    `    }`,
    `    if h.ends_with(".local") || h.ends_with(".lan") || h.ends_with(".home.arpa") {`,
    `        return true;`,
    `    }`,
    `    if !h.contains('.') && !h.contains(':') {`,
    `        return true;`,
    `    }`,
    `    let parts: Vec<&str> = h.split('.').collect();`,
    `    if parts.len() == 4 {`,
    `        if let (Ok(a), Ok(b), Ok(_), Ok(_)) = (parts[0].parse::<u8>(), parts[1].parse::<u8>(), parts[2].parse::<u8>(), parts[3].parse::<u8>()) {`,
    `            if a == 127 || a == 10 || (a == 192 && b == 168) || (a == 172 && (16..=31).contains(&b)) || (a == 100 && (64..=127).contains(&b)) {`,
    `                return true;`,
    `            }`,
    `        }`,
    `    }`,
    `    false`,
    `}`,
    ``,
    `/// "nas.local:8080" -> "http://nas.local:8080", "cloud.example.com" -> "https://cloud.example.com"`,
    `pub fn normalize_server(s: &str) -> String {`,
    `    let s = s.trim().trim_end_matches('/');`,
    `    if s.starts_with("http://") || s.starts_with("https://") {`,
    `        return s.to_string();`,
    `    }`,
    `    let auth = s.split('/').next().unwrap_or("");`,
    `    let host = if let Some(rest) = auth.strip_prefix('[') {`,
    `        rest.split(']').next().unwrap_or(rest)`,
    `    } else {`,
    `        auth.split(':').next().unwrap_or(auth)`,
    `    };`,
    `    if is_local_host(host) { format!("http://{s}") } else { format!("https://{s}") }`,
    `}`,
    ``,
    `fn pct_decode(s: &str) -> String {`,
    `    let b = s.as_bytes();`,
    `    let mut out = Vec::with_capacity(b.len());`,
    `    let mut i = 0;`,
    `    while i < b.len() {`,
    `        if b[i] == b'%' && i + 2 < b.len() {`,
    `            if let Ok(v) = u8::from_str_radix(&s[i + 1..i + 3], 16) {`,
    `                out.push(v);`,
    `                i += 3;`,
    `                continue;`,
    `            }`,
    `        } else if b[i] == b'+' {`,
    `            out.push(b' ');`,
    `            i += 1;`,
    `            continue;`,
    `        }`,
    `        out.push(b[i]);`,
    `        i += 1;`,
    `    }`,
    `    String::from_utf8_lossy(&out).into_owned()`,
    `}`,
    ``,
    `/// Parses a nekocloud://pair?w=...&l=...&c=... pairing URI. Returns None if invalid.`,
    `pub fn parse_pair_uri(raw: &str) -> Option<PairLink> {`,
    `    let s = raw.trim();`,
    `    let q = s.strip_prefix("nekocloud://pair?")?;`,
    `    let (mut wan, mut lan, mut code) = (String::new(), String::new(), String::new());`,
    `    for part in q.split('&') {`,
    `        if let Some((k, v)) = part.split_once('=') {`,
    `            let val = pct_decode(v).trim().to_string();`,
    `            match k {`,
    `                "w" if !val.is_empty() => wan = normalize_server(&val),`,
    `                "l" if !val.is_empty() => lan = normalize_server(&val),`,
    `                "c" => code = val,`,
    `                _ => {}`,
    `            }`,
    `        }`,
    `    }`,
    `    if code.is_empty() || (wan.is_empty() && lan.is_empty()) { return None; }`,
    `    Some(PairLink { wan, lan, code })`,
    `}`,
    ``,
    `/// Same device name validation rule as nekod's validDeviceName. Returns None if valid.`,
    `pub fn validate_device_name(name: &str) -> Option<&'static str> {`,
    `    let n = name.trim();`,
    `    if n.is_empty()`,
    `        || n.chars().count() > rules::DEVICE_NAME_MAX_LEN`,
    `        || n.starts_with(rules::DEVICE_NAME_FORBIDDEN_PREFIX)`,
    `        || n.chars().any(|c| rules::DEVICE_NAME_FORBIDDEN_CHARS.contains(c))`,
    `    {`,
    `        Some("裝置名稱需為 1 到 64 個字，不能有 / \\\\ : * ? \\" < > | 或以 . 開頭")`,
    `    } else {`,
    `        None`,
    `    }`,
    `}`,
    ``,
    `/// Default backup folder inside a library, matching nekod's defaultBackupFolder.`,
    `pub fn default_backup_folder(platform: &str, name: &str) -> String {`,
    `    let prefix = if platform == "android" || platform == "ios" {`,
    `        rules::MOBILE_BACKUP_PREFIX`,
    `    } else {`,
    `        rules::DESKTOP_BACKUP_PREFIX`,
    `    };`,
    `    format!("{prefix}/{name}")`,
    `}`,
    ``,
    `/// Clamped display aspect ratio (width / height); 4:3 until probed.`,
    `pub fn asset_aspect(width: Option<u32>, height: Option<u32>) -> f64 {`,
    `    match (width, height) {`,
    `        (Some(w), Some(h)) if w > 0 && h > 0 => (w as f64 / h as f64).clamp(rules::ASPECT_RATIO_MIN, rules::ASPECT_RATIO_MAX),`,
    `        _ => rules::ASPECT_RATIO_DEFAULT,`,
    `    }`,
    `}`,
    ``,
    `pub fn is_media_file(name: &str) -> bool {`,
    `    let Some(dot) = name.rfind('.') else { return false };`,
    `    let ext = name[dot..].to_ascii_lowercase();`,
    `    rules::IMAGE_EXTENSIONS.contains(&ext.as_str()) || rules::VIDEO_EXTENSIONS.contains(&ext.as_str())`,
    `}`,
    ``,
    `pub fn fmt_bytes(n: u64) -> String {`,
    `    const U: [&str; 5] = ["B", "KB", "MB", "GB", "TB"];`,
    `    let mut v = n as f64;`,
    `    let mut i = 0;`,
    `    while v >= 1024.0 && i < U.len() - 1 {`,
    `        v /= 1024.0;`,
    `        i += 1;`,
    `    }`,
    `    if i == 0 { format!("{n} B") } else { format!("{v:.1} {}", U[i]) }`,
    `}`,
    ``,
    `pub fn fmt_duration(ms: Option<u64>) -> String {`,
    `    let t = ms.unwrap_or(0) / 1000;`,
    `    format!("{}:{:02}", t / 60, t % 60)`,
    `}`,
    ``,
  );

  return lines.join("\n");
}

// ============================================================================
// 4. Web (ES Module + TypeScript definitions)
// ============================================================================

function tsType(t) {
  if (t.endsWith("[]")) return `${tsType(t.slice(0, -2))}[]`;
  switch (t) {
    case "string": return "string";
    case "bool": return "boolean";
    case "int":
    case "count":
    case "int64":
    case "double": return "number";
    default: return t;
  }
}

function genWebContractJs(c) {
  const r = c.rules;
  const lines = [
    `// ${BANNER}`,
    ``,
    `export const API_PREFIX = ${escStr(c.apiPrefix)};`,
    ``,
    `export const NekoRules = Object.freeze({`,
    `  apiPrefix: ${escStr(c.apiPrefix)},`,
    `  deviceNameMaxLen: ${r.deviceNameMaxLen},`,
    `  deviceNameForbiddenChars: ${escStr(r.deviceNameForbiddenChars)},`,
    `  deviceNameForbiddenPrefix: ${escStr(r.deviceNameForbiddenPrefix)},`,
    `  mobileBackupPrefix: ${escStr(r.mobileBackupPrefix)},`,
    `  desktopBackupPrefix: ${escStr(r.desktopBackupPrefix)},`,
    `  trashDir: ${escStr(r.trashDir)},`,
    `  defaultTimelineLimit: ${r.defaultTimelineLimit},`,
    `  maxTimelineLimit: ${r.maxTimelineLimit},`,
    `  maxBackupCheckBatch: ${r.maxBackupCheckBatch},`,
    `  maxShareAssets: ${r.maxShareAssets},`,
    `  uploadChunkBytes: ${r.uploadChunkBytes},`,
    `  albumNameMaxLen: ${r.albumNameMaxLen},`,
    `  personNameMaxLen: ${r.personNameMaxLen},`,
    `  aspectRatioMin: ${r.aspectRatioMin},`,
    `  aspectRatioMax: ${r.aspectRatioMax},`,
    `  aspectRatioDefault: ${r.aspectRatioDefault},`,
    `  imageExtensions: new Set(${JSON.stringify(r.imageExtensions)}),`,
    `  videoExtensions: new Set(${JSON.stringify(r.videoExtensions)}),`,
    `});`,
    ``,
    `export const ApiPaths = Object.freeze({`,
  ];

  for (const ep of c.endpoints) {
    const params = paramsOf(ep.path);
    if (params.length === 0) {
      lines.push(`  ${ep.id}: ${escStr(ep.path)},`);
    } else {
      const sig = params.join(", ");
      const expr = ep.path.replace(/\{(\w+)\}/g, "${encodeURIComponent($1)}");
      lines.push(`  ${ep.id}: (${sig}) => \`${expr}\`,`);
    }
  }
  lines.push(`});`, ``);
  return lines.join("\n");
}

function genWebContractDts(c) {
  const lines = [
    `// ${BANNER}`,
    ``,
    `export declare const API_PREFIX: string;`,
    ``,
    `export declare const NekoRules: Readonly<{`,
    `  apiPrefix: string;`,
    `  deviceNameMaxLen: number;`,
    `  deviceNameForbiddenChars: string;`,
    `  deviceNameForbiddenPrefix: string;`,
    `  mobileBackupPrefix: string;`,
    `  desktopBackupPrefix: string;`,
    `  trashDir: string;`,
    `  defaultTimelineLimit: number;`,
    `  maxTimelineLimit: number;`,
    `  maxBackupCheckBatch: number;`,
    `  maxShareAssets: number;`,
    `  uploadChunkBytes: number;`,
    `  albumNameMaxLen: number;`,
    `  personNameMaxLen: number;`,
    `  aspectRatioMin: number;`,
    `  aspectRatioMax: number;`,
    `  aspectRatioDefault: number;`,
    `  imageExtensions: ReadonlySet<string>;`,
    `  videoExtensions: ReadonlySet<string>;`,
    `}>;`,
    ``,
    `export declare const ApiPaths: Readonly<{`,
  ];
  for (const ep of c.endpoints) {
    const params = paramsOf(ep.path);
    if (params.length === 0) {
      lines.push(`  ${ep.id}: string;`);
    } else {
      const sig = params.map((p) => `${p}: string`).join(", ");
      lines.push(`  ${ep.id}: (${sig}) => string;`);
    }
  }
  lines.push(`}>;`, ``);

  for (const m of c.models) {
    lines.push(`export interface ${m.name} {`);
    for (const f of m.fields) {
      const opt = (f.nullable || f.wireOptional) ? "?" : "";
      const nul = f.nullable ? " | null" : "";
      lines.push(`  ${f.name}${opt}: ${tsType(f.type)}${nul};`);
    }
    lines.push(`}`, ``);
  }
  return lines.join("\n");
}

// ============================================================================
// Emit / Check
// ============================================================================

const outputs = [
  { rel: "android/app/src/main/java/cloud/neko/app/NekoCore.kt", content: genKotlin(contract) },
  { rel: "apple/NekoCloud/NekoCore.swift", content: genSwift(contract) },
  { rel: "windows/src/neko_core.rs", content: genRust(contract) },
  { rel: "linux/src/neko_core.rs", content: genRust(contract) },
  { rel: "shared/web/contract.js", content: genWebContractJs(contract) },
  { rel: "shared/web/contract.d.ts", content: genWebContractDts(contract) },
  { rel: "server/web/contract.js", content: genWebContractJs(contract) }, // the embedded web app imports it
];

let drifted = false;
for (const out of outputs) {
  const abs = resolve(root, out.rel);
  const existing = existsSync(abs) ? readFileSync(abs, "utf8").replace(/\r\n/g, "\n") : null;
  if (checkOnly) {
    if (existing !== out.content) {
      console.error(`DRIFT: ${out.rel} is out of date. Run: node shared/gen.mjs`);
      drifted = true;
    }
  } else {
    mkdirSync(dirname(abs), { recursive: true });
    if (existing !== out.content) {
      writeFileSync(abs, out.content, "utf8");
      console.log(`wrote ${out.rel}`);
    } else {
      console.log(`up-to-date ${out.rel}`);
    }
  }
}

if (checkOnly) {
  if (drifted) process.exit(1);
  console.log(`OK: all ${outputs.length} generated core files match shared/contract.json`);
}
