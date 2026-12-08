import {PaletteImages} from './palette-images.js';
import {mountFooter, initialColors} from './footer.js';
// Progressive Mandelbrot viewer. A moving pan has a provisional coarse pass.
// All settled detail passes share one iteration ceiling.
const canvas = document.querySelector('canvas');
const viewport = document.querySelector('main');
const errorNotice = document.querySelector('#viewer-error');
let {palette, fragment: paletteFragment} = initialColors(canvas);
const paletteImages = new PaletteImages(palette);
const screen = paletteImages.context(canvas, {alpha: false});
const replay = document.querySelector('#replay');
const panel = document.querySelector('#panel');
const fade = document.querySelector('#fade');
let controls;
const zoomSlider = viewport.querySelector('.zoom-slider');
const query = new URLSearchParams(location.search);
const maximumLimit = 65536;
const panPreviewLimit = 2048;
const settings = {};
for (const key of ['spacing', 'updates', 'iterations', 'fade', 'blur'])
  settings[key] = Number(document.getElementById(key).value);
for (const key of ['spacing', 'updates', 'iterations']) {
  const select = document.getElementById(key);
  if (key === 'iterations' && !query.has('test')) {
    settings.iterations = maximumLimit;
    select.closest('label').hidden = true;
    continue;
  }
  if ([...select.options].some(option => option.value === query.get(key)))
    settings[key] = Number(query.get(key));
}
for (const key of ['fade', 'blur']) {
  const input = document.getElementById(key);
  const value = Number(query.get(key));
  if (query.has(key) && Number.isFinite(value) && value >= Number(input.min) && value <= Number(input.max))
    settings[key] = value;
}
let density, width, height, gridWidth, gridHeight, homeScale;
function measureCanvas() {
  density = Math.min(2, Math.max(1, devicePixelRatio));
  const rect = canvas.getBoundingClientRect();
  const w = Math.max(1, Math.round(rect.width * density));
  const h = Math.max(1, Math.round(rect.height * density));
  if (width === w && height === h) return false;
  width = canvas.width = w;
  height = canvas.height = h;
  // Include a complete coarse cell beyond the last visible sample for interpolation.
  gridWidth = Math.ceil(width / 32) * 32;
  gridHeight = Math.ceil(height / 32) * 32;
  homeScale = Math.max(4 / width, 3 / height);
  return true;
}
// Size a linked fullscreen replay before snapping its center to the sample grid.
if (window.parent !== window) viewport.classList.add('embedded');
if (query.has('fullscreen')) viewport.classList.add('expanded');
// A shared link opens the viewer filling the browser window.
else if (query.has('page')) viewport.classList.add('page');
measureCanvas();
const cache = [];
const workers = [];
const interruptedSampleBudget = 64 * 1024 * 1024;
let collecting, interrupted, reusedPoints = 0;

// Checkpoints stay in the worker that computed them. The page owns the
// allocation budget and routes later waves for the same rectangle back there.
const orbitBudget = 64 * 1024 * 1024;
const auditOrbits = query.has('test') && query.has('audit-orbits');
let orbitCache, checkpointKernelAvailable = true, resumedOrbits = 0, terminalOrbits = 0;
function releaseOrbits() {
  if (!orbitCache) return;
  for (const worker of workers) worker.postMessage({releaseOrbits: true});
  orbitCache = null;
}

function startOrbitCache(view, limit) {
  if (orbitCache && (limit <= orbitCache.limit || !sameView(view, orbitCache.view) ||
      view.offsetX !== orbitCache.view.offsetX || view.offsetY !== orbitCache.view.offsetY ||
      gridWidth !== orbitCache.width || gridHeight !== orbitCache.height)) releaseOrbits();
  if (orbitCache) orbitCache.limit = limit;
  else if (limit < maximumLimit && checkpointKernelAvailable)
    orbitCache = {view, limit, width: gridWidth, height: gridHeight, bytes: 0, workerBytes: new Map(), owners: new Map()};
}

function orbitKey(job) {
  return [job.indices ? 'selected' : 'strided', job.x, job.y, job.width, job.height, job.stride].join('/');
}

// Keep one slot per grid point. After a pan, overlapping world coordinates
// still map to the same slots. A generation tag distinguishes old and new data.
function beginSampleGrid(view, iterations, pitch, rows) {
  const count = pitch * rows;
  if (count * 5 > interruptedSampleBudget ||
      Math.max(Math.abs(view.left), Math.abs(view.top),
               Math.abs(view.left + pitch), Math.abs(view.top + rows)) >= 2 ** 52) {
    interrupted = null;
    return null;
  }
  if (interrupted && (interrupted.pitch !== pitch || interrupted.rows !== rows ||
      interrupted.view.scale !== view.scale || interrupted.iterations !== iterations ||
      interrupted.view.offsetX !== view.offsetX || interrupted.view.offsetY !== view.offsetY)) interrupted = null;
  const samples = interrupted?.samples ?? new Float32Array(count);
  const tags = interrupted?.tags ?? new Uint8Array(count);
  if (interrupted?.tag === 255) {
    tags.fill(0);
    interrupted = null;
  }
  const wrap = (n, size) => (n % size + size) % size;
  return {view, iterations, pitch, rows, samples, tags, tag: (interrupted?.tag ?? 0) + 1,
    shiftX: wrap(view.left, pitch), shiftY: wrap(view.top, rows), received: false};
}

function sampleSlot(grid, x, y) {
  const col = grid.shiftX + x, row = grid.shiftY + y;
  return (row < grid.rows ? row : row - grid.rows) * grid.pitch +
         (col < grid.pitch ? col : col - grid.pitch);
}

function rememberJob(job, values) {
  if (!collecting) return;
  const {width, stride, indices} = job;
  for (let i = 0; i < values.length; i++) {
    const index = indices ? indices[i] : i;
    const at = sampleSlot(collecting, job.x + index % width * stride,
      job.y + Math.floor(index / width) * stride);
    collecting.samples[at] = values[i];
    collecting.tags[at] = collecting.tag;
  }
  collecting.received = true;
}

function savedJobSamples(job) {
  if (!interrupted || !collecting) return;
  const {width, height, stride, indices} = job;
  const {pitch, rows, tag, tags, samples} = interrupted;
  const x = collecting.view.left - interrupted.view.left + job.x;
  const y = collecting.view.top - interrupted.view.top + job.y;
  if (x >= pitch || y >= rows || x + (width - 1) * stride < 0 || y + (height - 1) * stride < 0) return;
  const count = indices?.length ?? width * height;
  let saved, hits = 0;
  for (let i = 0; i < count; i++) {
    const index = indices ? indices[i] : i;
    const col = x + index % width * stride, row = y + Math.floor(index / width) * stride;
    if (col < 0 || col >= pitch || row < 0 || row >= rows) continue;
    const at = sampleSlot(interrupted, col, row);
    if (tags[at] !== tag) continue;
    saved ??= new Float32Array(count).fill(NaN);
    saved[i] = samples[at];
    hits++;
  }
  reusedPoints += hits;
  return saved;
}
let animation = 0, generation = 0, navigationFrame = 0, saveTimer = 0;
let pump = () => {}, workerFailure = () => {};
let visibleView, backing, displayedCamera, navigationMargin;
const interruptedViews = [];
const sampleSize = layer => layer.view.scale * (layer.step ?? 1);
function detailLayers() {
  const layers = [...cache, ...interruptedViews, backing].filter(Boolean);
  return [...new Set(layers.flatMap(layer => layer.detail ? [layer, layer.detail] : [layer]))]
    .sort((a, b) => sampleSize(b) - sampleSize(a));
}

// Extract the binary exponent directly: log2 can round up just below a
// power of two. Subnormal doubles have uniform spacing all the way to zero.
const exponent = new DataView(new ArrayBuffer(8));
function coordinateSpacing(magnitude) {
  exponent.setFloat64(0, magnitude);
  const biased = (exponent.getUint32(0) >>> 20) & 2047;
  return biased ? 2 ** (biased - 1075) : Number.MIN_VALUE;
}

function centered(real, imaginary, scale) {
  scale = Math.min(homeScale, Math.max(scale, Number.MIN_VALUE));
  // At a binade boundary use the coarser side when it is actually on screen.
  let floor = coordinateSpacing(Math.max(Math.abs(real), Math.abs(imaginary)));
  scale = Math.max(scale, floor);
  do {
    const extent = Math.max(Math.abs(real) + width / 2 * scale, Math.abs(imaginary) + height / 2 * scale);
    floor = coordinateSpacing(extent);
    if (scale >= floor) break;
    scale = floor;
  } while (true);
  const margin = homeScale - scale;
  real = Math.max(-0.5 - width * margin / 2, Math.min(-0.5 + width * margin / 2, real));
  imaginary = Math.max(-height * margin / 2, Math.min(height * margin / 2, imaginary));
  const left = Math.round(real / scale - width / 2), top = Math.round(-imaginary / scale - height / 2);
  // A half-integer grid index rounds to an integer beyond 2^52. At that
  // depth sample integer centers consistently across all jobs on this axis.
  const offset = (start, count) => scale === Number.MIN_VALUE ||
    Math.max(Math.abs(start), Math.abs(start + count)) >= 2 ** 52 ? 0 : 0.5;
  return {scale, left, top, offsetX: offset(left, gridWidth), offsetY: offset(top, gridHeight)};

}

function readView() {
  const hash = new URLSearchParams(location.hash.slice(1));
  const value = hash.get('view');
  const params = value?.split(',').map(Number);
  const savedScale = Number(hash.get('scale'));
  if (params?.length >= 2 && params.slice(0, 2).every(Number.isFinite) && Number.isFinite(savedScale) && savedScale > 0)
    return centered(params[0], params[1], savedScale);
  if (params?.length === 3 && params.every(Number.isFinite) && params[2] >= 1)
    return centered(params[0], params[1], params[2] <= 1 + 4 * Number.EPSILON ? homeScale : homeScale / params[2]);
  return centered(-0.5, 0, homeScale);
}
let camera = readView();
// Opening another shared fragment in this tab starts the linked camera and palette.
window.addEventListener('hashchange', () => location.reload());

function sameView(a, b) {
  return a.left === b.left && a.top === b.top && a.scale === b.scale;
}

// All inputs to this blend are opaque. Prepare it before the time fade so
// changing spatial softness cannot change the opacity of a refinement pass.
const softened = new WeakMap();
const expandedPreviews = new WeakMap();
function expandedPreview(image, copies) {
  if (copies === 1) return image;
  let sizes = expandedPreviews.get(image);
  if (!sizes) expandedPreviews.set(image, sizes = new Map());
  if (!sizes.has(copies)) {
    const expanded = new OffscreenCanvas(image.width * copies, image.height * copies);
    const ctx = paletteImages.context(expanded);
    ctx.imageSmoothingEnabled = false;
    ctx.drawImage(image, 0, 0, expanded.width, expanded.height);
    sizes.set(copies, expanded);
  }
  return sizes.get(copies);
}
function drawCoarsePreview(ctx, image, x, y, w, h) {
  const amount = settings.blur / 100;
  if (amount === 1 || (w === image.width && h === image.height && Number.isInteger(x) && Number.isInteger(y))) {
    ctx.drawImage(image, x, y, w, h);
    return;
  }
  ctx.save();
  if (amount > 0 && amount < 1) {
    // Repeating each texel N times before linear interpolation confines
    // the color ramp to 1/N of a cell, without a step at its midpoint.
    const footprint = Math.max(w / image.width, h / image.height);
    const limit = Math.max(1, Math.min(Math.ceil(footprint),
      Math.floor(Math.sqrt(4194304 / (image.width * image.height)))));
    const narrow = Math.min(limit, Math.ceil(1 / amount));
    const wide = Math.min(narrow, Math.max(1, Math.floor(1 / amount)));
    ctx.imageSmoothingEnabled = true;
    ctx.drawImage(expandedPreview(image, narrow), x, y, w, h);
    if (wide !== narrow) {
      ctx.globalAlpha *= (amount - 1 / narrow) / (1 / wide - 1 / narrow);
      ctx.drawImage(expandedPreview(image, wide), x, y, w, h);
    } else if (amount < 1 / narrow) {
      // Transitions narrower than the available grid approach nearest sampling.
      ctx.imageSmoothingEnabled = false;
      ctx.globalAlpha *= 1 - amount * narrow;
      ctx.drawImage(image, x, y, w, h);
    }
    ctx.restore();
    return;
  }
  ctx.imageSmoothingEnabled = amount >= 1;
  ctx.drawImage(image, x, y, w, h);
  if (amount > 0) {
    let source = image;
    if (amount > 1) {
      source = softened.get(image);
      if (!source) {
        source = new OffscreenCanvas(Math.ceil(image.width / 2), Math.ceil(image.height / 2));
        paletteImages.context(source).drawImage(image, 0, 0, source.width, source.height);
        softened.set(image, source);
      }
    }
    ctx.imageSmoothingEnabled = true;
    ctx.globalAlpha *= amount > 1 ? amount - 1 : amount;
    ctx.drawImage(source, x, y, w, h);
  }
  ctx.restore();
}

function projectedBounds(layer, view) {
  const ratio = layer.view.scale / view.scale;
  const step = layer.step ?? 1;
  const origin = (1 - step) / 2;
  const w = layer.image.width * step * ratio, h = layer.image.height * step * ratio;
  const x = (layer.view.left + origin) * ratio - view.left;
  const y = (layer.view.top + origin) * ratio - view.top;
  return {x, y, w, h};
}

function covers(layer, view) {
  if (!layer) return false;
  const {x, y, w, h} = projectedBounds(layer, view);
  return x <= 0 && y <= 0 && x + w >= width && y + h >= height;
}

let framePending = false, drawnFrames = 0, rateStart = performance.now();
function countDraw(ctx) {
  if (ctx !== screen || framePending) return;
  framePending = true;
  requestAnimationFrame(() => { framePending = false; drawnFrames++; });
}
function updateRates() {
  const now = performance.now();
  const fps = Math.round(1000 * drawnFrames / Math.max(1, now - rateStart));
  document.querySelector('#rates').textContent = fps + ' FPS';
  drawnFrames = 0;
  rateStart = now;
}
updateRates();
setInterval(updateRates, 1000);

function project(ctx, layer, view) {
  countDraw(ctx);
  const {x, y, w, h} = projectedBounds(layer, view);
  if (!Number.isFinite(x + y + w + h) || x >= width || y >= height || x + w <= 0 || y + h <= 0) return;
  if (layer.step > 1) drawCoarsePreview(ctx, layer.image, x, y, w, h);
  else ctx.drawImage(layer.image, x, y, w, h);
}

function featherEdges(ctx, bandX, bandY) {
  const {width, height} = ctx.canvas;
  ctx.save();
  ctx.globalCompositeOperation = 'destination-in';
  for (const [x, y, band] of [[width, 0, bandX], [0, height, bandY]]) {
    const end = Math.min(0.5, band / (x || y));
    const mask = ctx.createLinearGradient(0, 0, x, y);
    mask.addColorStop(0, 'transparent');
    mask.addColorStop(end, 'black');
    mask.addColorStop(1 - end, 'black');
    mask.addColorStop(1, 'transparent');
    ctx.fillStyle = mask;
    ctx.fillRect(0, 0, width, height);
  }
  ctx.restore();
}

// Sample beyond the viewport so a wheel step can expose real colors immediately.
let marginPreview, refinedMargin, marginWorker, marginPending = false, nextMargin;
function prepareMargin(view, overlaps, pixels, refine = false, motion = null) {
  if (pixels) paletteImages.refresh(pixels);
  const step = motion ? Math.max(2, settings.spacing / 2) : refine ? 4 : Math.max(16, settings.spacing * 2);
  if (marginPending) {
    nextMargin = () => {
      if (sameView(view, camera)) prepareMargin(view, overlaps, pixels, refine);
    };
    return;
  }
  const existing = refine ? refinedMargin : marginPreview;
  if (!motion && existing && (refine ? sameView(existing.center, view) :
      covers(existing, view) && existing.view.scale === view.scale &&
      Math.abs(view.left - existing.center.left) < width / 2 &&
      Math.abs(view.top - existing.center.top) < height / 2)) return;
  const padX = motion ? Math.ceil(width / 4) : refine ? Math.min(96, Math.ceil(width / 8)) : width;
  const padY = motion ? Math.ceil(height / 4) : refine ? Math.min(96, Math.ceil(height / 8)) : height;
  const origin = {...view, left: view.left - padX, top: view.top - padY};
  const cols = Math.ceil((width + 2 * padX) / step) + 1;
  const rows = Math.ceil((height + 2 * padY) / step) + 1;
  const iterations = settings.iterations;
  marginWorker ??= new Worker(new URL('./still-worker.js', import.meta.url), {type: 'module'});
  // Margin samples in the overlap already have a color on the new grid.
  const image = new OffscreenCanvas(cols, rows);
  const ctx = paletteImages.context(image);
  let jobs = [{x: -padX, y: -padY, width: cols, height: rows, stride: step}];
  if (motion) {
    const inside = projectedBounds(motion.origin, view);
    jobs = excludeCached(jobs[0], inside);
  }
  if (overlaps.length) {
    const data = ctx.createImageData(cols, rows);
    const colors = new Uint32Array(data.data.buffer);
    const indices = new Uint32Array(cols * rows).fill(0xffffffff);
    for (const rect of overlaps) {
      jobs = jobs.flatMap(job => excludeCached(job, rect));
      const firstCol = Math.ceil((rect.x + padX) / step);
      const firstRow = Math.ceil((rect.y + padY) / step);
      for (let j = firstRow; j * step - padY < rect.y + rect.h; j++) {
        const row = (j * step - padY) * (gridWidth + 1);
        for (let i = firstCol; i * step - padX < rect.x + rect.w; i++) {
          colors[j * cols + i] = pixels[row + i * step - padX];
          indices[j * cols + i] = row + i * step - padX;
        }
      }
    }
    paletteImages.mappedData(data, pixels, indices);
    ctx.putImageData(data, 0, 0);
  }
  if (refine || motion) {
    // Keep speculative work interruptible when the camera moves.
    jobs = jobs.flatMap(job => {
      const strips = [];
      const rows = Math.max(1, Math.floor(2048 / job.width));
      for (let row = 0; row < job.height; row += rows)
        strips.push({...job, y: job.y + row * step, height: Math.min(rows, job.height - row)});
      return strips;
    });
  }
  marginPending = true;
  function release() {
    marginPending = false;
    const request = nextMargin;
    nextMargin = null;
    request?.();
  }
  function next() {
    if ((refine && !sameView(camera, view)) || (motion && motion !== outwardWheel) || iterations !== settings.iterations) {
      release();
      return;
    }
    const job = jobs.pop();
    if (!job) {
      if (iterations === settings.iterations) {
        const layer = {view: origin, center: view, step, image};
        if (!motion && !refine) paletteImages.markOpaque(image);
        if (motion) {
          featherEdges(ctx, 2, 2);
          layer.started = performance.now();
          motion.details.unshift(layer);
          motion.details.length = Math.min(motion.details.length, 5);
        } else if (refine) {
          // Blend the outside of the apron into the wide preview. Its inner
          // edge is opaque and the original cached image draws above it.
          featherEdges(ctx, padX / (2 * step), padY / (2 * step));
          refinedMargin = layer;
        } else marginPreview = layer;
      }
      release();
      return;
    }
    marginWorker.onmessage = ({data}) => {
      if (data.error || iterations !== settings.iterations) { release(); return; }
      const rgba = paletteImages.worker(data);
      ctx.putImageData(new ImageData(new Uint8ClampedArray(rgba.buffer), job.width, job.height),
        (job.x + padX) / step, (job.y + padY) / step);
      next();
    };
    marginWorker.postMessage({...view, ...job, palette, left: view.left + job.x, top: view.top + job.y, iterations});
  }
  marginWorker.onerror = () => { marginWorker.terminate(); marginWorker = null; marginPending = false; };
  next();
}

function snapshot() {
  const image = new OffscreenCanvas(width, height);
  paletteImages.context(image, {alpha: false}).drawImage(canvas, 0, 0);
  return image;
}

// Keep the destination in world coordinates so resizing does not move it.
const destinationKey = location.pathname + ':deep-view';
let destination;
try {
  const saved = JSON.parse(sessionStorage.getItem(destinationKey));
  if (saved && [saved.x, saved.y, saved.ratio].every(Number.isFinite) &&
      saved.ratio > 0 && saved.ratio < 1) destination = saved;
} catch { /* Storage is optional. */ }

function recordDestination(view) {
  if (view.scale >= homeScale) return;
  destination = {x: (view.left + width / 2) * view.scale,
    y: -(view.top + height / 2) * view.scale, ratio: view.scale / homeScale};
}
if (camera.scale < homeScale && (!destination || camera.scale / homeScale <= destination.ratio))
  recordDestination(camera);

function pathView(scale) {
  if (!destination) return centered(-0.5, 0, scale);
  const t = Math.max(0, (scale / homeScale - destination.ratio) / (1 - destination.ratio));
  return centered(destination.x + (-0.5 - destination.x) * t, destination.y * (1 - t), scale);
}

function sliderEnd() {
  return centered(destination?.x ?? -0.5, destination?.y ?? 0, Number.MIN_VALUE).scale;
}
let flight = 0, flightWorker, flightLayer;
function stopFlight() {
  cancelAnimationFrame(flight);
  flight = 0;
  flightWorker?.terminate();
  flightWorker = flightLayer = null;
}

function syncDepth() {
  const depth = (Math.log2(homeScale) - Math.log2(camera.scale)) /
    (Math.log2(homeScale) - Math.log2(scrubEnd ?? sliderEnd()));
  document.querySelector('#home').setAttribute('aria-label',
    camera.scale === homeScale && destination ? 'Fly back to deepest view' : 'Fly home');
  zoomSlider.value = depth;
  controls?.refresh();
  zoomSlider.setAttribute('aria-valuetext', depth <= 0 ? 'Home' : Math.round(depth * 100) + '%');
}

let scrubEnd;
zoomSlider.addEventListener('input', () => {
  stopFlight();
  wheel = null;
  scrubEnd ??= sliderEnd();
  const t = zoomSlider.valueAsNumber;
  const scale = t === 1 ? scrubEnd : t === 0 ? homeScale :
    2 ** (Math.log2(homeScale) + t * (Math.log2(scrubEnd) - Math.log2(homeScale)));
  navigate(pathView(scale));
});
zoomSlider.addEventListener('change', () => { scrubEnd = undefined; syncDepth(); });

function viewFragment() {
  const {scale, left, top} = camera;
  const center = scale === homeScale ? '-0.5,0'
    : [(left + width / 2) * scale, -(top + height / 2) * scale].join(',');
  const mag = homeScale / scale;
  return '#view=' + center + (Number.isFinite(mag) ? ',' + mag : '&scale=' + scale)
    + '&palette=' + paletteFragment;
}

function rememberView() {
  if (destination) try { sessionStorage.setItem(destinationKey, JSON.stringify(destination)); } catch {}
  syncDepth();
  history.replaceState(null, '', viewFragment());
  if (viewport.classList.contains('embedded')) parent.postMessage({view: location.hash}, location.origin);
}

function cachedRegion(layer, view) {
  if (layer.view.scale !== view.scale || layer.view.offsetX !== view.offsetX || layer.view.offsetY !== view.offsetY) return;
  const dx = layer.view.left - view.left, dy = layer.view.top - view.top;
  const x = Math.max(0, dx), y = Math.max(0, dy);
  const w = Math.min(width + 1, dx + width) - x, h = Math.min(height + 1, dy + height) - y;
  if (w > 0 && h > 0) return {x, y, w, h, dx, dy};
}

// Clip a strided worker job to the area outside a completed, same-scale image.
function excludeCached(job, rect) {
  const {x, y, width, height, stride} = job;
  const cut = (edge, origin, count) => Math.max(0, Math.min(count, Math.ceil((edge - origin) / stride)));
  const x0 = cut(rect.x, x, width), x1 = cut(rect.x + rect.w, x, width);
  const y0 = cut(rect.y, y, height), y1 = cut(rect.y + rect.h, y, height);
  if (x0 >= x1 || y0 >= y1) return [job];
  const parts = [];
  function add(col, row, w, h) {
    if (w && h) parts.push({x: x + col * stride, y: y + row * stride, stride, width: w, height: h});
  }
  add(0, 0, width, y0);
  add(0, y1, width, height - y1);
  add(0, y0, x0, y1 - y0);
  add(x1, y0, width - x1, y1 - y0);
  return parts;
}

// Include the sample immediately beyond the right and bottom edges so coarse
// levels interpolate all the way to the last screen pixel.
function jobsFor(step, first) {
  const stride = first ? step : step * 2;
  const jobs = [];
  const offsets = first ? [[0, 0]] : [[step, step], [step, 0], [0, step]];
  const rowsPerJob = Math.max(1, Math.min(8, Math.ceil(height / stride / 12)));
  for (const [x, y] of offsets) {
    const columns = 1 + Math.floor((gridWidth - x) / stride);
    const rows = 1 + Math.floor((gridHeight - y) / stride);
    for (let row = 0; row < rows; row += rowsPerJob) {
      jobs.push({x, y: y + row * stride, stride, width: columns, height: Math.min(rowsPerJob, rows - row)});
    }
  }
  return jobs;
}

// Rank points using colors already known at the previous sampling density.
function contrast(a, b) {
  return Math.max(Math.abs((a & 255) - (b & 255)),
    Math.abs(((a >>> 8) & 255) - ((b >>> 8) & 255)),
    Math.abs(((a >>> 16) & 255) - ((b >>> 16) & 255)));
}

// A repeatable scatter breaks ties and keeps even the quiet areas advancing.
// Build small jobs for the workers, but publish only whole-view updates.
async function scheduleDetail(run, pixels, overlaps, count) {
  paletteImages.refresh(pixels);
  const waves = Array.from({length: count}, () => []);
  const pitch = gridWidth + 1;
  let sliceStart = performance.now();
  for (let y = 0; y < height; y += 16) {
    const h = Math.min(16, height - y);
    for (let x = 0; x < width; x += 256) {
      const w = Math.min(256, width - x);
      const parts = Array.from({length: count}, () => []);
      const intersect = overlaps.filter(r => x < r.x + r.w && x + w > r.x && y < r.y + r.h && y + h > r.y);
      for (let row = 0; row < h; row++) {
        const py = y + row;
        for (let col = 0; col < w; col++) {
          const px = x + col;
          if (!((px | py) & 1)) continue;
          if (intersect.some(r => px >= r.x && px < r.x + r.w && py >= r.y && py < r.y + r.h)) continue;
          const at = (py & ~1) * pitch + (px & ~1);
          const right = at + (px & 1) * 2, down = (py & 1) * 2 * pitch;
          const edge = Math.max(contrast(pixels[at], pixels[right + down]), contrast(pixels[right], pixels[at + down]));
          let hash = Math.imul(px + 1, 0x21f0aaad) ^ Math.imul(py + 1, 0x735a2d97);
          hash = Math.imul(hash ^ (hash >>> 16), 0x45d9f3b);
          const rank = ((hash ^ (hash >>> 16)) >>> 0) / 4294967296;
          // Short early waves. Strong color differences raise a point's priority.
          const priority = Math.sqrt(rank) / (1 + edge / 255);
          const wave = Math.min(count - 1, Math.floor(count * priority));
          parts[wave].push(row * w + col);
        }
      }
      parts.forEach((indices, wave) => {
        if (indices.length) waves[wave].push({x, y, width: w, height: h, stride: 1, indices: Uint16Array.from(indices)});
      });
    }
    if (performance.now() - sliceStart > 8) {
      await new Promise(resolve => setTimeout(resolve, 0));
      if (run !== generation) return null;
      paletteImages.refresh(pixels);
      sliceStart = performance.now();
    }
  }
  return waves;
}

function storeSelected(job, rgba, target, pitch) {
  const colors = new Uint32Array(rgba.buffer, rgba.byteOffset, job.indices.length);
  const origin = job.y * pitch + job.x;
  for (let i = 0; i < colors.length; i++) {
    const index = job.indices[i];
    target[origin + Math.floor(index / job.width) * pitch + index % job.width] = colors[i];
  }
}

function paintLevel(ctx, {image, step}) {
  countDraw(ctx);
  const origin = (1 - step) / 2;
  ctx.drawImage(image, origin, origin, image.width * step, image.height * step);
}

// A generation owns the queued jobs. After navigation, busy workers finish at
// most their current chunk before taking work from the new generation.
function processJobs(run, jobs, view, receive, finish, iterations = settings.iterations) {
  if (!jobs.length) return finish();
  // Known rectangles have a worker-local Wasm allocation. Any free worker
  // can take an unclaimed rectangle. Normal maximum-limit renders keep FIFO.
  let available = jobs;
  const owned = new Map();
  if (orbitCache?.owners.size) {
    available = [];
    for (const job of jobs) {
      const owner = orbitCache.owners.get(orbitKey(job));
      if (!owner) available.push(job);
      else {
        if (!owned.has(owner)) owned.set(owner, []);
        owned.get(owner).push(job);
      }
    }
    for (const queue of owned.values()) queue.reverse();
  }
  let next = 0, received = 0;
  function assign(worker) {
    if (run !== generation || worker.busy) return;
    const job = owned.get(worker)?.pop() ?? (next < available.length ? available[next++] : null);
    if (!job) return;
    worker.busy = true;
    worker.onmessage = ({data}) => {
      worker.busy = false;
      if (data.checkpointUnavailable && checkpointKernelAvailable) {
        checkpointKernelAvailable = false;
        releaseOrbits();
      }
      if (run !== generation) return pump(worker);
      if (data.error) return workerFailure(data.error);
      if (auditOrbits) {
        resumedOrbits += data.resumed ?? 0;
        terminalOrbits += data.terminal ?? 0;
      }
      rememberJob(job, data.escapes);
      receive(job, paletteImages.worker(data));
      if (++received === jobs.length) finish();
      else assign(worker);
    };
    const saved = savedJobSamples(job);
    let checkpoint;
    if (orbitCache && !saved) {
      const key = orbitKey(job);
      const bytes = job.width * job.height * 40;
      const used = orbitCache.workerBytes.get(worker) ?? 0;
      if (orbitCache.owners.has(key)) checkpoint = key;
      else if (iterations < maximumLimit && used + bytes <= orbitBudget / workers.length) {
        checkpoint = key;
        orbitCache.workerBytes.set(worker, used + bytes);
        orbitCache.bytes += bytes;
        orbitCache.owners.set(key, worker);
      }
    }
    worker.postMessage({...job, saved, checkpoint, auditOrbits, provisional: iterations < settings.iterations, palette, left: view.left + job.x, top: view.top + job.y,
      scale: view.scale, offsetX: view.offsetX, offsetY: view.offsetY, iterations}, saved ? [saved.buffer] : []);
  }
  workerFailure = message => {
    releaseOrbits();
    ++generation;
    workers.splice(0).forEach(worker => worker.terminate());
    cancelAnimationFrame(animation);
    errorNotice.textContent = 'Render failed: ' + message;
  };
  pump = assign;
  if (!workers.length) {
    for (let i = 0; i < Math.min(6, navigator.hardwareConcurrency || 1); i++) {
      const worker = new Worker(new URL('./still-worker.js', import.meta.url), {type: 'module'});
      worker.onerror = event => workerFailure(event.message);
      workers.push(worker);
    }
  }
  workers.forEach(assign);
}

// The fade stores both time averages at the camera where the samples arrived.
// Wheel events change the projection while the original clock keeps running.
let activeFade;
function fadeRetention(t) {
  const tail = Math.max(0, 4 * t - 3);
  return Math.exp(-5 * t) * (1 - tail * tail * (3 - 2 * tail));
}
function paintFade(ctx, destination, now, velocity = false) {
  const {view, previous, intermediate, target, started, duration} = activeFade;
  const t = Math.max(0, Math.min(1, (now - started) / duration));
  const elapsed = 5 * t;
  const retained = fadeRetention(t);
  const ratio = view.scale / destination.scale;
  ctx.save();
  ctx.translate(view.left * ratio - destination.left, view.top * ratio - destination.top);
  ctx.scale(ratio, ratio);
  ctx.beginPath();
  ctx.rect(0, 0, previous.width, previous.height);
  ctx.clip();
  if (retained > 0) {
    if (!velocity) ctx.drawImage(previous, 0, 0);
    ctx.globalAlpha = velocity ? 1 : elapsed / (1 + elapsed);
    ctx.drawImage(intermediate, 0, 0);
  }
  ctx.globalAlpha = 1 - (velocity ? 1 : 1 + elapsed) * retained;
  paintLevel(ctx, target);
  ctx.restore();
  return t;
}

function startFade(view, target, now, duration, buffers) {
  // Sample the two old averages before replacing either. The current canvas
  // supplies the aligned background outside the old viewport.
  if (activeFade) paintFade(screen, view, now);
  const [previous, intermediate] = buffers ?? [new OffscreenCanvas(width, height), new OffscreenCanvas(width, height)];
  paletteImages.context(previous, {alpha: false}).drawImage(canvas, 0, 0);
  paletteImages.context(intermediate, {alpha: false}).drawImage(canvas, 0, 0);
  if (activeFade) paintFade(paletteImages.context(intermediate), view, now, true);
  activeFade = {view, target, previous, intermediate, started: now, duration};
}

function continueFade(view, onDone) {
  function frame(now) {
    if (paintFade(screen, view, now) < 1) animation = requestAnimationFrame(frame);
    else {
      activeFade = null;
      onDone?.();
    }
  }
  frame(performance.now());
}

function render(reuse = true, keepImage = false) {
  cancelAnimationFrame(panPreviewFrame);
  clearTimeout(panIdleTimer);
  panIdleTimer = 0;
  collecting = null;
  if (!reuse) interrupted = null;
  const run = ++generation;
  cancelAnimationFrame(animation);
  const view = camera;
  startOrbitCache(view, settings.iterations);
  const {scale} = view;
  const cached = reuse && cache.find(layer => sameView(layer.view, view));
  if (cached) {
    releaseOrbits();
    interrupted = null;
    visibleView = backing = cached;
    displayedCamera = view;
    if (activeFade && settings.fade) {
      startFade(view, {image: cached.image, step: 1}, performance.now(), settings.fade);
      continueFade(view);
    } else {
      screen.drawImage(cached.image, 0, 0);
    }
    return;
  }
  const pixels = new Uint32Array((gridWidth + 1) * (gridHeight + 1));
  paletteImages.buffer(pixels);
  collecting = beginSampleGrid(view, settings.iterations, gridWidth + 1, gridHeight + 1);
  const overlaps = [];
  // Shrink finer images onto the destination grid once. Keep only pixels
  // fully inside the projected image; calculate boundary pixels normally.
  const sources = reuse ? detailLayers().filter(layer => !layer.sparse && (layer.pixels || layer.sampleSpacing))
    .filter(layer => layer.view.scale < scale &&
      sampleSize(layer) <= scale) : [];
  for (const layer of sources) {
    const bounds = projectedBounds(layer, view);
    const x = Math.max(0, Math.ceil(bounds.x)), y = Math.max(0, Math.ceil(bounds.y));
    const w = Math.min(width, Math.floor(bounds.x + bounds.w)) - x;
    const h = Math.min(height, Math.floor(bounds.y + bounds.h)) - y;
    if (w <= 0 || h <= 0) continue;
    const projected = new OffscreenCanvas(w, h);
    const ctx = paletteImages.context(projected);
    ctx.drawImage(layer.image, bounds.x - x, bounds.y - y, bounds.w, bounds.h);
    const colors = new Uint32Array(ctx.getImageData(0, 0, w, h).data.buffer);
    paletteImages.copy(colors, pixels, w, gridWidth + 1, 0, 0, x, y, w, h);
    for (let row = 0; row < h; row++)
      pixels.set(colors.subarray(row * w, (row + 1) * w), (row + y) * (gridWidth + 1) + x);
    overlaps.push({x, y, w, h});
  }
  // Only the interior of a cached image is fully sampled. Its extra row and
  // column exist for coarse interpolation and cannot seed new detail jobs.
  for (const layer of reuse ? cache : []) {
    const region = cachedRegion(layer, view);
    if (!region) continue;
    const {x, y, w, h, dx, dy} = region;
    const end = x + w, bottom = y + h;
    overlaps.push(region);
    paletteImages.copy(layer.pixels, pixels, gridWidth + 1, gridWidth + 1, x - dx, y - dy, x, y, end - x, bottom - y);
    for (let row = y; row < bottom; row++) {
      const start = (row - dy) * (gridWidth + 1) + x - dx;
      pixels.set(layer.pixels.subarray(start, start + end - x), row * (gridWidth + 1) + x);
    }
  }
  prepareMargin(view, overlaps, pixels);
  const prior = reuse ? backing : null;
  const aligned = displayedCamera && sameView(displayedCamera, view);
  errorNotice.textContent = '';
  if (!prior && !keepImage) {
    screen.fillStyle = '#101112';
    screen.fillRect(0, 0, width, height);
  }
  if (activeFade && aligned) continueFade(view);
  const {fade: fadeMs, updates, spacing} = settings;
  const levels = [];
  for (let step = spacing; step >= 2; step /= 2) levels.push(step);
  const stageCount = levels.length + updates;
  let level = 0, displayed = !!prior || keepImage, target, halfResolution;
  for (const name of ['still-start', 'still-done', ...levels.map(step => 'still-step-' + step),
                      ...Array.from({length: 16}, (_, i) => 'still-quarter-' + (i + 1))])
    performance.clearMarks(name);
  performance.mark('still-start');

  function finish() {
    if (!target.complete) return;
    performance.mark('still-done');
    navigationMargin = marginPreview;
    prepareMargin(view, [{x: 0, y: 0, w: width, h: height}], pixels, true);
    visibleView = backing = cache[0];
  }

  let freshPreview, spareBuffers;
  function present() {
    // The pan saved only one coarse pass. Later passes use disjoint samples.
    if (level === 0 && orbitCache?.panPreview) releaseOrbits();
    paletteImages.refresh(pixels);
    const step = levels[level] ?? 1;
    const cols = step === 1 ? width : Math.ceil(width / step) + 1;
    const rows = step === 1 ? height : Math.ceil(height / step) + 1;
    const image = new OffscreenCanvas(cols, rows);
    const partial = step === 1 && level < stageCount - 1;
    const ctx = paletteImages.context(image, {alpha: partial});
    const data = ctx.createImageData(image.width, image.height);
    const rgba = new Uint32Array(data.data.buffer);
    let i = 0;
    for (let y = 0; y < rows * step; y += step)
      for (let x = 0; x < cols * step; x += step) rgba[i++] = pixels[y * (gridWidth + 1) + x];
    paletteImages.sampleData(data, pixels, cols, rows, step, gridWidth + 1);
    ctx.putImageData(data, 0, 0);
    target = {image, step, complete: level === stageCount - 1};
    if (step > 1) visibleView = freshPreview = {view, image, step, sampleSpacing: step};
    if (partial) visibleView = {...freshPreview, detail: {view, image, step: 1, sparse: true}};
    if (target.complete) {
      if (settings.iterations === maximumLimit) releaseOrbits();
      collecting = interrupted = null;
      const index = cache.findIndex(layer => sameView(layer.view, view));
      if (index >= 0) cache.splice(index, 1);
      cache.unshift({view, pixels, image});
      cache.length = Math.min(cache.length, 3);
      visibleView = cache[0];
    }
    if (step > 1 && settings.blur !== 100) {
      const preview = new OffscreenCanvas(width, height);
      const origin = (1 - step) / 2;
      drawCoarsePreview(paletteImages.context(preview, {alpha: false}), image, origin, origin, cols * step, rows * step);
      target = {image: preview, step: 1, complete: false};
    }
    // Keep an independently sampled image for subsequent navigation. Never
    // feed a projected frame back into the next zoom's resampling operation.
    if (step === 2) halfResolution = target;
    // Compare the original sample spacing even when a preview is magnified.
    const finer = reuse && !target.complete
      ? detailLayers().filter(layer => sampleSize(layer) <= (partial ? 2 : step) * scale)
      : [];
    if (partial || finer.length) {
      const mixed = new OffscreenCanvas(width, height);
      const composite = paletteImages.context(mixed, {alpha: false});
      paintLevel(composite, partial ? halfResolution : target);
      for (const layer of finer) project(composite, layer, view);
      if (partial) paintLevel(composite, target);
      target = {image: mixed, step: 1, complete: false};
    }
    if (level === 0 && prior && !aligned) {
      // A jump beyond preview coverage needs an aligned image before a fade.
      paintLevel(screen, target);
    }
    cancelAnimationFrame(animation);
    performance.mark(step === 1 ? 'still-quarter-' + (level - levels.length + 1) : 'still-step-' + step);
    if (displayed && fadeMs) {
      const oldBuffers = activeFade && sameView(activeFade.view, view)
        ? [activeFade.previous, activeFade.intermediate] : null;
      startFade(view, target, performance.now(), fadeMs, spareBuffers);
      spareBuffers = oldBuffers;
      continueFade(view, finish);
    } else {
      activeFade = null;
      paintLevel(screen, target);
      finish();
    }
    displayedCamera = view;
    displayed = true;
  }

  let detailWaves;
  async function startLevel() {
    let pending;
    if (level < levels.length) {
      pending = jobsFor(levels[level], level === 0);
      for (const rect of overlaps) pending = pending.flatMap(job => excludeCached(job, rect));
    } else {
      if (!detailWaves) detailWaves = await scheduleDetail(run, pixels, overlaps, updates);
      if (!detailWaves || run !== generation) return;
      pending = detailWaves[level - levels.length];
    }
    processJobs(run, pending, view, (job, data) => {
      paletteImages.store(pixels, job, data, gridWidth + 1);
      if (job.indices) return storeSelected(job, data, pixels, gridWidth + 1);
      const rgba = new Uint32Array(data.buffer, data.byteOffset, data.byteLength / 4);
      let i = 0;
      for (let row = 0; row < job.height; row++) {
        let at = (job.y + row * job.stride) * (gridWidth + 1) + job.x;
        for (let col = 0; col < job.width; col++, at += job.stride) pixels[at] = rgba[i++];
      }
    }, () => {
      present();
      if (++level < stageCount) startLevel();
    });
  }

  startLevel();
}

// During a burst of outward wheel events, keep the fade from the start of
// the burst in its original coordinates. A later fade can contain a snapshot
// of this one and would carry every intervening viewport border forward.
let outwardWheel = null;
let panIdleTimer = 0, panPreviewFrame = 0;
function paintNavigation(view, layers) {
  const now = performance.now();
  const motion = outwardWheel;
  const previews = [navigationMargin, ...(motion?.margins ?? []), ...(motion?.details ?? []), refinedMargin];
  const ordered = [...previews.filter(Boolean), ...layers].sort((a, b) => sampleSize(b) - sampleSize(a));
  for (const layer of ordered) {
    if (layer.started === undefined) {
      project(screen, layer, view);
      continue;
    }
    const t = settings.fade ? Math.min(1, (now - layer.started) / settings.fade) : 1;
    const inside = projectedBounds(motion.origin, view);
    screen.save();
    screen.beginPath();
    screen.rect(0, 0, width, height);
    screen.rect(inside.x, inside.y, inside.w, inside.h);
    screen.clip('evenodd');
    screen.globalAlpha = 1 - (1 + 5 * t) * fadeRetention(t);
    project(screen, layer, view);
    screen.restore();
  }
  if (activeFade && !flightLayer) paintFade(screen, view, now);
}
// The provisional image belongs only to this camera position. Keep its samples
// outside the completed-image and interrupted-pan caches. Only worker orbit
// states from this exact grid can contribute to the settled render.
function previewPan(view) {
  const step = 32;
  const limit = panPreviewLimit;
  startOrbitCache(view, limit);
  if (orbitCache) orbitCache.panPreview = true;
  let jobs = jobsFor(step, true);
  const image = new OffscreenCanvas(gridWidth / step + 1, gridHeight / step + 1);
  const ctx = paletteImages.context(image);
  // Sample the exposed area in the same rectangles the full render will
  // request. Fill the overlap from the existing full-resolution samples.
  for (const layer of cache) {
    const region = cachedRegion(layer, view);
    if (!region) continue;
    const col = Math.ceil(region.x / step), row = Math.ceil(region.y / step);
    const cols = Math.ceil((region.x + region.w) / step) - col;
    const rows = Math.ceil((region.y + region.h) / step) - row;
    if (!cols || !rows) continue;
    paletteImages.refresh(layer.pixels);
    const data = ctx.createImageData(cols, rows);
    const rgba = new Uint32Array(data.data.buffer);
    const indices = new Uint32Array(cols * rows);
    for (let y = 0, i = 0; y < rows; y++) {
      const start = ((row + y) * step - region.dy) * (gridWidth + 1) + col * step - region.dx;
      for (let x = 0; x < cols; x++, i++) {
        indices[i] = start + x * step;
        rgba[i] = layer.pixels[indices[i]];
      }
    }
    paletteImages.mappedData(data, layer.pixels, indices);
    ctx.putImageData(data, col, row);
    jobs = jobs.flatMap(job => excludeCached(job, region));
  }
  processJobs(generation, jobs, view, (job, rgba) => {
    const data = new ImageData(new Uint8ClampedArray(rgba.buffer), job.width, job.height);
    ctx.putImageData(data, job.x / step, job.y / step);
  }, () => {
    const layer = {view, image, step};
    // Without a covering projection, start on black so unresolved samples
    // cannot reveal pixels from an unrelated camera position.
    if (displayedCamera !== view) {
      screen.fillStyle = 'black';
      screen.fillRect(0, 0, width, height);
    }
    paintNavigation(view, [layer, ...detailLayers()]);
    displayedCamera = view;
    performance.clearMarks('still-pan-preview');
    performance.mark('still-pan-preview');
  }, limit);
}

function navigate(view, dragging = false) {
  if (sameView(view, camera)) return;
  releaseOrbits();
  if (collecting?.received) interrupted = collecting;
  collecting = null;
  if (visibleView) {
    backing = visibleView;
    if (backing.sampleSpacing) {
      interruptedViews.unshift(backing);
      interruptedViews.length = Math.min(interruptedViews.length, 3);
    }
    visibleView = null;
  }
  ++generation;
  cancelAnimationFrame(animation);
  const now = performance.now();
  if (wheel && !pointers.size && view.scale > camera.scale) {
    if (!outwardWheel || now - outwardWheel.last > 150)
      outwardWheel = {fade: activeFade, last: now, margins: [], details: [],
        origin: {view: displayedCamera ?? camera, image: {width, height}}};
    outwardWheel.last = now;
  } else outwardWheel = null;
  camera = view;
  if (!destination || view.scale / homeScale <= destination.ratio) recordDestination(view);
  syncDepth();
  // Beyond all known coverage, leave the displayed view intact until its
  // replacement preview is ready. Never expose the canvas clear color.
  if (!covers(navigationMargin, view) || view.scale < navigationMargin.view.scale ||
      (covers(marginPreview, view) && sampleSize(marginPreview) < sampleSize(navigationMargin))) {
    if (outwardWheel && navigationMargin && marginPreview &&
        sampleSize(navigationMargin) < sampleSize(marginPreview)) {
      const history = outwardWheel.margins;
      const source = navigationMargin.image;
      const image = new OffscreenCanvas(source.width, source.height);
      const ctx = paletteImages.context(image);
      ctx.drawImage(source, 0, 0);
      featherEdges(ctx, 2, 2);
      history.unshift({...navigationMargin, image});
      history.length = Math.min(history.length, 5);
    }
    navigationMargin = marginPreview;
  }
  if (outwardWheel && !marginPending &&
      (!marginPreview || view.scale >= 1.5 * marginPreview.view.scale))
    prepareMargin(view, [], null);
  const layers = detailLayers();
  if (flightLayer) layers.push(flightLayer);
  if ([navigationMargin, ...layers.filter(layer => !layer.sparse)].some(layer => covers(layer, view))) {
    if (outwardWheel) {
      const original = outwardWheel.fade;
      activeFade = original && now < original.started + original.duration ? original : null;
    }
    displayedCamera = view;
    paintNavigation(view, layers);
  }
  // Inputs can arrive several times before paint. Start only the latest view.
  cancelAnimationFrame(panPreviewFrame);
  clearTimeout(panIdleTimer);
  panIdleTimer = 0;
  // Replacing the coarse grid at every wheel position samples different
  // points in the same filaments. Reproject the existing grid during motion
  // whenever it covers the destination at a usable preview resolution.
  const movingOut = outwardWheel && [navigationMargin, refinedMargin, ...layers]
    .some(layer => layer && !layer.sparse && covers(layer, view) &&
      sampleSize(layer) <= 2 * settings.spacing * view.scale);
  if (movingOut && !marginPending && (!outwardWheel.details.length ||
      view.scale >= 1.5 * outwardWheel.details[0].center.scale))
    prepareMargin(view, [], null, false, outwardWheel);
  if (flightLayer) {
    cancelAnimationFrame(navigationFrame);
    navigationFrame = 0;
  } else if (dragging && settings.iterations === maximumLimit) {
    // Coalesce pointer input within a frame. A release or a pause with the
    // button held promotes the latest camera to a full-quality render.
    cancelAnimationFrame(navigationFrame);
    navigationFrame = 0;
    panPreviewFrame = requestAnimationFrame(() => previewPan(view));
    panIdleTimer = setTimeout(finishPan, 100);
  } else if ((dragging || movingOut) && displayedCamera === view) {
    cancelAnimationFrame(navigationFrame);
    navigationFrame = 0;
    // Keep one projection while the pointer moves across sampled coverage.
    // Refine if the user pauses with the button held.
    if (movingOut) {
      const repaint = () => {
        paintNavigation(view, layers);
        animation = requestAnimationFrame(repaint);
      };
      animation = requestAnimationFrame(repaint);
    }
    panIdleTimer = setTimeout(() => { panIdleTimer = 0; render(); }, 100);
  } else if (!navigationFrame) navigationFrame = requestAnimationFrame(() => {
    navigationFrame = 0;
    render();
  });
  clearTimeout(saveTimer);
  saveTimer = setTimeout(rememberView, 150);
}

function moveView(from, at, to, factor = 1, dragging = false) {
  const anchorX = (from.left + at.x) * from.scale, anchorY = -(from.top + at.y) * from.scale;
  const requested = from.scale / factor;
  const scale = Math.min(homeScale, Math.max(coordinateSpacing(Math.max(Math.abs(anchorX), Math.abs(anchorY))), requested));
  const real = anchorX + (width / 2 - to.x) * scale;
  const imaginary = anchorY - (height / 2 - to.y) * scale;
  navigate(centered(real, imaginary, scale), dragging);
  return camera.scale !== requested;
}

function point(event) {
  const box = canvas.getBoundingClientRect();
  return {x: (event.clientX - box.left) * width / box.width, y: (event.clientY - box.top) * height / box.height};
}

const pointers = new Map();
let gesture, wheel;
function measure() {
  const [a, b] = pointers.values();
  if (!a) return null;
  if (!b) return {x: a.x, y: a.y, span: 0};
  return {x: (a.x + b.x) / 2, y: (a.y + b.y) / 2, span: Math.hypot(a.x - b.x, a.y - b.y)};
}
function beginGesture() {
  gesture = {from: camera, at: measure()};
}
canvas.addEventListener('pointerdown', event => {
  if (event.button !== 0 || pointers.size >= 2) return;
  if (flightWorker) { stopFlight(); render(true, true); }
  wheel = null;
  canvas.setPointerCapture(event.pointerId);
  pointers.set(event.pointerId, point(event));
  beginGesture();
});
canvas.addEventListener('pointermove', event => {
  if (!pointers.has(event.pointerId)) return;
  pointers.set(event.pointerId, point(event));
  const to = measure();
  const factor = gesture.at.span && to.span ? to.span / gesture.at.span : 1;
  moveView(gesture.from, gesture.at, to, factor, pointers.size === 1);
});
function finishPan() {
  render(true, displayedCamera === camera);
}
for (const type of ['pointerup', 'pointercancel', 'lostpointercapture']) {
  canvas.addEventListener(type, event => {
    if (!pointers.delete(event.pointerId)) return;
    beginGesture();
    if (panIdleTimer) finishPan();
  });
}
canvas.addEventListener('wheel', event => {
  event.preventDefault();
  stopFlight();
  const steps = event.deltaY * (event.deltaMode === 1 ? 1 / 3 : event.deltaMode === 2 ? 80 : 1 / 100);
  const anchor = point(event);
  // Measure repeated wheel steps at this pointer from one origin. Reversing
  // the steps returns to the very same grid, including after pixel rounding.
  if (!wheel || wheel.x !== anchor.x || wheel.y !== anchor.y)
    wheel = {...anchor, from: camera, steps: 0};
  wheel.steps += steps;
  const factor = 1.2 ** -Math.max(-240, Math.min(240, wheel.steps));
  const clamped = moveView(wheel.from, anchor, anchor, factor);
  if (clamped || Math.abs(wheel.steps) >= 240 || pointers.size) wheel = null;
  if (pointers.size) beginGesture();
}, {passive: false});
document.querySelector('#home').addEventListener('click', () => {
  stopFlight();
  wheel = null;
  if (!destination) return;
  const origin = camera;
  const target = camera.scale === homeScale ? pathView(homeScale * destination.ratio) : centered(-0.5, 0, homeScale);
  const octaves = Math.log2(target.scale) - Math.log2(origin.scale);
  if (!octaves) return;
  const segments = Math.ceil(Math.abs(octaves));
  let duration = Math.max(220, Math.abs(octaves) * 150);
  const costs = [];
  const timeAt = boundary => Math.acos(1 - 2 * boundary / segments) / Math.PI;
  function viewAt(progress) {
    if (progress <= 0) return origin;
    if (progress >= 1) return target;
    const scale = 2 ** (Math.log2(origin.scale) + octaves * progress);
    const wide = target.scale > origin.scale ? target : origin;
    const deep = wide === target ? origin : target;
    const t = (scale - deep.scale) / (wide.scale - deep.scale);
    const axis = (a, b) => a + (b - a) * t;
    return centered(axis((deep.left + width / 2) * deep.scale, (wide.left + width / 2) * wide.scale),
      -axis((deep.top + height / 2) * deep.scale, (wide.top + height / 2) * wide.scale), scale);
  }
  // Each preview covers the wider end of one octave. At its narrow end
  // the three-pixel samples are at most six raster pixels apart.
  const worker = flightWorker = new Worker(new URL('./still-worker.js?flight=2', import.meta.url), {type: 'module'});
  let segment = -1, elapsed = 0, previousFrame, requested = 0, busy = false;
  const ready = [];
  const stride = 3;
  const cols = Math.ceil(width / stride) + 4, rows = Math.ceil(height / stride) + 4;
  const ahead = Math.max(2, Math.min(6, Math.floor(16000000 / (cols * rows * 4))));
  const lead = Math.min(2, segments);
  function wideView(index) {
    const wide = viewAt((index + (octaves > 0 ? 1 : 0)) / segments);
    return {...wide, left: wide.left - stride, top: wide.top - stride};
  }
  function prepare() {
    if (busy || ready.length >= ahead || requested >= segments) return;
    busy = true;
    const view = wideView(requested++);
    worker.onmessage = ({data}) => {
      if (worker !== flightWorker) return;
      if (data.error) return fail(data.error);
      const image = new OffscreenCanvas(cols, rows);
      const rgba = paletteImages.worker(data);
      paletteImages.context(image).putImageData(new ImageData(new Uint8ClampedArray(rgba.buffer), cols, rows), 0, 0);
      ready.push({view, image, step: stride});
      busy = false;
      prepare();
    };
    worker.postMessage({...view, stride, width: cols, height: rows, palette, iterations: settings.iterations});
  }
  // Time the same WASM kernel and palette on a sparse grid across each
  // upcoming view. Keep compilation and message round trips out of the estimate.
  function estimate(index) {
    const view = wideView(index);
    const skip = Math.max(1, Math.ceil(Math.sqrt(cols * rows / 192)));
    const w = Math.max(1, Math.floor(cols / skip)), h = Math.max(1, Math.floor(rows / skip));
    const offset = Math.floor(skip / 2) * stride;
    worker.onmessage = ({data}) => {
      if (worker !== flightWorker) return;
      if (data.error) return fail(data.error);
      costs.push(data.millisecondsPerPoint * cols * rows * 1.2 + 4);
      if (index + 1 < segments) { estimate(index + 1); return; }
      // A single worker must finish each run of previews between the first
      // available queue slot and the last preview's eased arrival time.
      for (let first = lead; first < segments; first++) {
        const release = timeAt(Math.max(0, first - ahead));
        let work = 0;
        for (let last = first; last < segments; last++) {
          work += costs[last];
          duration = Math.max(duration, work / (timeAt(last) - release));
        }
      }
      prepare();
    };
    worker.postMessage({...view, left: view.left + offset, top: view.top + offset,
      width: w, height: h, stride: stride * skip, palette, iterations: settings.iterations, estimate: true});
  }
  function fail(message) {
    if (worker !== flightWorker) return;
    stopFlight();
    render();
    errorNotice.textContent = 'Home preview failed: ' + message;
  }
  worker.onerror = event => fail(event.message);
  function step(now) {
    if (segment >= 0 || ready.length >= lead) {
      const next = Math.min(duration, elapsed + (now - (previousFrame ?? now)));
      const progress = (1 - Math.cos(Math.PI * next / duration)) / 2;
      const index = Math.min(segments - 1, Math.floor(progress * segments));
      if (index <= segment + ready.length) {
        while (segment < index) {
          flightLayer = ready.shift();
          segment++;
        }
        prepare();
        elapsed = next;
        navigate(viewAt(progress));
        if (elapsed === duration) { stopFlight(); render(true, true); return; }
      }
      // A missed deadline holds the current image without a catch-up jump.
      previousFrame = now;
    }
    flight = requestAnimationFrame(step);
  }
  estimate(0);
  flight = requestAnimationFrame(step);
});
function replayView() {
  stopFlight();
  cancelAnimationFrame(navigationFrame);
  navigationFrame = 0;
  activeFade = null;
  interruptedViews.length = 0;
  displayedCamera = navigationMargin = backing = visibleView = null;
  render(false);
}
replay.addEventListener('click', replayView);

function syncControls() {
  for (const [id, value] of Object.entries(settings)) document.getElementById(id).value = String(value);
  panel.querySelector('output[for=fade]').value = fade.value + ' ms';
  panel.querySelector('output[for=blur]').value = settings.blur + '%';
}
function applySettings() {
  const oldLimit = settings.iterations;
  for (const key of Object.keys(settings)) settings[key] = Number(document.getElementById(key).value);
  if (oldLimit !== settings.iterations) {
    cache.length = 0;
    refinedMargin = marginPreview = null;
  }
  syncControls();
  replayView();
}
panel.addEventListener('input', ({target}) => {
  if (target.type === 'range')
    panel.querySelector('output[for=' + target.id + ']').value = target.value + (target === fade ? ' ms' : '%');
});
panel.addEventListener('change', applySettings);
document.querySelector('#defaults').addEventListener('click', () => {
  for (const select of panel.querySelectorAll('select'))
    select.value = [...select.options].find(option => option.defaultSelected).value;
  for (const input of panel.querySelectorAll('input')) input.value = input.defaultValue;
  applySettings();
});
const fullscreen = document.querySelector('#fullscreen');
// The embedding page owns the viewer frame, including its resize control.
const fullscreenTarget = window.frameElement?.closest('main') ?? viewport;
const fullscreenDocument = fullscreenTarget.ownerDocument;
function syncFullscreen() {
  const native = fullscreenDocument.fullscreenElement === fullscreenTarget;
  fullscreen.setAttribute('aria-label', native ? 'Exit fullscreen' : 'Enter fullscreen');
  fullscreen.setAttribute('aria-pressed', String(native));
  controls?.refresh();
}
fullscreen.addEventListener('click', async () => {
  try {
    if (fullscreenDocument.fullscreenElement === fullscreenTarget) await fullscreenDocument.exitFullscreen();
    else await fullscreenTarget.requestFullscreen();
  } catch {
    errorNotice.textContent = 'This browser could not enter display fullscreen.';
  }
});
fullscreenDocument.addEventListener('fullscreenchange', syncFullscreen);
document.addEventListener('keydown', event => {
  if (event.key === 'Escape' && viewport.classList.contains('expanded')) {
    viewport.classList.remove('expanded');
    syncFullscreen();
  }
});

new ResizeObserver(() => {
  const centerX = (camera.left + width / 2) * camera.scale;
  const centerY = -(camera.top + height / 2) * camera.scale;
  const oldHomeScale = homeScale;
  const old = {view: camera, image: canvas};
  const rect = canvas.getBoundingClientRect();
  const dpr = Math.min(2, Math.max(1, devicePixelRatio));
  if (Math.max(1, Math.round(rect.width * dpr)) === width &&
      Math.max(1, Math.round(rect.height * dpr)) === height) return;
  stopFlight();
  old.image = snapshot();
  measureCanvas();
  camera = centered(centerX, centerY, camera.scale === oldHomeScale ? homeScale : camera.scale * (homeScale / oldHomeScale));
  cache.length = 0;
  activeFade = null;
  interruptedViews.length = 0;
  wheel = visibleView = null;
  pointers.clear();
  beginGesture();
  displayedCamera = navigationMargin = null;
  backing = old;
  project(screen, old, camera);
  cancelAnimationFrame(navigationFrame);
  navigationFrame = 0;
  render();
  rememberView();
}).observe(canvas);
syncFullscreen();
syncControls();
syncDepth();
zoomSlider.disabled = false;
let pendingPalette, paletteFrame = 0;
function changePalette(next, fragment) {
  if (fragment && fragment !== paletteFragment) {
    paletteFragment = fragment;
    rememberView();
  }
  next = {cycles: 1, ...next};
  if (Object.keys(next).every(key => next[key] === (pendingPalette ?? palette)[key])) return;
  pendingPalette = next;
  if (paletteFrame) return;
  paletteFrame = requestAnimationFrame(() => {
    paletteFrame = 0;
    const value = pendingPalette; pendingPalette = null;
    paletteImages.recolor(value);
    palette = value;
  });
}
if (query.has('test')) window.mandelbrotPalette = {
  setPalette: changePalette,
  replaySamePalette: () => paletteImages.recolor(palette),
  diagnostics: () => ({...paletteImages.diagnostics(), orbitBytes: orbitCache?.bytes ?? 0, resumedOrbits, terminalOrbits, reusedPoints, interruptedBytes: (collecting ?? interrupted)?.tags.byteLength * 5 || 0, generation, fading: !!activeFade, camera: {...camera}, palettePending: !!paletteFrame}),
};
mountFooter(viewport, changePalette, viewFragment).then(host => { controls = host; }).catch(error => {
  errorNotice.textContent = 'Palette controls failed: ' + error.message;
});
render(false);
