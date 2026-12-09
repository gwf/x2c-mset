import {createProjector} from './project.js';
import createRenderer from './render.js';
import {mountFooter, initialColors} from './footer.js';
import {paletteWithStops} from './palettes.js';

const canvas = document.querySelector('canvas'), viewport = canvas.closest('main');
const slider = document.querySelector('.zoom-slider');
const fullscreen = document.querySelector('#fullscreen');
const params = new URLSearchParams(location.search);
if (parent !== window) viewport.classList.add('embedded');
else if (params.has('page')) viewport.classList.add('page');
if (params.has('fullscreen')) viewport.classList.add('expanded');
const core = await createRenderer().catch(error => {
  document.getElementById('viewer-error').textContent =
    'The viewer could not start. Try reloading in a current version of Chrome with WebAssembly enabled.';
  throw error;
});
let projector, projecting = false, newPass = false, cachedDraws = 0;
if (!params.has('software')) {
  try { projector = createProjector(core); }
  catch (error) { console.warn('Using the software projector.', error); }
}
// Transfer an already rendered bitmap to the visible canvas. Stage software
// pixels in a 2D canvas because bitmaprenderer only accepts complete bitmaps.
const bitmap = projector && OffscreenCanvas.prototype.transferToImageBitmap &&
  canvas.getContext('bitmaprenderer', {alpha: false});
const ctx = bitmap || canvas.getContext('2d', {alpha: false});
const software = bitmap ? new OffscreenCanvas(1, 1).getContext('2d', {alpha: false}) : ctx;
const pool = [];
let controls, colors, paintFrame = 0, inputPending = false, failed = false, completed = false;
let inputFrame, wheelIdle = 0;
let pendingWorkers = 0, peakWorkers = 0, transfers = 0;
const fade = params.get('fade') === '0' || matchMedia('(prefers-reduced-motion: reduce)').matches ? 0 : .5;
const jobs = Number(core._view_jobs());

function fragment() {
  return '#view=' + [core._view_real(), core._view_imaginary(), core._view_zoom()].join(',') + '&palette=' + colors;
}

function syncLink() {
  const hash = fragment();
  if (location.hash === hash) return;
  history.replaceState(null, '', hash);
  if (window.frameElement) parent.postMessage({view: hash}, location.origin);
}

function paint() {
  if (projecting || !core._view_present(performance.now() / 1000, fade)) return;
  const at = Number(core._view_pixels());
  const bytes = new Uint8ClampedArray(core.HEAPU8.buffer, at, canvas.width * canvas.height * 4);
  software.putImageData(new ImageData(bytes, canvas.width, canvas.height), 0, 0);
  if (bitmap) bitmap.transferFromImageBitmap(software.canvas.transferToImageBitmap());
}

function publish() {
  if (paintFrame || failed) return;
  paintFrame = requestAnimationFrame(() => {
    paintFrame = 0;
    if (inputPending) {
      inputPending = false;
      update();
    }
    if (projecting && newPass) {
      if (!projector.draw(ctx, fade, true)) update();
      newPass = false;
    }
    if (projecting) projector.presentFrame(ctx);
    else paint();
    if (core._view_preview_ready() && !performance.getEntriesByName('shared-preview').length)
      performance.mark('shared-preview');
    if (projecting || core._view_fading()) publish();
    if (!projecting) projector?.cache();
    if (!projecting && !core._view_fading() && !core._view_step() && !completed) {
      completed = true;
      projector?.adjust(ctx);
      performance.mark('shared-done');
    }
  });
}

function dispatch() {
  if (failed) return;
  // Keep drawing each requested camera. When cached detail covers the
  // canvas, let a wheel burst finish before starting work it will cancel.
  if (!projecting && wheelIdle && core._view_covered()) {
    publish();
    return;
  }
  for (const slot of pool) {
    if (slot.busy) continue;
    const bytes = projecting ? core._view_take_margin() : core._view_take();
    if (!bytes) break;
    const packet = slot.packet?.byteLength === bytes ? slot.packet : new ArrayBuffer(bytes);
    new Uint8Array(packet).set(core.HEAPU8.subarray(jobs, jobs + bytes));
    slot.busy = true;
    transfers++;
    peakWorkers = Math.max(peakWorkers, ++pendingWorkers);
    slot.worker.postMessage(packet, [packet]);
  }
  publish();
}

function fail(error) {
  failed = true;
  pool.forEach(slot => slot.worker.terminate());
  document.querySelector('#viewer-error').textContent = error.message;
}

for (let i = 0; i < Math.min(6, navigator.hardwareConcurrency || 1); i++) {
  const worker = new Worker(new URL('./shared-worker.js', import.meta.url), {type: 'module'});
  const slot = {worker, busy: false, packet: null};
  pool.push(slot);
  worker.onmessage = ({data}) => {
    if (data.error) return fail(new Error(data.error));
    slot.packet = data;
    slot.busy = false;
    pendingWorkers--;
    core.HEAPU8.set(new Uint8Array(data), jobs);
    const published = core._view_accept();
    if (projecting && published) newPass = true;
    dispatch();
  };
  worker.onerror = fail;
}

function update(preserveCenter = false) {
  if (failed) return;
  applyAdjustment();
  projector?.reset();
  projecting = newPass = false;
  if (!core._view_frame(canvas.width, canvas.height, preserveCenter))
    return fail(new Error('Could not allocate the view.'));
  completed = false;
  slider.value = core._view_slider();
  controls?.refresh();
  if (!wheelIdle) syncLink();
  dispatch();
}

let colorKey, adjustedDisplay = false;
function applyAdjustment() {
  if (!adjustedDisplay) return;
  adjustedDisplay = false;
  core._view_apply_adjustment();
  projector?.reset();
}
function paletteChanged(values) {
  if (values === colors) return;
  if (projecting) update();
  colors = values;
  const [seed, rotation, stops, cycles, saturation, contrast, brightness] = colors.split(',').map(Number);
  const key = [seed, rotation, stops, cycles, contrast].join(',');
  if (key === colorKey) {
    core._view_adjust(saturation, brightness);
    if (completed && !pendingWorkers && projector?.adjust(ctx)) {
      adjustedDisplay = true;
      syncLink();
      return;
    }
    core._view_apply_adjustment();
    paint();
  } else {
    colorKey = key;
    const ramp = paletteWithStops(seed, stops, contrast);
    core.HEAPU8.set(ramp.colors, Number(core._view_colors()));
    new Float32Array(core.HEAPU8.buffer, Number(core._view_positions()), stops).set(ramp.positions);
    core._view_palette(stops, rotation, cycles, saturation, brightness);
  }
  adjustedDisplay = false;
  projector?.reset();
  if (core._view_pixels()) { completed = false; syncLink(); publish(); }
}

function resize() {
  const box = canvas.getBoundingClientRect(), ratio = Math.min(2, Math.max(1, devicePixelRatio));
  const w = Math.max(1, Math.round(box.width * ratio)), h = Math.max(1, Math.round(box.height * ratio));
  if (canvas.width === w && canvas.height === h && core._view_pixels()) return;
  canvas.width = w; canvas.height = h;
  if (bitmap) { software.canvas.width = w; software.canvas.height = h; }
  // Fit the raster to the new pixel grid without changing the shared camera coordinates.
  update(true);
}

const at = event => {
  const box = canvas.getBoundingClientRect();
  return {x: (event.clientX - box.left) * canvas.width / box.width,
          y: (event.clientY - box.top) * canvas.height / box.height};
};
const pointers = new Map();
let pointerStart;
function gesture() {
  const [a, b] = pointers.values();
  return b ? {x: (a.x + b.x)/2, y: (a.y + b.y)/2, span: Math.hypot(a.x-b.x,a.y-b.y)} : a;
}
// Combine input arriving between refreshes into one full-resolution projection.
function requestView() {
  const tick = document.timeline.currentTime;
  if (tick !== inputFrame) {
    inputFrame = tick;
    inputPending = false;
    update();
    paint();
  } else {
    inputPending = true;
    completed = false;
    publish();
  }
}
function beginPointerGesture() {
  if (!pointers.size) return;
  pointerStart = gesture();
  core._view_begin_move();
}
canvas.onpointerdown = event => {
  if (event.button || pointers.size === 2) return;
  canvas.setPointerCapture(event.pointerId);
  pointers.set(event.pointerId, at(event));
  beginPointerGesture();
};
canvas.onpointermove = event => {
  if (!pointers.has(event.pointerId)) return;
  const from = pointerStart;
  pointers.set(event.pointerId, at(event));
  const to = gesture();
  core._view_move(from.x, from.y, to.x, to.y, from.span && to.span ? to.span / from.span : 1);
  requestView();
};
canvas.onpointerup = canvas.onpointercancel = canvas.onlostpointercapture = event => {
  if (pointers.delete(event.pointerId)) beginPointerGesture();
};
canvas.onwheel = event => {
  event.preventDefault();
  const p = at(event);
  clearTimeout(wheelIdle);
  wheelIdle = setTimeout(() => {
    wheelIdle = 0;
    if (projecting) update();
    else { syncLink(); dispatch(); }
  }, 50);
  const units = event.deltaMode === 1 ? 1/3 : event.deltaMode === 2 ? 80 : .01;
  applyAdjustment();
  core._view_scroll(p.x, p.y, Math.log2(1.2) * Math.max(-240, Math.min(240, -event.deltaY * units)));
  if (projector?.draw(ctx, fade, newPass)) {
    projecting = true;
    newPass = false;
    cachedDraws++;
    completed = false;
    slider.value = core._view_slider();
    controls?.refresh();
    dispatch();
  } else requestView();
};
slider.oninput = () => { core._view_depth(slider.valueAsNumber); update(); };
// The embedding page owns the viewer frame, including its resize control.
const fullscreenTarget = window.frameElement?.closest('[data-viewer-fullscreen]') ?? viewport;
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
    document.querySelector('#viewer-error').textContent = 'This browser could not enter display fullscreen.';
  }
});
fullscreenDocument.addEventListener('fullscreenchange', syncFullscreen);
document.addEventListener('keydown', event => {
  if (event.key === 'Escape' && viewport.classList.contains('expanded')) {
    viewport.classList.remove('expanded');
    syncFullscreen();
  }
});
const hash = new URLSearchParams(location.hash.slice(1));
const linked = hash.get('view')?.split(',').map(Number);
const scale = Number(hash.get('scale'));
if (linked?.length >= 2 && linked.slice(0,2).every(Number.isFinite) && scale > 0 && Number.isFinite(scale)) {
  const box = canvas.getBoundingClientRect(), ratio = Math.min(2, Math.max(1, devicePixelRatio));
  const home = Math.max(4 / Math.round(box.width * ratio), 3 / Math.round(box.height * ratio));
  core._view_seek(linked[0], linked[1], Math.min(Number.MAX_VALUE, home / scale));
} else if (linked?.length === 3 && linked.every(Number.isFinite) && linked[2] >= 1) core._view_seek(...linked);
paletteChanged(initialColors());
resize();
new ResizeObserver(resize).observe(canvas);
window.onhashchange = () => location.reload();
controls = await mountFooter(viewport, paletteChanged, fragment);
if (window.frameElement) parent.postMessage({snapshotReady:true}, location.origin);
if (params.has('test')) window.sharedViewer = {
  seek(x,y,z) { core._view_seek(x,y,z); update(); },
  stats: () => ({completed, pendingWorkers, points: core._view_points(), fading: !!core._view_fading(), step: core._view_step(), peakWorkers, transfers, cachedDraws}),
};
