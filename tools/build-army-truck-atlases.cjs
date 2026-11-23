const assert = require("node:assert/strict");
const fs = require("node:fs/promises");
const path = require("node:path");
const sharp = require("sharp");
const { truckIdleDrops, truckIdlePose } = require("./truck-idle-rig.cjs");

const root = path.resolve(__dirname, "..");
const design = path.join(root, "design/trucks");
const runtime = path.join(root, "public/assets/army-trucks-v1");
const cell = 256;
const footprint = 232;
const ground = 240;
// Only tires extend this far down the resting artwork. Hold the full tread
// outline here, including painted edges beyond the traced cutouts.
const fixedBelow = 212;
const teams = ["red", "blue"];

// Tire cutouts and fender reference pixels use 256px cell coordinates.
const armies = [
  {
    style: "amazon-corporate",
    version: 1,
    wheels: [
      { x: 63, y: 199, radius: 42 },
      { x: 179, y: 199, radius: 42 },
    ],
    wheelPaths: [
      "M 17 244 L 21 200 C 21 181 33 165 49 160 C 57 157 66 156 73 158 C 91 160 103 177 104 196 L 112 244 Z",
      "M 133 244 L 138 200 C 138 181 150 165 166 160 C 173 157 183 156 190 158 C 207 160 219 177 220 196 L 228 244 Z",
    ],
    fenderSamples: [{ x: 44, y: 155 }, { x: 139, y: 179 }],
  },
  {
    style: "chaos-cultist",
    version: 4,
    wheels: [
      { x: 65, y: 202, radius: 39 },
      { x: 171, y: 203, radius: 38 },
    ],
    wheelPaths: [
      "M 23 244 L 27 204 C 27 188 34 176 46 168 C 54 163 61 161 68 161 C 85 162 99 176 101 194 L 109 244 Z",
      "M 130 244 L 134 204 C 134 188 141 175 154 167 C 162 162 168 161 175 162 C 192 163 206 177 208 195 L 216 244 Z",
    ],
    fenderSamples: [{ x: 31, y: 175 }, { x: 192, y: 164 }],
  },
  {
    style: "communist-china",
    version: 6,
    wheels: [
      { x: 65, y: 200, radius: 39 },
      { x: 183, y: 199, radius: 41 },
    ],
    wheelPaths: [
      "M 22 244 L 27 202 C 28 185 38 173 51 168 C 60 164 69 164 77 168 C 91 173 99 183 101 197 L 108 244 Z",
      "M 142 244 L 148 201 C 149 188 156 176 168 170 C 178 164 187 164 195 167 C 209 172 217 181 220 196 L 226 244 Z",
    ],
    fenderSamples: [{ x: 62, y: 158 }, { x: 182, y: 158 }],
  },
  {
    style: "imperial-japan",
    version: 1,
    wheels: [
      { x: 64, y: 200, radius: 41 },
      { x: 181, y: 200, radius: 41 },
    ],
    wheelPaths: [
      "M 20 244 L 24 202 C 24 184 34 170 49 163 C 57 159 66 158 74 160 C 91 163 103 178 104 197 L 111 244 Z",
      "M 135 244 L 141 203 C 141 184 151 169 166 163 C 174 159 183 158 191 160 C 207 164 219 177 221 196 L 228 244 Z",
    ],
    fenderSamples: [{ x: 88, y: 159 }, { x: 206, y: 160 }],
  },
  {
    style: "nazi-germany",
    version: 2,
    wheels: [
      { x: 63, y: 202, radius: 39 },
      { x: 181, y: 201, radius: 40 },
    ],
    wheelPaths: [
      "M 20 244 L 25 204 C 25 187 34 174 47 167 C 54 163 62 161 70 162 C 88 164 100 178 101 196 L 108 244 Z",
      "M 137 244 L 142 204 C 142 187 151 172 166 165 C 174 161 182 160 189 161 C 206 164 219 179 220 197 L 227 244 Z",
    ],
    fenderSamples: [{ x: 85, y: 164 }, { x: 208, y: 165 }],
  },
  {
    style: "united-states",
    version: 5,
    wheels: [
      { x: 66, y: 195, radius: 44 },
      { x: 185, y: 196, radius: 44 },
    ],
    wheelPaths: [
      "M 20 244 L 24 202 C 25 186 32 175 43 167 C 50 161 58 159 64 159 C 76 158 88 164 96 176 C 103 186 104 199 104 207 L 110 244 Z",
      "M 141 244 L 146 205 C 146 191 151 180 162 171 C 168 164 177 160 186 159 C 199 158 211 165 220 176 C 227 185 228 198 228 207 L 236 244 Z",
    ],
    fenderSamples: [{ x: 62, y: 145 }, { x: 182, y: 145 }],
  },
];

function canvas(width, height) {
  return sharp({ create: { width, height, channels: 4, background: "#0000" } });
}

async function visibleBounds(file) {
  const { data: alpha, info } = await sharp(file)
    .extractChannel("alpha")
    .raw()
    .toBuffer({ resolveWithObject: true });
  let left = info.width;
  let top = info.height;
  let right = -1;
  let bottom = -1;
  for (let y = 0; y < info.height; y++) {
    for (let x = 0; x < info.width; x++) {
      // Ignore stray near-transparent pixels outside the painted outline.
      if (alpha[y * info.width + x] < 32) continue;
      left = Math.min(left, x);
      top = Math.min(top, y);
      right = Math.max(right, x);
      bottom = Math.max(bottom, y);
    }
  }
  assert(right >= left && bottom >= top, `${file}: missing truck silhouette`);
  return { left, top, right, bottom };
}

async function boardMasters(files) {
  const bounds = await Promise.all(files.map(visibleBounds));
  // Apply one crop, scale, and ground line to both colors.
  const left = Math.min(...bounds.map(box => box.left));
  const top = Math.min(...bounds.map(box => box.top));
  const width = Math.max(...bounds.map(box => box.right)) - left + 1;
  const height = Math.max(...bounds.map(box => box.bottom)) - top + 1;
  const scale = footprint / Math.max(width, height);
  const spriteWidth = Math.round(width * scale);
  const spriteHeight = Math.round(height * scale);

  return Promise.all(files.map(async file => {
    const input = await sharp(file)
      .extract({ left, top, width, height })
      .resize(spriteWidth, spriteHeight, { fit: "fill" })
      .png()
      .toBuffer();
    return canvas(cell, cell).composite([{
      input,
      left: Math.floor((cell - spriteWidth) / 2),
      top: ground - spriteHeight,
    }]).png().toBuffer();
  }));
}

async function checkPoses(poses, { wheels, style, fenderSamples }) {
  const pixels = await Promise.all(poses.map(pose => sharp(pose).ensureAlpha().raw().toBuffer()));
  const [rest] = pixels;
  // The moving fender may cover the upper tire, but the hub stays planted.
  const wheelOverlap = Math.max(...truckIdleDrops);
  for (const [index, frame] of pixels.entries()) {
    if (index === 0) continue;
    assert(!frame.equals(pixels[index - 1]), `${style}: consecutive poses are identical`);
    assert(frame.subarray((ground - 4) * cell * 4).equals(rest.subarray((ground - 4) * cell * 4)),
      `${style}: wheel contact points moved`);
    for (const { x, y, radius } of wheels) {
      const core = radius - 10 - wheelOverlap;
      for (let row = y - core; row <= y + core; row++) {
        for (let column = x - core; column <= x + core; column++) {
          if ((column - x) ** 2 + (row - y) ** 2 >= core ** 2) continue;
          const offset = (row * cell + column) * 4;
          assert.equal(frame.readUInt32LE(offset), rest.readUInt32LE(offset), `${style}: tire moved`);
        }
      }
    }
    for (const { x, y } of fenderSamples) {
      const source = (y * cell + x) * 4;
      const translated = ((y + truckIdleDrops[index]) * cell + x) * 4;
      // SVG compositing can round nearly opaque paint by a few channel levels.
      for (let channel = 0; channel < 4; channel++) {
        assert(Math.abs(frame[translated + channel] - rest[source + channel]) <= 3,
          `${style}: wheel covers the painted fender at (${x}, ${y})`);
      }
    }
  }
}

async function build(army) {
  const files = teams.map(team =>
    path.join(design, army.style, `concept-v${army.version}-${team}.png`));
  const masters = await boardMasters(files);
  const rig = { wheelPaths: army.wheelPaths, fixedBelow };
  const rows = await Promise.all(masters.map(async master => {
    const poses = await Promise.all(truckIdleDrops.map((_, frame) =>
      sharp(truckIdlePose(master, frame, rig)).png().toBuffer()));
    await checkPoses(poses, army);
    return poses;
  }));
  const layers = rows.flatMap((poses, row) =>
    poses.map((input, column) => ({ input, left: column * cell, top: row * cell })));
  await canvas(cell * truckIdleDrops.length, cell * teams.length)
    .composite(layers)
    .png()
    .toFile(path.join(runtime, army.style + ".png"));
}

async function main() {
  await fs.mkdir(runtime, { recursive: true });
  await Promise.all(armies.map(build));
  console.log("Exported six army truck atlases with red and blue teams, four suspension poses, and planted wheels.");
}

main().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
