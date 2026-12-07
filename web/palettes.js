// Match the palette size limits in palettes.x.
export const minStopCount = 2;
export const maxStopCount = 24;
export const defaultStopCount = 4;
const minColorDistance = .05;
const maxNeighborDistance = .15;
let fullPalette;

// An unwrapped hue path closes after a whole number of turns. OKLCH lets
// the lightness vary independently along that path.
const families = [
  {hues: [251, 312, 373, 438, 496, 547, 602, 660, 720, 783, 843, 910], turn: 720, chroma: .22},
  {hues: [276, 244, 208, 175, 153, 111, 74, 39, 5, -23, -47, -67], turn: -360, chroma: .17},
  {hues: [294, 323, 381, 412, 370, 399, 461, 523, 589, 651, 701, 682], turn: 360, chroma: .23},
];

function randomSequence(seed) {
  let state = seed;
  return () => {
    state = (Math.imul(state, 1664525) + 1013904223) >>> 0;
    return state / 4294967296;
  };
}

function hueAt(hues, turn, tone) {
  const count = hues.length;
  const position = tone * count;
  const i = Math.floor(position);
  const t = position - i;
  const a = i === 0 ? hues[count - 1] - turn : hues[i - 1];
  const b = hues[i];
  const c = i + 1 < count ? hues[i + 1] : hues[0] + turn;
  const d = i + 2 < count ? hues[i + 2] : hues[i + 2 - count] + turn;
  const left = (c - a) / 2, right = (d - b) / 2;
  return b + t * (left + t * (3 * (c - b) - 2 * left - right + t * (2 * (b - c) + left + right)));
}

function linearRgb(lightness, chroma, cosine, sine) {
  const a = chroma * cosine, b = chroma * sine;
  const l = (lightness + .3963377774 * a + .2158037573 * b) ** 3;
  const m = (lightness - .1055613458 * a - .0638541728 * b) ** 3;
  const s = (lightness - .0894841775 * a - 1.2914855480 * b) ** 3;
  return [
    4.0767416621 * l - 3.3077115913 * m + .2309699292 * s,
    -1.2684380046 * l + 2.6097574011 * m - .3413193965 * s,
    -.0041960863 * l - .7034186147 * m + 1.7076147010 * s,
  ];
}

function displayRgb(lightness, chroma, hue) {
  const radians = hue * Math.PI / 180;
  const cosine = Math.cos(radians), sine = Math.sin(radians);
  let low = 0, high = chroma;
  let rgb = linearRgb(lightness, chroma, cosine, sine);
  if (rgb.some(channel => channel < 0 || channel > 1)) {
    // Reduce chroma with lightness and hue held stable at the sRGB boundary.
    for (let i = 0; i < 12; i++) {
      const candidate = (low + high) / 2;
      rgb = linearRgb(lightness, candidate, cosine, sine);
      if (rgb.every(channel => channel >= 0 && channel <= 1)) low = candidate;
      else high = candidate;
    }
    rgb = linearRgb(lightness, low, cosine, sine);
  }
  return rgb.map(channel => Math.round(255 * (channel <= .0031308
    ? 12.92 * channel : 1.055 * channel ** (1 / 2.4) - .055)));
}

function paletteCandidates(random) {
  const family = families[Math.floor(random() * families.length)];
  const hues = family.hues.map(hue => hue + 54 * (random() - .5));
  const shift = 360 * random();
  const phase = 2 * Math.PI * random();
  const swing = 48 * (random() - .5);
  const dark = .40 + .07 * random(), bright = .78 + .07 * random();
  const gamma = .7 + .5 * random();
  const saturation = .8 + .4 * random();
  const candidateCount = 192;
  return Array.from({length: candidateCount}, (_, i) => {
    const tone = (i + random()) / candidateCount;
    const angle = 2 * Math.PI * tone;
    const hue = hueAt(hues, family.turn, tone) + shift + swing * Math.sin(2 * angle + phase)
      + 64 * (random() - .5);
    const light = (.5 - .5 * Math.cos(angle + phase)) ** gamma;
    const lightness = Math.max(dark, Math.min(bright, dark + (bright - dark) * light + .14 * (random() - .5)));
    const vividness = family.chroma * saturation * (1 - .55 * light ** 3) * (.7 + .3 * random());
    const rgb = displayRgb(lightness, vividness, hue);
    return {rgb, lab: oklab(rgb)};
  });
}

function oklab(rgb) {
  const [r, g, b] = rgb.map(channel => {
    const v = channel / 255;
    return v <= .04045 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4;
  });
  const l = Math.cbrt(.4122214708 * r + .5363325363 * g + .0514459929 * b);
  const m = Math.cbrt(.2119034982 * r + .6806995451 * g + .1073969566 * b);
  const s = Math.cbrt(.0883024619 * r + .2817188376 * g + .6299787005 * b);
  return [
    .2104542553 * l + .793617785 * m - .0040720468 * s,
    1.9779984951 * l - 2.428592205 * m + .4505937099 * s,
    .0259040371 * l + .7827717662 * m - .808675766 * s,
  ];
}

function distance(a, b) {
  return Math.hypot(a[0] - b[0], a[1] - b[1], a[2] - b[2]);
}

function selectColors(candidates) {
  const nearest = new Float64Array(candidates.length).fill(Infinity);
  const chosen = [candidates[0]];
  while (chosen.length < maxStopCount) {
    let best = -1;
    const last = chosen.at(-1);
    for (let i = 0; i < candidates.length; i++) {
      nearest[i] = Math.min(nearest[i], distance(last.lab, candidates[i].lab));
      if (nearest[i] < minColorDistance || nearest[i] > maxNeighborDistance) continue;
      if (best < 0 || nearest[i] > nearest[best]) best = i;
    }
    if (best < 0) return null;
    chosen.push(candidates[best]);
  }
  return chosen;
}

function orderTour(colors) {
  const distances = colors.map(a => colors.map(b => distance(a.lab, b.lab)));
  function score(tour) {
    let length = 0, longest = 0;
    for (let i = 0; i < tour.length; i++) {
      const edge = distances[tour[i]][tour[(i + 1) % tour.length]];
      length += edge;
      longest = Math.max(longest, edge);
    }
    return length + 2 * longest;
  }

  let best, bestScore = Infinity;
  // Try a nearest-neighbor tour from each color before improving its edges.
  for (let start = 0; start < colors.length; start++) {
    const remaining = colors.map((_, i) => i);
    const tour = remaining.splice(start, 1);
    while (remaining.length) {
      const row = distances[tour.at(-1)];
      let next = 0;
      for (let i = 1; i < remaining.length; i++) {
        if (row[remaining[i]] < row[remaining[next]]) next = i;
      }
      tour.push(remaining.splice(next, 1)[0]);
    }
    const cost = score(tour);
    if (cost < bestScore) {
      best = tour;
      bestScore = cost;
    }
  }
  // Reverse a section to replace two edges when that improves the closed tour.
  for (;;) {
    const prior = best;
    for (let left = 1; left < prior.length - 1; left++) {
      for (let right = left + 1; right < prior.length; right++) {
        const trial = [...prior.slice(0, left), ...prior.slice(left, right + 1).reverse(), ...prior.slice(right + 1)];
        const cost = score(trial);
        if (cost + 1e-9 < bestScore) {
          best = trial;
          bestScore = cost;
        }
      }
    }
    if (best === prior) break;
  }
  const anchor = best.indexOf(0);
  return [...best.slice(anchor), ...best.slice(0, anchor)].map(index => colors[index]);
}

function simplifyTour(stops) {
  let length = 0;
  for (let i = 0; i < stops.length; i++) {
    stops[i].position = length;
    length += distance(stops[i].lab, stops[(i + 1) % stops.length].lab);
  }
  for (const stop of stops) stop.position = Math.fround(stop.position / length);
  const remaining = stops.slice();
  while (remaining.length > minStopCount) {
    let best = 1, bestScore = Infinity;
    // Keep the first stop at phase zero so the slider never rotates the palette.
    for (let i = 1; i < remaining.length; i++) {
      const left = remaining[i - 1], middle = remaining[i], right = remaining[(i + 1) % remaining.length];
      const end = i + 1 === remaining.length ? 1 : right.position;
      const t = (middle.position - left.position) / (end - left.position);
      const blend = left.rgb.map((channel, j) => channel + t * (right.rgb[j] - channel));
      const score = distance(middle.lab, oklab(blend)) + .5 * distance(left.lab, right.lab);
      if (score < bestScore) {
        best = i;
        bestScore = score;
      }
    }
    remaining.splice(best, 1)[0].minCount = remaining.length + 1;
  }
  for (const stop of remaining) stop.minCount = minStopCount;
  return stops;
}

function generatePalette(seed) {
  const random = randomSequence(seed);
  for (let attempt = 0; attempt < 8; attempt++) {
    const colors = selectColors(paletteCandidates(random));
    if (colors) return simplifyTour(orderTour(colors));
  }
  // The startup seed supplies a valid loop if a random candidate cloud is too sparse.
  return simplifyTour(orderTour(selectColors(paletteCandidates(randomSequence(0)))));
}

function adjustContrast(stop, contrast) {
  if (contrast === 100) return stop.rgb;
  // Curve only OKLab lightness inside a bounded range around its midpoint.
  const floor = .36, span = .53, gain = contrast / 100;
  const [lightness, a, b] = stop.lab;
  const tone = Math.max(0, Math.min(1, (lightness - floor) / span));
  const above = tone ** gain, below = (1 - tone) ** gain;
  return displayRgb(floor + span * above / (above + below),
    Math.hypot(a, b), Math.atan2(b, a) * 180 / Math.PI);
}

export function paletteWithStops(seed, count, contrast = 100) {
  if (!fullPalette || fullPalette.seed !== seed) {
    fullPalette = {seed, stops: generatePalette(seed)};
  }
  const stops = fullPalette.stops.filter(stop => stop.minCount <= count);
  const colors = new Uint8Array(stops.length * 4);
  const positions = new Float32Array(stops.length);
  stops.forEach((stop, i) => {
    colors.set([...adjustContrast(stop, contrast), 255], i * 4);
    positions[i] = stop.position;
  });
  return {colors, positions};
}

export function paletteGradient({colors, positions}) {
  const size = positions.length;
  const stops = [];
  // The preview is twice as wide as its window. Each repeat spans one window.
  for (let i = 0; i <= size; i++) {
    const offset = (i % size) * 4;
    const position = i === size ? 1 : positions[i];
    stops.push(`rgb(${colors[offset]} ${colors[offset + 1]} ${colors[offset + 2]}) ${50 * position}%`);
  }
  return stops.join(', ');
}
