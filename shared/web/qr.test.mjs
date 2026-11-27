import test from "node:test";
import assert from "node:assert/strict";
import { encodeQR, qrSVG } from "../../server/web/qr.js";

test("QR encoder produces valid ISO/IEC 18004 structure across versions", () => {
  const short = encodeQR("nekocloud://pair?l=http%3A%2F%2F192.168.1.24%3A8080&c=abc123");
  assert.ok(short.version >= 3 && short.version <= 6);
  assert.equal(short.size, 17 + short.version * 4);
  // Check top-left 7x7 finder pattern outer border & 3x3 core
  for (let i = 0; i < 7; i++) {
    assert.equal(short.modules[0][i], 1);
    assert.equal(short.modules[6][i], 1);
    assert.equal(short.modules[i][0], 1);
    assert.equal(short.modules[i][6], 1);
  }
  assert.equal(short.modules[3][3], 1);
  // Dark module at (size - 8, 8)
  assert.equal(short.modules[short.size - 8][8], 1);

  // Typical full pairing URI with 64-char hex code + WAN + LAN URL (~160 bytes -> V9+)
  const fullUri = "nekocloud://pair?w=https%3A%2F%2Fneko.family-tailnet.ts.net&l=http%3A%2F%2F192.168.1.24%3A8080&c=" + "a".repeat(64);
  const full = encodeQR(fullUri);
  assert.ok(full.version >= 8 && full.version <= 12);
  assert.equal(full.modules.length, full.size);
  assert.equal(full.modules[full.size - 8][8], 1);
  // V7+ alignment patterns centred on the timing lines (e.g. row 6) must be drawn, not skipped.
  const c = [6, 22, 24, 26, 28, 30, 32][full.version - 6];
  for (let dr = -2; dr <= 2; dr++) for (let dc = -2; dc <= 2; dc++) {
    const want = Math.max(Math.abs(dr), Math.abs(dc)) !== 1 ? 1 : 0;
    assert.equal(full.modules[6 + dr][c + dc], want, `alignment (6,${c}) at ${dr},${dc}`);
    assert.equal(full.modules[c + dr][6 + dc], want, `alignment (${c},6) at ${dr},${dc}`);
  }

  const svg = qrSVG(fullUri);
  assert.ok(svg.startsWith("<svg "));
  assert.ok(svg.includes("shape-rendering=\"crispEdges\""));
  assert.ok(svg.includes("M2,2h1v1h-1z"));
});
