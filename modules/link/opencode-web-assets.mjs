// Usage: node opencode-web-assets.mjs EXECUTABLE OUTPUT_DIR
//
// Unpacks the web UI embedded in an official OpenCode executable, which is only
// read as data. Upstream's packages/cli/src/app-archive.ts defines the format:
// a little-endian u32 index length, a JSON index of name -> [offset, length],
// then the Brotli-compressed assets, with offsets relative to the index's end.
import fs from "node:fs";
import path from "node:path";
import { brotliDecompressSync } from "node:zlib";

// Assets are sorted by name, so LICENSE always opens the index.
const INDEX_MARKER = '{"LICENSE":[0,';
const REQUIRED_ASSETS = ["index.html", "boot.js", "app.js", "app_bg.wasm"];

function isSafeName(name) {
  return (
    !/[\\\0]/.test(name) &&
    name
      .split("/")
      .every((part) => part !== "" && part !== "." && part !== "..")
  );
}

// Returns [name, compressed bytes] pairs, or undefined if no valid archive has
// its index at `start`.
function readArchive(binary, start) {
  if (start < 4) return;
  const bodyStart = start + binary.readUInt32LE(start - 4);
  if (bodyStart > binary.length) return;

  let index;
  try {
    index = JSON.parse(binary.toString("utf8", start, bodyStart));
  } catch {
    return;
  }

  const assets = [];
  let expectedOffset = 0;
  for (const [name, range] of Object.entries(index)) {
    if (!isSafeName(name) || !Array.isArray(range) || range.length !== 2)
      return;
    const [offset, length] = range;
    if (
      offset !== expectedOffset ||
      !Number.isSafeInteger(length) ||
      length <= 0
    )
      return;
    expectedOffset += length;
    if (bodyStart + expectedOffset > binary.length) return;
    assets.push([
      name,
      binary.subarray(bodyStart + offset, bodyStart + expectedOffset),
    ]);
  }
  return assets;
}

const [executable, outputDir] = process.argv.slice(2);
if (!executable || !outputDir) {
  throw new Error("usage: opencode-web-assets.mjs EXECUTABLE OUTPUT_DIR");
}

const binary = fs.readFileSync(executable);
const archives = [];
for (
  let start = binary.indexOf(INDEX_MARKER);
  start !== -1;
  start = binary.indexOf(INDEX_MARKER, start + 1)
) {
  const archive = readArchive(binary, start);
  if (archive) archives.push(archive);
}
if (archives.length !== 1) {
  throw new Error(
    `expected exactly one valid web archive, found ${archives.length}`,
  );
}

const [assets] = archives;
const names = new Set(assets.map(([name]) => name));
const missing = REQUIRED_ASSETS.filter((name) => !names.has(name));
if (missing.length > 0) {
  throw new Error(`web archive is missing ${missing.join(", ")}`);
}

for (const [name, compressed] of assets) {
  const target = path.join(outputDir, name);
  fs.mkdirSync(path.dirname(target), { recursive: true });
  fs.writeFileSync(target, brotliDecompressSync(compressed), { flag: "wx" });
}
console.log(`extracted ${assets.length} web assets`);
