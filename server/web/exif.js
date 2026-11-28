// JPEG EXIF carried from an original photo to an edited copy, as the Apple editor does (Editor.swift writeJPEG).
// No DOM, so shared/web/exif.test.mjs can run it under node.

// copyExif puts the EXIF (APP1) segment of the JPEG `from` right after the start of the JPEG `to`, with the
// Orientation tag set to 1 (the edited pixels are already upright) and the embedded thumbnail unlinked (it would
// show the uncropped original). `to` comes back unchanged when `from` has no EXIF. Both are Uint8Arrays.
export function copyExif(from, to) {
  const app1 = exifSegment(from);
  if (!app1 || to[0] !== 0xff || to[1] !== 0xd8) return to;
  const seg = app1.slice();
  upright(seg);
  const out = new Uint8Array(to.length + seg.length);
  out.set(to.subarray(0, 2));
  out.set(seg, 2);
  out.set(to.subarray(2), 2 + seg.length);
  return out;
}

// exifSegment finds the APP1 "Exif" segment (marker and length included) among the headers before the image data.
export function exifSegment(b) {
  if (b[0] !== 0xff || b[1] !== 0xd8) return null;
  for (let i = 2; i + 4 <= b.length;) {
    if (b[i] !== 0xff) return null;
    const m = b[i + 1];
    if (m === 0xff) { i++; continue; } // fill byte
    if (m === 0xda || m === 0xd9) return null; // the image data starts: no EXIF
    const len = (b[i + 2] << 8) | b[i + 3];
    if (m === 0xe1 && len >= 16 && String.fromCharCode(...b.subarray(i + 4, i + 10)) === "Exif\0\0") return b.subarray(i, i + 2 + len);
    i += 2 + len;
  }
  return null;
}

function upright(seg) {
  const t = 10; // the TIFF header follows FFE1, the length and "Exif\0\0"
  const v = new DataView(seg.buffer, seg.byteOffset, seg.byteLength);
  const le = v.getUint16(t) === 0x4949;
  const ifd = t + v.getUint32(t + 4, le);
  if (ifd + 2 > v.byteLength) return;
  const n = v.getUint16(ifd, le);
  for (let k = 0; k < n; k++) {
    const e = ifd + 2 + k * 12;
    if (e + 12 > v.byteLength) return;
    if (v.getUint16(e, le) === 0x0112) v.setUint16(e + 8, 1, le);
  }
  const next = ifd + 2 + n * 12; // offset of IFD1, the thumbnail
  if (next + 4 <= v.byteLength) v.setUint32(next, 0, le);
}
