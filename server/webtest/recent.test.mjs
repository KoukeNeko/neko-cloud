// node --test server/webtest — pure web helpers (kept outside server/web so they aren't embedded and served).
import test from "node:test";
import assert from "node:assert/strict";
import { collapseUploads, dirOf } from "../web/recent.js";

const up = (by, path, extra = {}) => ({ lib: "L", path, by, action: "upload", mine: by === "me", at: "2026-11-27T15:46:00Z", ...extra });

test("dirOf", () => {
  assert.equal(dirOf("a/b/c.txt"), "a/b");
  assert.equal(dirOf("c.txt"), ".");
});

test("someone else's uploads into one folder collapse into one folder row", () => {
  const list = [
    { lib: "L", path: "文件/家庭預算.xlsx", by: "mom", action: "modify", mine: false },
    ...Array.from({ length: 12 }, (_, i) => up("kid", `學校/f${12 - i}.jpg`)),
    { lib: "L", path: "學校", by: "kid", action: "mkdir", mine: false, dir: true },
    up("me", "mine/a.jpg"), up("me", "mine/b.jpg"),
    up("mom", "雜項/one.jpg"),
  ];
  const out = collapseUploads(list, () => "家用 NAS");
  assert.deepEqual(out.map((e) => e.path), ["文件/家庭預算.xlsx", "學校", "mine/a.jpg", "mine/b.jpg", "雜項/one.jpg"]);
  const row = out[1];
  assert.equal(row.n, 12);
  assert.equal(row.dir, true);
  assert.equal(row.name, "學校");
  assert.equal(row.by, "kid");
});

test("uploads into the library root name the library; a folder is listed once, newest burst first", () => {
  const out = collapseUploads([up("kid", "a.jpg"), up("kid", "b.jpg"), up("mom", "c.jpg"), up("mom", "d.jpg")], () => "家用 NAS");
  assert.deepEqual(out.map((e) => [e.by, e.path, e.name, e.n]), [["kid", ".", "家用 NAS", 2]]); // rows are keyed by lib+path
});
