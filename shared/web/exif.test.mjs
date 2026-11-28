import test from "node:test";
import assert from "node:assert/strict";

import { copyExif, exifSegment } from "../../server/web/exif.js";

// A little-endian EXIF APP1 whose IFD0 holds Orientation 6 and Software, and points at an IFD1.
function exifApp1() {
  const tiff = [0x49, 0x49, 0x2a, 0x00, 8, 0, 0, 0, 2, 0,
    0x12, 0x01, 3, 0, 1, 0, 0, 0, 6, 0, 0, 0, // Orientation SHORT 6
    0x31, 0x01, 2, 0, 4, 0, 0, 0, 0x4e, 0x65, 0x6b, 0x00, // Software "Nek"
    40, 0, 0, 0]; // next IFD
  const body = [0x45, 0x78, 0x69, 0x66, 0, 0, ...tiff];
  return [0xff, 0xe1, (body.length + 2) >> 8, (body.length + 2) & 0xff, ...body];
}
const jpeg = (...segs) => new Uint8Array([0xff, 0xd8, ...segs.flat(), 0xff, 0xda, 0, 2, 0xff, 0xd9]);
const app0 = [0xff, 0xe0, 0, 4, 1, 2];

test("copyExif moves EXIF upright and drops the thumbnail link", () => {
  const out = copyExif(jpeg(app0, exifApp1()), jpeg(app0));
  const seg = exifSegment(out);
  assert.ok(seg, "the copy has EXIF");
  assert.deepEqual([...out.subarray(0, 4)], [0xff, 0xd8, 0xff, 0xe1]);
  const v = new DataView(seg.buffer, seg.byteOffset);
  assert.equal(v.getUint16(10 + 8 + 2 + 8, true), 1, "Orientation is 1");
  assert.equal(v.getUint32(10 + 8 + 2 + 24, true), 0, "no IFD1");
  assert.equal(String.fromCharCode(...seg.subarray(10 + 8 + 2 + 12 + 8, 10 + 8 + 2 + 12 + 11)), "Nek", "other tags stay");
  assert.equal(out.length, jpeg(app0).length + exifApp1().length);
});

test("copyExif leaves the copy alone without EXIF", () => {
  const to = jpeg(app0);
  assert.equal(copyExif(jpeg(app0), to), to);
  assert.equal(copyExif(new Uint8Array([0x89, 0x50]), to), to);
});
