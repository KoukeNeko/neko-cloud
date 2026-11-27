// Zero-dependency ISO/IEC 18004 QR Code encoder (Byte mode, ECC Level M, Versions 1–12).
// Runs entirely in the browser so pairing secrets never leave the user's machine.

// [version]: [size, totalDataCodewords, ecPerBlock, [[blockCount, dataPerBlock], ...], alignCenters]
const SPEC = {
  1:  [21, 16,  10, [[1, 16]], []],
  2:  [25, 28,  16, [[1, 28]], [6, 18]],
  3:  [29, 44,  26, [[1, 44]], [6, 22]],
  4:  [33, 64,  18, [[2, 32]], [6, 26]],
  5:  [37, 86,  24, [[2, 43]], [6, 30]],
  6:  [41, 108, 16, [[4, 27]], [6, 34]],
  7:  [45, 124, 18, [[4, 31]], [6, 22, 38]],
  8:  [49, 154, 22, [[2, 38], [2, 39]], [6, 24, 42]],
  9:  [53, 182, 22, [[3, 36], [2, 37]], [6, 26, 46]],
  10: [57, 216, 26, [[4, 43], [1, 44]], [6, 28, 50]],
  11: [61, 254, 30, [[1, 50], [4, 51]], [6, 30, 54]],
  12: [65, 290, 22, [[6, 36], [2, 37]], [6, 32, 58]],
};

// GF(256) tables (primitive poly 0x11D)
const GF_EXP = new Uint8Array(512);
const GF_LOG = new Uint8Array(256);
{
  let x = 1;
  for (let i = 0; i < 255; i++) {
    GF_EXP[i] = x;
    GF_LOG[x] = i;
    x <<= 1;
    if (x & 0x100) x ^= 0x11d;
  }
  for (let i = 255; i < 512; i++) GF_EXP[i] = GF_EXP[i - 255];
}

function gfMul(a, b) {
  return a && b ? GF_EXP[GF_LOG[a] + GF_LOG[b]] : 0;
}

function rsGenerator(degree) {
  let poly = new Uint8Array([1]);
  for (let i = 0; i < degree; i++) {
    const next = new Uint8Array(poly.length + 1);
    const factor = GF_EXP[i];
    for (let j = 0; j < poly.length; j++) {
      next[j] ^= poly[j];
      next[j + 1] ^= gfMul(poly[j], factor);
    }
    poly = next;
  }
  return poly;
}

function rsRemainder(data, ecLen) {
  const gen = rsGenerator(ecLen);
  const res = new Uint8Array(ecLen);
  for (const b of data) {
    const factor = b ^ res[0];
    res.copyWithin(0, 1);
    res[ecLen - 1] = 0;
    if (factor !== 0) {
      for (let j = 0; j < ecLen; j++) res[j] ^= gfMul(gen[j + 1], factor);
    }
  }
  return res;
}

function bchFormat(mask) {
  // ECC Level M = 00, format = (00 << 3) | mask
  const data = mask & 7;
  let rem = data << 10;
  for (let i = 14; i >= 10; i--) {
    if ((rem >> i) & 1) rem ^= 0x537 << (i - 10);
  }
  return ((data << 10) | rem) ^ 0x5412;
}

function bchVersion(ver) {
  let rem = ver << 12;
  for (let i = 17; i >= 12; i--) {
    if ((rem >> i) & 1) rem ^= 0x1f25 << (i - 12);
  }
  return (ver << 12) | rem;
}

function pickVersion(byteLen) {
  for (let v = 1; v <= 12; v++) {
    const capBits = SPEC[v][1] * 8;
    const headerBits = 4 + (v <= 9 ? 8 : 16);
    if (headerBits + byteLen * 8 <= capBits) return v;
  }
  throw new Error("QR 資料過長");
}

function encodeData(bytes, ver) {
  const [, totalData, ecLen, groups] = SPEC[ver];
  const bits = [];
  const push = (val, n) => { for (let i = n - 1; i >= 0; i--) bits.push((val >> i) & 1); };
  push(0b0100, 4); // Byte mode
  push(bytes.length, ver <= 9 ? 8 : 16);
  for (const b of bytes) push(b, 8);
  const capBits = totalData * 8;
  push(0, Math.min(4, capBits - bits.length)); // Terminator
  while (bits.length % 8 !== 0) bits.push(0);
  const codewords = new Uint8Array(totalData);
  let idx = 0;
  for (let i = 0; i < bits.length; i += 8) {
    let v = 0;
    for (let j = 0; j < 8; j++) v = (v << 1) | bits[i + j];
    codewords[idx++] = v;
  }
  for (let p = 0; idx < totalData; p++) codewords[idx++] = p % 2 === 0 ? 0xec : 0x11;

  // Split into RS blocks & compute EC
  const dataBlocks = [];
  const ecBlocks = [];
  let off = 0;
  for (const [count, len] of groups) {
    for (let i = 0; i < count; i++) {
      const blk = codewords.slice(off, off + len);
      off += len;
      dataBlocks.push(blk);
      ecBlocks.push(rsRemainder(blk, ecLen));
    }
  }
  const maxDataLen = Math.max(...dataBlocks.map((b) => b.length));
  const out = [];
  for (let i = 0; i < maxDataLen; i++) {
    for (const b of dataBlocks) if (i < b.length) out.push(b[i]);
  }
  for (let i = 0; i < ecLen; i++) {
    for (const b of ecBlocks) out.push(b[i]);
  }
  return out;
}

function buildMatrix(ver, codewords) {
  const [size, , , , aligns] = SPEC[ver];
  const mod = Array.from({ length: size }, () => new Uint8Array(size));
  const fn = Array.from({ length: size }, () => new Uint8Array(size));
  const setFn = (r, c, v) => {
    if (r >= 0 && r < size && c >= 0 && c < size) { mod[r][c] = v ? 1 : 0; fn[r][c] = 1; }
  };

  // Finder patterns + separators
  const finder = (r0, c0) => {
    for (let r = -1; r <= 7; r++) {
      for (let c = -1; c <= 7; c++) {
        const inside = r >= 0 && r <= 6 && c >= 0 && c <= 6;
        const dark = inside && (r === 0 || r === 6 || c === 0 || c === 6 || (r >= 2 && r <= 4 && c >= 2 && c <= 4));
        setFn(r0 + r, c0 + c, dark);
      }
    }
  };
  finder(0, 0);
  finder(0, size - 7);
  finder(size - 7, 0);

  // Timing patterns
  for (let i = 8; i < size - 8; i++) {
    setFn(6, i, i % 2 === 0);
    setFn(i, 6, i % 2 === 0);
  }

  // Alignment patterns
  const last = aligns.length - 1;
  for (const [i, r0] of aligns.entries()) {
    for (const [j, c0] of aligns.entries()) {
      // Skip only the three finder corners; V7+ centres on the timing line must still be drawn.
      if ((i === 0 && j === 0) || (i === 0 && j === last) || (i === last && j === 0)) continue;
      for (let r = -2; r <= 2; r++) {
        for (let c = -2; c <= 2; c++) {
          const dark = Math.max(Math.abs(r), Math.abs(c)) !== 1;
          setFn(r0 + r, c0 + c, dark);
        }
      }
    }
  }

  // Reserve format info + dark module
  for (let i = 0; i < 9; i++) { setFn(8, i, 0); setFn(i, 8, 0); }
  for (let i = 0; i < 8; i++) { setFn(8, size - 1 - i, 0); setFn(size - 1 - i, 8, 0); }
  setFn(size - 8, 8, 1); // Dark module

  // Version info (V7+)
  if (ver >= 7) {
    const vbits = bchVersion(ver);
    for (let i = 0; i < 18; i++) {
      const bit = (vbits >> i) & 1;
      const a = Math.floor(i / 3), b = size - 11 + (i % 3);
      setFn(a, b, bit);
      setFn(b, a, bit);
    }
  }

  // Place data bits in zig-zag order
  let bitIdx = 0;
  const totalBits = codewords.length * 8;
  for (let right = size - 1; right >= 1; right -= 2) {
    if (right === 6) right = 5;
    const upward = ((right + 1) & 2) === 0;
    for (let step = 0; step < size; step++) {
      const r = upward ? size - 1 - step : step;
      for (let dx = 0; dx < 2; dx++) {
        const c = right - dx;
        if (fn[r][c]) continue;
        let bit = 0;
        if (bitIdx < totalBits) {
          bit = (codewords[bitIdx >> 3] >> (7 - (bitIdx & 7))) & 1;
          bitIdx++;
        }
        mod[r][c] = bit;
      }
    }
  }

  const maskFn = [
    (r, c) => (r + c) % 2 === 0,
    (r) => r % 2 === 0,
    (_, c) => c % 3 === 0,
    (r, c) => (r + c) % 3 === 0,
    (r, c) => (Math.floor(r / 2) + Math.floor(c / 3)) % 2 === 0,
    (r, c) => ((r * c) % 2) + ((r * c) % 3) === 0,
    (r, c) => (((r * c) % 2) + ((r * c) % 3)) % 2 === 0,
    (r, c) => (((r + c) % 2) + ((r * c) % 3)) % 2 === 0,
  ];

  const writeFormat = (grid, mask) => {
    const fmt = bchFormat(mask);
    for (let i = 0; i <= 5; i++) grid[8][i] = (fmt >> (14 - i)) & 1;
    grid[8][7] = (fmt >> 8) & 1;
    grid[8][8] = (fmt >> 7) & 1;
    grid[7][8] = (fmt >> 6) & 1;
    for (let i = 9; i < 15; i++) grid[14 - i][8] = (fmt >> (14 - i)) & 1;
    for (let i = 0; i < 8; i++) grid[8][size - 1 - i] = (fmt >> i) & 1;
    for (let i = 0; i < 7; i++) grid[size - 1 - i][8] = (fmt >> (14 - i)) & 1;
  };

  const penalty = (g) => {
    let score = 0;
    for (let r = 0; r < size; r++) {
      let runR = 1, runC = 1;
      for (let c = 1; c < size; c++) {
        if (g[r][c] === g[r][c - 1]) runR++; else { if (runR >= 5) score += runR - 2; runR = 1; }
        if (g[c][r] === g[c - 1][r]) runC++; else { if (runC >= 5) score += runC - 2; runC = 1; }
      }
      if (runR >= 5) score += runR - 2;
      if (runC >= 5) score += runC - 2;
    }
    let dark = 0;
    for (let r = 0; r < size; r++) {
      for (let c = 0; c < size; c++) {
        dark += g[r][c];
        if (r + 1 < size && c + 1 < size) {
          const s = g[r][c] + g[r][c + 1] + g[r + 1][c] + g[r + 1][c + 1];
          if (s === 0 || s === 4) score += 3;
        }
      }
    }
    score += Math.floor(Math.abs((dark * 100) / (size * size) - 50) / 5) * 10;
    return score;
  };

  let best = null, bestScore = Infinity;
  for (let m = 0; m < 8; m++) {
    const g = mod.map((row) => row.slice());
    for (let r = 0; r < size; r++) {
      for (let c = 0; c < size; c++) {
        if (!fn[r][c] && maskFn[m](r, c)) g[r][c] ^= 1;
      }
    }
    writeFormat(g, m);
    const sc = penalty(g);
    if (sc < bestScore) { bestScore = sc; best = g; }
  }
  return { version: ver, size, modules: best };
}

export function encodeQR(text) {
  const bytes = new TextEncoder().encode(String(text));
  const ver = pickVersion(bytes.length);
  const codewords = encodeData(bytes, ver);
  return buildMatrix(ver, codewords);
}

export function qrSVG(text, quiet = 2) {
  const { size, modules } = encodeQR(text);
  const total = size + quiet * 2;
  let d = "";
  for (let r = 0; r < size; r++) {
    for (let c = 0; c < size; c++) {
      if (modules[r][c]) d += `M${c + quiet},${r + quiet}h1v1h-1z`;
    }
  }
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${total} ${total}" shape-rendering="crispEdges" role="img" aria-label="Neko Cloud 配對 QR Code"><rect width="${total}" height="${total}" fill="#FFFFFF"/><path d="${d}" fill="#1F1D1B"/></svg>`;
}
