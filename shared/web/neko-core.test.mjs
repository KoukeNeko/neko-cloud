import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";

import {
  ApiError,
  ApiPaths,
  Feed,
  Marks,
  NekoClient,
  NekoRules,
  assetAspect,
  assetFolder,
  assetIsVideo,
  assetName,
  defaultBackupFolder,
  fmtBytes,
  fmtDuration,
  geo,
  isMediaFile,
  justifyRows,
  normalizeServer,
  parsePairUri,
  validateDeviceName,
} from "./neko-core.js";

const here = dirname(fileURLToPath(import.meta.url));
const fixtures = JSON.parse(readFileSync(resolve(here, "..", "fixtures.json"), "utf8"));

test("shared/fixtures.json conformance", () => {
  for (const tc of fixtures.normalizeServer) {
    assert.equal(normalizeServer(tc.input), tc.want);
  }
  for (const tc of fixtures.parsePairUri) {
    const got = parsePairUri(tc.input);
    assert.equal(got !== null, tc.valid, `parsePairUri(${JSON.stringify(tc.input)})`);
    if (tc.valid) {
      assert.equal(got.wan, tc.wan);
      assert.equal(got.lan, tc.lan);
      assert.equal(got.code, tc.code);
    }
  }
  for (const tc of fixtures.validateDeviceName) {
    assert.equal(validateDeviceName(tc.input) === null, tc.valid, `validateDeviceName(${JSON.stringify(tc.input)})`);
  }
  for (const tc of fixtures.defaultBackupFolder) {
    assert.equal(defaultBackupFolder(tc.platform, tc.name), tc.want);
  }
  for (const tc of fixtures.fmtBytes) {
    assert.equal(fmtBytes(tc.input), tc.want);
  }
  for (const tc of fixtures.fmtDuration) {
    assert.equal(fmtDuration(tc.input), tc.want);
  }
  for (const tc of fixtures.assetHelpers) {
    assert.equal(assetName(tc.path), tc.wantName);
    assert.equal(assetFolder(tc.path), tc.wantFolder);
    assert.equal(assetIsVideo({ kind: tc.kind }), tc.wantIsVideo);
    assert.ok(Math.abs(assetAspect(tc.width, tc.height) - tc.wantAspect) < 1e-9);
  }
  assert.equal(isMediaFile("IMG_0001.HEIC"), true);
  assert.equal(isMediaFile("clip.mov"), true);
  assert.equal(isMediaFile("report.pdf"), false);
});

test("justifyRows and geo match windows algorithms", () => {
  const aspects = [1.5, 1.0, 0.75, 1.5, 1.5, 1.0];
  const rows = justifyRows(aspects, 800, 200, 4);
  const first = rows[0];
  const used = aspects.slice(first.start, first.end).reduce((s, a) => s + a * first.height, 0) + 4 * (first.end - first.start - 1);
  assert.ok(Math.abs(used - 800) < 0.01 && first.height <= 200);
  assert.equal(rows.at(-1).end, 6);
  assert.deepEqual(justifyRows([], 800, 200, 4), []);

  const kyoto = geo.project(35.0116, 135.7681);
  const osaka = geo.project(34.6937, 135.5023);
  const taipei = geo.project(25.033, 121.5654);
  const pts = [kyoto, osaka, taipei, kyoto];
  const c4 = geo.cluster(pts, 4, 56);
  assert.equal(c4.length, 2);
  assert.deepEqual(c4[0].members, [0, 1, 3]);
  assert.equal(geo.cluster(pts, 12, 56).length, 3);
  const fitted = geo.fit(pts, 900, 700);
  assert.ok(fitted.zoom >= 3 && fitted.zoom <= 6);
  assert.equal(geo.fit([kyoto], 900, 700).zoom, 14);
  assert.equal(geo.placeLabel(["2026/京都旅行/a.jpg", "2026/京都旅行/b.jpg", "大阪/c.jpg"]), "京都旅行");
  assert.equal(geo.placeLabel(["a.jpg"]), "這個地點");
});

test("NekoClient, Marks, and Feed behavior", async () => {
  const calls = [];
  let unauthorizedCount = 0;
  let failFav = false;
  const mockFetch = async (url, init) => {
    calls.push({ url, method: init.method, auth: init.headers.Authorization });
    if (url.includes("/photos/timeline")) {
      const isSecond = url.includes("cursor=c1");
      return new Response(
        JSON.stringify(
          isSecond
            ? { assets: [{ id: "a2", path: "2025/a2.jpg", kind: "image", takenAt: "2025-06-01T00:00:00Z" }], next: "" }
            : { assets: [{ id: "a1", path: "2026/a1.jpg", kind: "image", takenAt: "2026-11-01T00:00:00Z" }], next: "c1" },
        ),
        { status: 200, headers: { "Content-Type": "application/json" } },
      );
    }
    if (url.includes("/favorite")) {
      if (failFav) return new Response(JSON.stringify({ error: "boom" }), { status: 500 });
      return new Response(null, { status: 204 });
    }
    if (url.includes("/me")) {
      return new Response(JSON.stringify({ error: "登入已過期" }), { status: 401 });
    }
    return new Response(JSON.stringify({}), { status: 200 });
  };

  const client = new NekoClient({
    baseUrl: "nas.local:8080/",
    token: "tok123",
    onUnauthorized: () => { unauthorizedCount += 1; },
    fetchImpl: mockFetch,
  });

  assert.equal(client.thumbUrl("id1"), "http://nas.local:8080/api/photos/id1/thumb");
  assert.equal(client.downloadUrl("L1", "a/b.jpg"), "http://nas.local:8080/api/files/download?lib=L1&path=a%2Fb.jpg");

  const marks = new Marks();
  await marks.toggleFav(client, "a1");
  assert.equal(marks.favs.has("a1"), true);

  failFav = true;
  await assert.rejects(() => marks.toggleFav(client, "a1"), ApiError);
  assert.equal(marks.favs.has("a1"), true, "failed toggle must roll back");

  const feed = new Feed((cursor) => client.timeline({ cursor }), marks);
  const idx = await feed.loadUntil("2025-06");
  assert.equal(idx, 1);
  assert.equal(feed.done, true);
  marks.deleted.add("a1");
  assert.deepEqual(feed.visible.map((a) => a.id), ["a2"]);

  await assert.rejects(() => client.me(), (e) => e instanceof ApiError && e.code === 401);
  assert.equal(unauthorizedCount, 1);
  assert.equal(calls[0].auth, "Bearer tok123");
  assert.equal(ApiPaths.photosTimeline, "/photos/timeline");
  assert.equal(NekoRules.defaultTimelineLimit, 300);
});
