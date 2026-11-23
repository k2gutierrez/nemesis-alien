#!/usr/bin/env node
/**
 * Converts any image into the format `AlienData` stores onchain: 24x24 RGB, 1728 bytes,
 * row-major, `0xRRGGBB` per pixel, background `#0B0E14`.
 *
 * Usage:
 *   node scripts/local/image-to-pixels.mjs art.png
 *   node scripts/local/image-to-pixels.mjs art.png --id 7 --out art7.hex
 *
 * Then, with the collection deployed:
 *   cast send $ALIEN "storePixelData(uint256,bytes)" 7 0x<printed> \
 *     --rpc-url http://127.0.0.1:8545 --private-key <key>
 *
 * Uses `sips` (macOS) only to decode/resize; the RGB conversion and the packing are done here so
 * the exact bytes are visible and reproducible.
 */
import { execFileSync } from "node:child_process";
import { readFileSync, writeFileSync, mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const SIZE = 24;
const BG = [0x0b, 0x0e, 0x14];

const args = process.argv.slice(2);
if (args.length === 0 || args[0].startsWith("--")) {
  console.error("usage: node scripts/local/image-to-pixels.mjs <image> [--id N] [--out file.hex]");
  process.exit(1);
}

const input = args[0];
const flag = (name, fallback) => {
  const i = args.indexOf(`--${name}`);
  return i === -1 ? fallback : args[i + 1];
};
const tokenId = flag("id", "1");
const outFile = flag("out", null);

// ---------------------------------------------------------------------------
// 1. Decode + resize with sips into an uncompressed BMP (trivial to parse).
// ---------------------------------------------------------------------------
const dir = mkdtempSync(join(tmpdir(), "nemesis-img-"));
const bmpPath = join(dir, "resized.bmp");

execFileSync("sips", ["-s", "format", "bmp", "-z", String(SIZE), String(SIZE), input, "--out", bmpPath], {
  stdio: "ignore",
});

// ---------------------------------------------------------------------------
// 2. Parse the BMP.
// ---------------------------------------------------------------------------
const bmp = readFileSync(bmpPath);
if (bmp.toString("ascii", 0, 2) !== "BM") throw new Error("not a BMP");

const dataOffset = bmp.readUInt32LE(10);
const width = bmp.readInt32LE(18);
const rawHeight = bmp.readInt32LE(22);
const bpp = bmp.readUInt16LE(28);
const compression = bmp.readUInt32LE(30);

if (compression !== 0) throw new Error(`unsupported BMP compression: ${compression}`);
if (width !== SIZE) throw new Error(`expected width ${SIZE}, got ${width}`);

const height = Math.abs(rawHeight);
const topDown = rawHeight < 0;
const bytesPerPixel = bpp / 8;
const rowSize = Math.ceil((bpp * width) / 32) * 4;

// ---------------------------------------------------------------------------
// 3. Build the 1728-byte blob, compositing alpha over the contract's background
//    so a transparent pixel becomes an exact background triple and gets skipped.
// ---------------------------------------------------------------------------
const pixels = Buffer.alloc(SIZE * SIZE * 3);

for (let y = 0; y < SIZE; y++) {
  const srcRow = topDown ? y : height - 1 - y;
  const rowStart = dataOffset + srcRow * rowSize;

  for (let x = 0; x < SIZE; x++) {
    const p = rowStart + x * bytesPerPixel;
    const b = bmp[p];
    const g = bmp[p + 1];
    const r = bmp[p + 2];
    const a = bytesPerPixel === 4 ? bmp[p + 3] / 255 : 1;

    const o = (y * SIZE + x) * 3;
    pixels[o] = Math.round(r * a + BG[0] * (1 - a));
    pixels[o + 1] = Math.round(g * a + BG[1] * (1 - a));
    pixels[o + 2] = Math.round(b * a + BG[2] * (1 - a));
  }
}

// ---------------------------------------------------------------------------
// 4. Report.
// ---------------------------------------------------------------------------
const hex = "0x" + pixels.toString("hex");
const drawn = [...Array(SIZE * SIZE).keys()].filter((i) => {
  const o = i * 3;
  return !(pixels[o] === BG[0] && pixels[o + 1] === BG[1] && pixels[o + 2] === BG[2]);
}).length;

const colours = new Set();
for (let i = 0; i < SIZE * SIZE; i++) {
  colours.add(pixels.readUIntBE(i * 3, 3));
}

if (outFile) {
  writeFileSync(outFile, hex + "\n");
}

console.log(`source      ${input}`);
console.log(`size        24x24 (${bpp}bpp source)`);
console.log(`bytes       ${pixels.length}`);
console.log(`drawn px    ${drawn} / 576 (${Math.round((drawn / 576) * 100)}%)`);
console.log(`colours     ${colours.size} distinct`);
console.log("");
if (outFile) console.log(`hex written ${outFile}`);
console.log(`cast send $ALIEN "storePixelData(uint256,bytes)" ${tokenId} ${hex.slice(0, 42)}... \\`);
console.log(`  --rpc-url http://127.0.0.1:8545 --private-key $PRIVATE_KEY`);
console.log("");
console.log("full hex:");
console.log(hex);
