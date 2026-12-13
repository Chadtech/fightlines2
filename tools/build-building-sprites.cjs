// Export buildings and supply objects independently of terrain and unit atlases.
const path = require("node:path");
const assert = require("node:assert/strict");
const sharp = require("sharp");
const root = path.resolve(__dirname, "..");

const tilePixels = 256;
const buildingMargin = 20;
const buildingPixels = tilePixels - 2 * buildingMargin;

async function checkSource(source, name) {
  const metadata = await sharp(source).metadata();
  const stats = await sharp(source).stats();
  assert.equal(metadata.width, metadata.height, `${name} source must be square`);
  assert(metadata.hasAlpha && !stats.isOpaque, `${name} needs transparent edges`);
}

async function writeTile({ input, outputPath, left, top }) {
  await sharp({ create: {
    width: tilePixels, height: tilePixels, channels: 4,
    background: { r: 0, g: 0, b: 0, alpha: 0 },
  }}).composite([{ input, left, top }])
    .png().toFile(path.resolve(root, outputPath));
}

async function exportSprite({ sourcePath, outputPath, name }) {
  const source = path.resolve(root, sourcePath);
  await checkSource(source, name);
  const input = await sharp(source)
    .trim({ background: "#00000000", threshold: 1 })
    .resize(232, 232, { fit: "contain", kernel: "lanczos3", background: "#00000000" })
    .png().toBuffer();
  await writeTile({ input, outputPath, left: 12, top: 12 });
  console.log(`Exported static illustrated ${name} in a 256px square cell.`);
}

async function visibleBounds(source) {
  const { data, info } = await sharp(source)
    .ensureAlpha().raw().toBuffer({ resolveWithObject: true });
  let left = info.width;
  let top = info.height;
  let right = -1;
  let bottom = -1;

  // Ignore the faint alpha specks that can surround illustrated masters.
  for (let y = 0; y < info.height; y++) {
    for (let x = 0; x < info.width; x++) {
      const alpha = data[(y * info.width + x) * info.channels + info.channels - 1];
      if (alpha >= 128) {
        left = Math.min(left, x);
        top = Math.min(top, y);
        right = Math.max(right, x);
        bottom = Math.max(bottom, y);
      }
    }
  }

  assert(right >= left && bottom >= top, "Building source has no visible artwork");
  return { left, top, width: right - left + 1, height: bottom - top + 1 };
}

async function exportBuilding({ sourcePath, outputPath, name, ruined = false }) {
  const source = path.resolve(root, sourcePath);
  await checkSource(source, name);
  const bounds = await visibleBounds(source);
  const height = ruined
    ? Math.round(buildingPixels * bounds.height / bounds.width)
    : buildingPixels;
  const input = await sharp(source)
    .extract(bounds)
    .resize(buildingPixels, height, { fit: "fill", kernel: "lanczos3" })
    .png().toBuffer();
  await writeTile({
    input,
    outputPath,
    left: buildingMargin,
    top: tilePixels - buildingMargin - height,
  });
  console.log(`Exported ${name} with a shared building foundation line.`);
}

async function main() {
  await exportSprite({
    sourcePath: "artwork/supplies/illustrated/fuel-drums-stack-v1.png",
    outputPath: "public/assets/fuel-drums-illustrated-v1.png",
    name: "fuel drums",
  });
  await exportBuilding({
    sourcePath: "artwork/buildings/illustrated/supply-depot-front-v3.png",
    outputPath: "public/assets/supply-depot-illustrated-v1.png",
    name: "supply depot",
  });
  await exportBuilding({
    sourcePath: "artwork/buildings/illustrated/fuel-depot-side-v4.png",
    outputPath: "public/assets/fuel-depot-illustrated-v4.png",
    name: "fuel depot",
  });
  await exportBuilding({
    sourcePath: "artwork/buildings/illustrated/destroyed-depot-v2.png",
    outputPath: "public/assets/destroyed-depot-illustrated-v1.png",
    name: "destroyed depot",
    ruined: true,
  });
  await exportBuilding({
    sourcePath: "artwork/buildings/illustrated/fortress-front-v2.png",
    outputPath: "public/assets/fortress-illustrated-v2.png",
    name: "fortress",
  });
  await exportBuilding({
    sourcePath: "design/buildings/refinery/left-flare-v1-connected.png",
    outputPath: "public/assets/refinery-left-flare.png",
    name: "refinery",
  });
  await exportBuilding({
    sourcePath: "design/buildings/refinery/left-flare-v1-connected-red-v2.png",
    outputPath: "public/assets/refinery-left-flare-red.png",
    name: "red refinery",
  });
  await exportBuilding({
    sourcePath: "design/buildings/refinery/left-flare-v1-connected-blue-v2.png",
    outputPath: "public/assets/refinery-left-flare-blue.png",
    name: "blue refinery",
  });
  await exportSprite({
    sourcePath: "artwork/supplies/illustrated/supply-crate-stack-side-v4.png",
    outputPath: "public/assets/supply-crate-illustrated-v1.png",
    name: "supply crate",
  });
}

if (require.main === module) {
  main().catch(error => { console.error(error); process.exitCode = 1; });
}

module.exports = { exportBuilding };
