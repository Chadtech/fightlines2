const boardTruckWheels = [
  { x: 60, y: 199, radius: 41 },
  { x: 177, y: 199, radius: 41 },
];

const truckIdleDrops = [0, 4, 8, 4];

function truckIdlePose(master, frame, {
  wheels = boardTruckWheels,
  fixedBelow,
  wheelPaths,
} = {}) {
  const drop = truckIdleDrops[frame];
  const cutouts = wheelPaths
    ? wheelPaths.map(outline => `<path d="${outline}"/>`)
    : wheels.map(({ x, y, radius }) => `<circle cx="${x}" cy="${y}" r="${radius}"/>`);
  const base = fixedBelow === undefined
    ? ""
    : `<rect y="${fixedBelow}" width="256" height="${256 - fixedBelow}"/>`;
  const tireShapes = cutouts.join("") + base;
  const image = `<image width="256" height="256" href="data:image/png;base64,${master.toString("base64")}"/>`;
  const body = `<g transform="translate(0 ${drop})"><g mask="url(#body)">${image}</g></g>`;
  const tires = `<g clip-path="url(#wheels)">${image}</g>`;
  let layers = body + tires;
  // Traced tires sit behind the fenders as the chassis compresses.
  if (wheelPaths) layers = drop === 0 ? image : tires + body;

  return Buffer.from(`
    <svg xmlns="http://www.w3.org/2000/svg" width="256" height="256" viewBox="0 0 256 256">
      <defs>
        <mask id="body">
          <rect width="256" height="256" fill="white"/>
          <g fill="black">${tireShapes}</g>
        </mask>
        <clipPath id="wheels">${tireShapes}</clipPath>
      </defs>
      ${layers}
    </svg>`);
}

module.exports = { boardTruckWheels, truckIdleDrops, truckIdlePose };
