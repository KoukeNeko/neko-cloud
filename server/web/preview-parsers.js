// Pure file-classification, encoding, and document/data parsers (no DOM required).
// Shared by preview.js in the browser and unit tests in server/webtest/.

export const NATIVE_IMAGE_EXTS = new Set([
  ".jpg", ".jpeg", ".png", ".gif", ".webp", ".avif", ".bmp", ".ico", ".apng",
]);

export const TRANSCODE_IMAGE_EXTS = new Set([
  ".heic", ".heif", ".tif", ".tiff", ".dng", ".arw", ".cr2", ".cr3", ".nef", ".raf",
  ".tga", ".exr", ".jp2", ".jxl", ".wbmp", ".psd",
]);

export const NATIVE_VIDEO_EXTS = new Set([".mp4", ".m4v", ".mov", ".webm", ".ogv"]);

export const TRANSCODE_VIDEO_EXTS = new Set([
  ".mkv", ".avi", ".wmv", ".flv", ".ts", ".mts", ".m2ts", ".3gp", ".mpg", ".mpeg", ".vob", ".rmvb",
]);

export const NATIVE_AUDIO_EXTS = new Set([".mp3", ".m4a", ".aac", ".flac", ".wav", ".ogg", ".oga", ".opus"]);

export const TRANSCODE_AUDIO_EXTS = new Set([
  ".wma", ".aif", ".aiff", ".dsf", ".ape", ".wv", ".mka", ".amr", ".ra", ".alac", ".ac3", ".dts",
]);

export const ARCHIVE_EXTS = new Set([
  ".zip", ".jar", ".apk", ".ipa", ".cbz", ".tar", ".tgz", ".gz", ".bz2", ".tbz2",
]);

export const FONT_EXTS = new Set([".ttf", ".otf", ".woff", ".woff2"]);

export const MODEL3D_EXTS = new Set([".stl", ".obj"]);

export const SPREADSHEET_EXTS = new Set([".xlsx", ".xlsm", ".xlsb", ".xls", ".ods", ".fods", ".dbf"]);

export const CODE_LANG_BY_EXT = {
  ".js": "javascript", ".mjs": "javascript", ".cjs": "javascript",
  ".jsx": "javascript", ".ts": "typescript", ".tsx": "typescript",
  ".py": "python", ".pyw": "python", ".go": "go", ".rs": "rust",
  ".java": "java", ".kt": "kotlin", ".kts": "kotlin", ".swift": "swift",
  ".c": "c", ".h": "c", ".cpp": "cpp", ".cc": "cpp", ".cxx": "cpp", ".hpp": "cpp",
  ".cs": "csharp", ".php": "php", ".rb": "ruby", ".lua": "lua",
  ".r": "r", ".scala": "scala", ".dart": "dart",
  ".sh": "bash", ".bash": "bash", ".zsh": "bash", ".fish": "bash",
  ".ps1": "powershell", ".bat": "dos", ".cmd": "dos",
  ".sql": "sql", ".css": "css", ".scss": "scss", ".sass": "scss", ".less": "less",
  ".html": "xml", ".htm": "xml", ".xhtml": "xml", ".xml": "xml", ".svg": "xml", ".plist": "xml", ".xsl": "xml",
  ".yaml": "yaml", ".yml": "yaml", ".toml": "ini", ".ini": "ini", ".conf": "ini", ".cfg": "ini", ".env": "ini", ".properties": "properties",
  ".json": "json", ".jsonl": "json", ".geojson": "json", ".json5": "json",
  ".md": "markdown", ".markdown": "markdown", ".mdx": "markdown",
  ".diff": "diff", ".patch": "diff", ".graphql": "graphql", ".gql": "graphql",
  ".proto": "protobuf", ".tex": "latex", ".bib": "latex",
  ".dockerfile": "dockerfile",
};

export const PLAIN_TEXT_EXTS = new Set([
  ".txt", ".log", ".srt", ".vtt", ".ass", ".ssa", ".lrc", ".nfo", ".cue", ".m3u", ".m3u8",
  ".gitignore", ".gitattributes", ".dockerignore", ".editorconfig", ".npmrc",
]);

export const EXTENSIONLESS_TEXT_NAMES = new Set([
  "readme", "license", "licence", "changelog", "authors", "contributing",
  "makefile", "dockerfile", "procfile", "gemfile", "rakefile", "vagrantfile",
  ".gitignore", ".gitattributes", ".dockerignore", ".editorconfig", ".env",
]);

export function extOfName(name = "") {
  const base = String(name).split("/").pop() || "";
  const i = base.lastIndexOf(".");
  return i > 0 ? base.slice(i).toLowerCase() : "";
}

export function stemOfName(name = "") {
  const base = String(name).split("/").pop() || "";
  const i = base.lastIndexOf(".");
  return i > 0 ? base.slice(0, i) : base;
}

export function classifyFile(name = "", opts = {}) {
  const low = String(name).toLowerCase();
  const base = low.split("/").pop() || "";
  const ext = extOfName(low);

  if (low.endsWith(".tar.gz") || low.endsWith(".tar.bz2") || ARCHIVE_EXTS.has(ext)) {
    return { category: "archive", mode: "archive", ext };
  }
  if (ext === ".7z" || ext === ".rar" || ext === ".xz") {
    return { category: "archive", mode: "archive-unsupported", ext };
  }
  if (ext === ".pdf") return { category: "pdf", mode: "pdf", ext };
  if (ext === ".svg") return { category: "image", mode: "svg", ext, lang: "xml" };
  if (NATIVE_IMAGE_EXTS.has(ext)) return { category: "image", mode: "image-native", ext };
  if (TRANSCODE_IMAGE_EXTS.has(ext)) return { category: "image", mode: "image-transcode", ext };
  if (NATIVE_VIDEO_EXTS.has(ext)) return { category: "video", mode: "video-native", ext };
  if (TRANSCODE_VIDEO_EXTS.has(ext)) return { category: "video", mode: "video-transcode", ext };
  if (NATIVE_AUDIO_EXTS.has(ext)) return { category: "audio", mode: "audio-native", ext };
  if (TRANSCODE_AUDIO_EXTS.has(ext)) return { category: "audio", mode: "audio-transcode", ext };
  if (ext === ".docx") return { category: "doc", mode: "docx", ext };
  if (ext === ".odt") return { category: "doc", mode: "odt", ext };
  if (ext === ".rtf") return { category: "doc", mode: "rtf", ext };
  if (ext === ".pages") return { category: "doc", mode: "iwork", ext };
  if (ext === ".doc" || ext === ".wps") return { category: "doc", mode: "doc-legacy", ext };
  if (SPREADSHEET_EXTS.has(ext)) return { category: "sheet", mode: "sheet", ext };
  if (ext === ".csv" || ext === ".tsv") return { category: "sheet", mode: "csv", ext };
  if (ext === ".numbers") return { category: "sheet", mode: "iwork", ext };
  if (ext === ".pptx") return { category: "slide", mode: "pptx", ext };
  if (ext === ".odp") return { category: "slide", mode: "odp", ext };
  if (ext === ".key") return { category: "slide", mode: "iwork", ext };
  if (ext === ".ppt" || ext === ".dps") return { category: "slide", mode: "ppt-legacy", ext };
  if (ext === ".epub") return { category: "doc", mode: "epub", ext };
  if (FONT_EXTS.has(ext)) return { category: "font", mode: "font", ext };
  if (ext === ".eml") return { category: "doc", mode: "eml", ext };
  if (ext === ".vcf") return { category: "doc", mode: "vcf", ext };
  if (ext === ".ics") return { category: "doc", mode: "ics", ext };
  if (MODEL3D_EXTS.has(ext)) return { category: "model3d", mode: "model3d", ext };
  if (ext === ".ipynb") return { category: "code", mode: "notebook", ext };
  if (ext === ".md" || ext === ".markdown" || ext === ".mdx") {
    return { category: "text", mode: "markdown", ext, lang: "markdown" };
  }
  if (ext === ".html" || ext === ".htm" || ext === ".xhtml") {
    return { category: "code", mode: "html", ext, lang: "xml" };
  }
  if (ext === ".json" || ext === ".jsonl" || ext === ".geojson" || ext === ".json5") {
    return { category: "code", mode: "json", ext, lang: "json" };
  }
  if (CODE_LANG_BY_EXT[ext]) {
    return { category: "code", mode: "text", ext, lang: CODE_LANG_BY_EXT[ext] };
  }
  if (PLAIN_TEXT_EXTS.has(ext) || EXTENSIONLESS_TEXT_NAMES.has(base)) {
    return { category: "text", mode: "text", ext, lang: ext === ".diff" || ext === ".patch" ? "diff" : "" };
  }
  if (opts.asset) return { category: "image", mode: "image-thumb", ext };
  return { category: "other", mode: "sniff", ext };
}

// ---- encoding & binary sniffing ----

export function looksLikeBinary(bytes) {
  const len = Math.min(bytes.length, 4096);
  if (!len) return false;
  // UTF-16 BOMs legitimately contain zero bytes.
  if ((bytes[0] === 0xFF && bytes[1] === 0xFE) || (bytes[0] === 0xFE && bytes[1] === 0xFF)) return false;
  let ctrl = 0;
  for (let i = 0; i < len; i++) {
    const b = bytes[i];
    if (b === 0) return true;
    if (b < 0x20 && b !== 9 && b !== 10 && b !== 13 && b !== 12) ctrl++;
  }
  return ctrl / len > 0.15;
}

export function decodeTextBytes(buffer, requestedEncoding = "auto") {
  const bytes = buffer instanceof Uint8Array ? buffer : new Uint8Array(buffer);
  if (requestedEncoding && requestedEncoding !== "auto") {
    try {
      return { text: new TextDecoder(requestedEncoding).decode(bytes), encoding: requestedEncoding };
    } catch {
      return { text: new TextDecoder("utf-8").decode(bytes), encoding: "utf-8" };
    }
  }
  if (bytes.length >= 2) {
    if (bytes[0] === 0xFF && bytes[1] === 0xFE) {
      return { text: new TextDecoder("utf-16le").decode(bytes.subarray(2)), encoding: "utf-16le" };
    }
    if (bytes[0] === 0xFE && bytes[1] === 0xFF) {
      return { text: new TextDecoder("utf-16be").decode(bytes.subarray(2)), encoding: "utf-16be" };
    }
    if (bytes.length >= 3 && bytes[0] === 0xEF && bytes[1] === 0xBB && bytes[2] === 0xBF) {
      return { text: new TextDecoder("utf-8").decode(bytes.subarray(3)), encoding: "utf-8" };
    }
  }
  try {
    return { text: new TextDecoder("utf-8", { fatal: true }).decode(bytes), encoding: "utf-8" };
  } catch {
    for (const enc of ["big5", "gb18030", "shift_jis", "windows-1252"]) {
      try {
        const text = new TextDecoder(enc, { fatal: true }).decode(bytes);
        return { text, encoding: enc };
      } catch {}
    }
    return { text: new TextDecoder("utf-8").decode(bytes), encoding: "utf-8" };
  }
}

// ---- CSV / TSV parser ----

export function detectCsvDelimiter(text, ext = "") {
  if (ext === ".tsv") return "\t";
  const firstLines = text.split(/\r?\n/, 5).filter(Boolean).join("\n");
  const candidates = [",", "\t", ";"];
  let best = ",", bestScore = -1;
  for (const ch of candidates) {
    let count = 0, inQ = false;
    for (let i = 0; i < firstLines.length; i++) {
      const c = firstLines[i];
      if (c === '"') inQ = !inQ;
      else if (!inQ && c === ch) count++;
    }
    if (count > bestScore) { bestScore = count; best = ch; }
  }
  return bestScore > 0 ? best : ",";
}

export function parseCSV(text, delimiter) {
  const delim = delimiter || detectCsvDelimiter(text);
  const rows = [];
  let row = [], field = "", inQ = false;
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (inQ) {
      if (c === '"') {
        if (text[i + 1] === '"') { field += '"'; i++; }
        else inQ = false;
      } else {
        field += c;
      }
    } else if (c === '"') {
      inQ = true;
    } else if (c === delim) {
      row.push(field);
      field = "";
    } else if (c === "\r" || c === "\n") {
      if (c === "\r" && text[i + 1] === "\n") i++;
      row.push(field);
      rows.push(row);
      row = [];
      field = "";
    } else {
      field += c;
    }
  }
  if (field.length > 0 || row.length > 0) {
    row.push(field);
    rows.push(row);
  }
  while (rows.length && rows.at(-1).length === 1 && rows.at(-1)[0] === "") rows.pop();
  return rows;
}

// ---- Subtitles: SRT / ASS -> WebVTT ----

export function srtToVtt(srt) {
  const clean = String(srt).replace(/^\uFEFF/, "").replace(/\r\n?/g, "\n");
  const lines = clean.split("\n").map((l) =>
    l.replace(/^(\d{2}:\d{2}:\d{2}),(\d{3})\s*-->\s*(\d{2}:\d{2}:\d{2}),(\d{3})/, "$1.$2 --> $3.$4"),
  );
  return "WEBVTT\n\n" + lines.join("\n");
}

// ---- RTF parser (lightweight pure-JS RTF -> HTML) ----

const WIN_CP_ENCODING = {
  950: "big5", 936: "gb18030", 932: "shift_jis", 949: "euc-kr", 1252: "windows-1252", 1251: "windows-1251",
};

const RTF_SKIP_DEST = new Set([
  "fonttbl", "colortbl", "stylesheet", "info", "pict", "object", "header", "footer",
  "headerl", "headerr", "headerf", "footerl", "footerr", "footerf", "fldinst", "listtable",
  "listoverridetable", "revtbl", "rsidtbl", "generator", "xmlnstbl", "datastore", "themedata",
  "colorschememapping", "latentstyles", "pnseclvl",
]);

export function parseRTF(buffer) {
  const bytes = buffer instanceof Uint8Array ? buffer : new Uint8Array(buffer);
  const ascii = new TextDecoder("latin1").decode(bytes);
  let encoding = "windows-1252";
  const cpgMatch = ascii.match(/\\ansicpg(\d+)/);
  if (cpgMatch && WIN_CP_ENCODING[+cpgMatch[1]]) encoding = WIN_CP_ENCODING[+cpgMatch[1]];

  const stack = [{ bold: false, italic: false, underline: false, strike: false, uc: 1, skip: false }];
  const out = [];
  let hexBuf = [];

  const flushHex = () => {
    if (!hexBuf.length) return;
    try {
      out.push(escHtml(new TextDecoder(encoding).decode(new Uint8Array(hexBuf))));
    } catch {
      out.push(escHtml(new TextDecoder("latin1").decode(new Uint8Array(hexBuf))));
    }
    hexBuf = [];
  };

  const cur = () => stack[stack.length - 1];
  let i = 0;
  const n = ascii.length;
  let openSpan = false;

  const syncStyle = () => {
    if (openSpan) { out.push("</span>"); openSpan = false; }
    const s = cur();
    const styles = [];
    if (s.bold) styles.push("font-weight:700");
    if (s.italic) styles.push("font-style:italic");
    const dec = [];
    if (s.underline) dec.push("underline");
    if (s.strike) dec.push("line-through");
    if (dec.length) styles.push("text-decoration:" + dec.join(" "));
    if (styles.length) { out.push(`<span style="${styles.join(";")}">`); openSpan = true; }
  };

  while (i < n) {
    const ch = ascii[i];
    if (ch === "{") {
      flushHex();
      stack.push({ ...cur() });
      i++;
      continue;
    }
    if (ch === "}") {
      flushHex();
      if (openSpan) { out.push("</span>"); openSpan = false; }
      if (stack.length > 1) stack.pop();
      syncStyle();
      i++;
      continue;
    }
    if (ch === "\r" || ch === "\n") { i++; continue; }
    if (ch === "\\") {
      i++;
      if (i >= n) break;
      const next = ascii[i];
      if (next === "'") {
        const hex = ascii.slice(i + 1, i + 3);
        if (/^[0-9a-fA-F]{2}$/.test(hex) && !cur().skip) {
          hexBuf.push(parseInt(hex, 16));
        }
        i += 3;
        continue;
      }
      flushHex();
      if (next === "\\" || next === "{" || next === "}") {
        if (!cur().skip) out.push(escHtml(next));
        i++;
        continue;
      }
      if (next === "*") {
        // Ignorable destination if followed by control word
        cur().skip = true;
        i++;
        continue;
      }
      if (next === "~") { if (!cur().skip) out.push("&nbsp;"); i++; continue; }
      if (next === "-") { i++; continue; }
      if (next === "_") { if (!cur().skip) out.push("-"); i++; continue; }
      // Control word
      const m = ascii.slice(i).match(/^([a-zA-Z]+)(-?\d+)? ?/);
      if (!m) { i++; continue; }
      const word = m[1];
      const param = m[2] !== undefined ? parseInt(m[2], 10) : null;
      i += m[0].length;
      if (RTF_SKIP_DEST.has(word)) { cur().skip = true; continue; }
      if (cur().skip) continue;
      if (word === "b") { cur().bold = param !== 0; syncStyle(); }
      else if (word === "i") { cur().italic = param !== 0; syncStyle(); }
      else if (word === "ul" || word === "ulnone") { cur().underline = word === "ul" && param !== 0; syncStyle(); }
      else if (word === "strike") { cur().strike = param !== 0; syncStyle(); }
      else if (word === "plain") { cur().bold = cur().italic = cur().underline = cur().strike = false; syncStyle(); }
      else if (word === "uc" && param != null) { cur().uc = Math.max(0, param); }
      else if (word === "u" && param != null) {
        const code = param < 0 ? param + 65536 : param;
        out.push(escHtml(String.fromCodePoint(code)));
        // Skip \uc replacement chars
        let rem = cur().uc;
        while (rem > 0 && i < n) {
          if (ascii[i] === "\\" && ascii[i + 1] === "'") i += 4;
          else if (ascii[i] === "{" || ascii[i] === "}") break;
          else i++;
          rem--;
        }
      } else if (word === "par" || word === "line") {
        out.push("<br>");
      } else if (word === "tab") {
        out.push("&emsp;");
      } else if (word === "emdash") out.push("—");
      else if (word === "endash") out.push("–");
      else if (word === "lquote") out.push("‘");
      else if (word === "rquote") out.push("’");
      else if (word === "ldblquote") out.push("“");
      else if (word === "rdblquote") out.push("”");
      else if (word === "bullet") out.push("• ");
      continue;
    }
    flushHex();
    if (!cur().skip) out.push(escHtml(ch));
    i++;
  }
  flushHex();
  if (openSpan) out.push("</span>");
  const paragraphs = out.join("").split(/<br>/).map((p) => `<p>${p || "&nbsp;"}</p>`).join("");
  return paragraphs;
}

function escHtml(s) {
  return String(s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
}

// ---- Legacy binary .doc / .ppt text recovery ----

export function extractReadableStrings(buffer, minLen = 4) {
  const bytes = buffer instanceof Uint8Array ? buffer : new Uint8Array(buffer);
  const chunks = [];
  // Scan UTF-16LE runs (used by Word/PowerPoint binary streams for CJK and English text).
  let run = "";
  for (let i = 0; i + 1 < bytes.length; i += 2) {
    const code = bytes[i] | (bytes[i + 1] << 8);
    const ok = (code >= 0x20 && code <= 0x7E) || (code >= 0x4E00 && code <= 0x9FFF) ||
      (code >= 0x3000 && code <= 0x30FF) || (code >= 0xFF00 && code <= 0xFFEF) || code === 0x0A || code === 0x0D;
    if (ok) {
      run += code === 0x0D ? "\n" : String.fromCharCode(code);
    } else {
      if (run.trim().length >= minLen) chunks.push(run.trim());
      run = "";
    }
  }
  if (run.trim().length >= minLen) chunks.push(run.trim());
  // Deduplicate adjacent identical runs
  const dedup = [];
  for (const c of chunks) {
    if (dedup.at(-1) !== c) dedup.push(c);
  }
  return dedup.join("\n\n");
}

// ---- vCard (.vcf) & iCalendar (.ics) parsers ----

function unfoldLines(text) {
  return String(text).replace(/\r\n?/g, "\n").replace(/\n[ \t]/g, "");
}

export function parseVCF(text) {
  const cards = [];
  let cur = null;
  for (const line of unfoldLines(text).split("\n")) {
    const t = line.trim();
    if (!t) continue;
    if (/^BEGIN:VCARD$/i.test(t)) { cur = { phones: [], emails: [], addresses: [], urls: [] }; continue; }
    if (/^END:VCARD$/i.test(t)) { if (cur) cards.push(cur); cur = null; continue; }
    if (!cur) continue;
    const idx = t.indexOf(":");
    if (idx < 0) continue;
    const rawKey = t.slice(0, idx).toUpperCase();
    const val = t.slice(idx + 1).replace(/\\n/gi, "\n").replace(/\\([,;:\\])/g, "$1").trim();
    const [key, ...params] = rawKey.split(";");
    const typeTag = params.find((p) => p.startsWith("TYPE="))?.slice(5) || params.filter((p) => !p.includes("=")).join("/");
    if (key === "FN") cur.name = val;
    else if (key === "ORG") cur.org = val.replace(/;/g, " · ");
    else if (key === "TITLE") cur.title = val;
    else if (key === "TEL") cur.phones.push({ type: typeTag, value: val });
    else if (key === "EMAIL") cur.emails.push({ type: typeTag, value: val });
    else if (key === "ADR") cur.addresses.push({ type: typeTag, value: val.split(";").filter(Boolean).join(" ") });
    else if (key === "URL") cur.urls.push(val);
    else if (key === "NOTE") cur.note = val;
    else if (key === "BDAY") cur.bday = val;
  }
  return cards;
}

export function parseICS(text) {
  const events = [];
  let cur = null;
  for (const line of unfoldLines(text).split("\n")) {
    const t = line.trim();
    if (!t) continue;
    if (/^BEGIN:VEVENT$/i.test(t)) { cur = {}; continue; }
    if (/^END:VEVENT$/i.test(t)) { if (cur) events.push(cur); cur = null; continue; }
    if (!cur) continue;
    const idx = t.indexOf(":");
    if (idx < 0) continue;
    const key = t.slice(0, idx).split(";")[0].toUpperCase();
    const val = t.slice(idx + 1).replace(/\\n/gi, "\n").replace(/\\([,;:\\])/g, "$1").trim();
    if (key === "SUMMARY") cur.summary = val;
    else if (key === "DTSTART") cur.start = formatICSTime(val);
    else if (key === "DTEND") cur.end = formatICSTime(val);
    else if (key === "LOCATION") cur.location = val;
    else if (key === "DESCRIPTION") cur.description = val;
    else if (key === "ORGANIZER") cur.organizer = val.replace(/^mailto:/i, "");
    else if (key === "STATUS") cur.status = val;
  }
  return events;
}

function formatICSTime(v) {
  const m = v.match(/^(\d{4})(\d{2})(\d{2})(?:T(\d{2})(\d{2})(\d{2})(Z)?)?$/);
  if (!m) return v;
  if (!m[4]) return `${m[1]}-${m[2]}-${m[3]}`;
  if (m[7]) {
    const d = new Date(Date.UTC(+m[1], +m[2] - 1, +m[3], +m[4], +m[5], +m[6]));
    return d.toLocaleString("zh-TW", { hour12: false });
  }
  return `${m[1]}-${m[2]}-${m[3]} ${m[4]}:${m[5]}`;
}

// ---- Email (.eml) parser ----

function decodeRFC2047(s) {
  return String(s).replace(/=\?([^?]+)\?([BQ])\?([^?]*)\?=/gi, (_, cs, enc, payload) => {
    try {
      let bytes;
      if (enc.toUpperCase() === "B") {
        const bin = atob(payload);
        bytes = Uint8Array.from(bin, (c) => c.charCodeAt(0));
      } else {
        const spaced = payload.replace(/_/g, " ");
        bytes = decodeQPBytes(spaced);
      }
      return new TextDecoder(cs).decode(bytes);
    } catch {
      return _;
    }
  });
}

function decodeQPBytes(str) {
  const clean = str.replace(/=\r?\n/g, "");
  const out = [];
  for (let i = 0; i < clean.length; i++) {
    if (clean[i] === "=" && /^[0-9A-Fa-f]{2}$/.test(clean.slice(i + 1, i + 3))) {
      out.push(parseInt(clean.slice(i + 1, i + 3), 16));
      i += 2;
    } else {
      out.push(clean.charCodeAt(i) & 0xFF);
    }
  }
  return new Uint8Array(out);
}

function parseHeaders(rawHeader) {
  const unfolded = rawHeader.replace(/\r?\n[ \t]+/g, " ");
  const map = {};
  for (const line of unfolded.split(/\r?\n/)) {
    const i = line.indexOf(":");
    if (i > 0) {
      const k = line.slice(0, i).trim().toLowerCase();
      map[k] = decodeRFC2047(line.slice(i + 1).trim());
    }
  }
  return map;
}

export function parseEML(buffer) {
  const raw = new TextDecoder("latin1").decode(buffer instanceof Uint8Array ? buffer : new Uint8Array(buffer));
  const splitIdx = raw.search(/\r?\n\r?\n/);
  const headStr = splitIdx >= 0 ? raw.slice(0, splitIdx) : raw;
  const bodyStr = splitIdx >= 0 ? raw.slice(splitIdx).replace(/^\r?\n\r?\n/, "") : "";
  const headers = parseHeaders(headStr);
  const out = {
    subject: headers.subject || "(無主旨)",
    from: headers.from || "",
    to: headers.to || "",
    cc: headers.cc || "",
    date: headers.date || "",
    text: "",
    html: "",
    attachments: [],
  };

  const walkPart = (h, body) => {
    const ct = h["content-type"] || "text/plain";
    const cte = (h["content-transfer-encoding"] || "").toLowerCase();
    const cd = h["content-disposition"] || "";
    const bMatch = ct.match(/boundary=(?:"([^"]+)"|([^;\s]+))/i);
    if (bMatch && /multipart\//i.test(ct)) {
      const boundary = bMatch[1] || bMatch[2];
      const parts = body.split("--" + boundary);
      for (let i = 1; i < parts.length; i++) {
        let p = parts[i];
        if (p.startsWith("--")) break;
        p = p.replace(/^\r?\n/, "");
        const si = p.search(/\r?\n\r?\n/);
        if (si < 0) continue;
        walkPart(parseHeaders(p.slice(0, si)), p.slice(si).replace(/^\r?\n\r?\n/, "").replace(/\r?\n$/, ""));
      }
      return;
    }
    let bytes;
    if (cte === "base64") {
      try {
        const bin = atob(body.replace(/\s+/g, ""));
        bytes = Uint8Array.from(bin, (c) => c.charCodeAt(0));
      } catch { bytes = new Uint8Array(); }
    } else if (cte === "quoted-printable") {
      bytes = decodeQPBytes(body);
    } else {
      bytes = Uint8Array.from(body, (c) => c.charCodeAt(0) & 0xFF);
    }
    const nameMatch = cd.match(/filename\*?=(?:"([^"]+)"|([^;\s]+))/i) || ct.match(/name=(?:"([^"]+)"|([^;\s]+))/i);
    const filename = nameMatch ? decodeRFC2047(nameMatch[1] || nameMatch[2]) : "";
    if (/attachment/i.test(cd) || (filename && !/text\/(plain|html)/i.test(ct))) {
      out.attachments.push({ name: filename || "attachment", type: ct.split(";")[0].trim(), bytes });
      return;
    }
    const csMatch = ct.match(/charset=(?:"([^"]+)"|([^;\s]+))/i);
    const cs = csMatch ? csMatch[1] || csMatch[2] : "utf-8";
    let decoded = "";
    try { decoded = new TextDecoder(cs).decode(bytes); } catch { decoded = new TextDecoder("utf-8").decode(bytes); }
    if (/text\/html/i.test(ct) && !out.html) out.html = decoded;
    else if (/text\/plain/i.test(ct) && !out.text) out.text = decoded;
  };

  walkPart(headers, bodyStr);
  return out;
}

// ---- 3D Model parsers (STL ASCII/Binary & Wavefront OBJ) ----

export function parseSTL(buffer) {
  const bytes = buffer instanceof Uint8Array ? buffer : new Uint8Array(buffer);
  if (bytes.length < 84) throw new Error("STL 檔案格式無效");
  const dv = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const triCount = dv.getUint32(80, true);
  const expectedBinLen = 84 + triCount * 50;
  const headerText = new TextDecoder("ascii").decode(bytes.subarray(0, 80)).trimStart();
  const isAscii = headerText.startsWith("solid") && expectedBinLen !== bytes.length;

  const verts = [];
  if (!isAscii && expectedBinLen <= bytes.length) {
    const cap = Math.min(triCount, 120000);
    for (let i = 0; i < cap; i++) {
      const off = 84 + i * 50 + 12; // skip normal
      for (let v = 0; v < 9; v++) verts.push(dv.getFloat32(off + v * 4, true));
    }
  } else {
    const text = new TextDecoder("utf-8").decode(bytes);
    const re = /vertex\s+([-+]?\d*\.?\d+(?:[eE][-+]?\d+)?)\s+([-+]?\d*\.?\d+(?:[eE][-+]?\d+)?)\s+([-+]?\d*\.?\d+(?:[eE][-+]?\d+)?)/g;
    let m;
    while ((m = re.exec(text)) && verts.length < 120000 * 9) {
      verts.push(parseFloat(m[1]), parseFloat(m[2]), parseFloat(m[3]));
    }
  }
  return new Float32Array(verts);
}

export function parseOBJ(text) {
  const pts = [];
  const verts = [];
  for (const raw of String(text).split(/\r?\n/)) {
    const line = raw.trim();
    if (!line || line.startsWith("#")) continue;
    const parts = line.split(/\s+/);
    if (parts[0] === "v" && parts.length >= 4) {
      pts.push([parseFloat(parts[1]), parseFloat(parts[2]), parseFloat(parts[3])]);
    } else if (parts[0] === "f" && parts.length >= 4) {
      const face = parts.slice(1).map((tok) => {
        const idx = parseInt(tok.split("/")[0], 10);
        return idx < 0 ? pts.length + idx : idx - 1;
      });
      for (let i = 1; i + 1 < face.length && verts.length < 120000 * 9; i++) {
        const a = pts[face[0]], b = pts[face[i]], c = pts[face[i + 1]];
        if (a && b && c) verts.push(...a, ...b, ...c);
      }
    }
  }
  return new Float32Array(verts);
}

// ---- Archive tree helper ----

export function buildArchiveTree(entries, dir = "") {
  const prefix = dir ? dir + "/" : "";
  const folders = new Map();
  const files = [];
  for (const e of entries) {
    if (!e.path.startsWith(prefix)) continue;
    const rest = e.path.slice(prefix.length);
    if (!rest) continue;
    const slash = rest.indexOf("/");
    if (slash >= 0) {
      const name = rest.slice(0, slash);
      const fullPath = prefix + name;
      if (!folders.has(fullPath)) folders.set(fullPath, { name, path: fullPath, dir: true, count: 0, size: 0 });
      const f = folders.get(fullPath);
      if (!e.dir) { f.count++; f.size += Math.max(0, e.size || 0); }
    } else if (e.dir) {
      if (!folders.has(e.path)) folders.set(e.path, { name: e.name, path: e.path, dir: true, count: 0, size: 0 });
    } else {
      files.push({ ...e, dir: false });
    }
  }
  const sortByName = (a, b) => a.name.localeCompare(b.name, undefined, { numeric: true, sensitivity: "base" });
  return {
    folders: [...folders.values()].sort(sortByName),
    files: files.sort(sortByName),
  };
}
