import {formatAppFailure, showAppFailure, showAppReport, watchWasmFailures} from './app-support.js';
import {appIdentity} from './app-identity.js';
import {createProjector} from './project.js';
import createRenderer from './render.js';
import {mountFooter, initialColors} from './footer.js';
import {replaceViewURL} from './share.js';

const canvas = document.querySelector('canvas'), viewport = canvas.closest('main');
const slider = document.querySelector('.zoom-slider');
const gpuCanvas = document.getElementById('gpu-projection');
const fullscreen = document.querySelector('#fullscreen');
const params = new URLSearchParams(location.search);
if (parent !== window) viewport.classList.add('embedded');
else if (params.has('page')) viewport.classList.add('page');
if (params.has('fullscreen')) viewport.classList.add('expanded');
const notice = document.getElementById('viewer-error');
watchWasmFailures(notice, appIdentity);
function report(message, cause) {
  showAppFailure(notice, appIdentity, message, cause);
}
const core = await createRenderer({onAbort: reason => report('The viewer stopped.', reason)})
  .catch(error => {
    report('The viewer could not start. Try reloading in a current version of Chrome with WebAssembly enabled.', error);
    throw error;
  });
let projector, projecting = false, newPass = false, cachedDraws = 0;
let gpuReady = false, gpuRevision = 0, gpuPaletteFrames = 0, gpuZoomFrames = 0, gpuZoom = false;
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
let inputFrame, wheelIdle = 0, moveIdle = 0;
let pinching = false;
let pendingWorkers = 0, peakWorkers = 0, transfers = 0;
const fade = params.get('fade') === '0' || matchMedia('(prefers-reduced-motion: reduce)').matches ? 0 : .5;
const jobs = Number(core._view_jobs());

function fragment() {
  return '#view=' + [core._view_real(), core._view_imaginary(), core._view_zoom()].join(',') + '&palette=' + colors;
}

function syncLink() {
  if (moveIdle) return;
  const hash = fragment();
  replaceViewURL(hash, () => {
    if (window.frameElement) parent.postMessage({view: hash}, location.origin);
  });
}

function flushLink() {
  if (!moveIdle) return;
  clearTimeout(moveIdle);
  moveIdle = 0;
  // For pending input, update() snaps the camera to the pixel grid before syncLink().
  if (!inputPending) syncLink();
}
viewport.addEventListener('lostpointercapture', flushLink);

function paint() {
  if (projecting || !core._view_present(performance.now() / 1000, fade)) return;
  gpuCanvas.hidden = true;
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
      if (!projectZoom(true)) update();
      newPass = false;
    }
    if (projecting) {
      if (gpuZoom && !core._mset_web_gpu_fade(canvas.width, canvas.height, performance.now() / 1000))
        update();
      else if (!gpuZoom) projector.presentFrame(ctx);
    } else paint();
    if (core._view_preview_ready() && !performance.getEntriesByName('shared-preview').length)
      performance.mark('shared-preview');
    if (projecting || core._view_fading()) publish();
    if (!projecting) projector?.cache();
    if (!projecting && !core._view_fading() && !core._view_step() && !completed) {
      completed = true;
      adjustProjection();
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

function fail(reportText) {
  if (failed) return;
  failed = true;
  pool.forEach(slot => slot.worker.terminate());
  showAppReport(notice, appIdentity, 'The renderer stopped.', reportText);
}

for (let i = 0; i < Math.min(6, navigator.hardwareConcurrency || 1); i++) {
  const worker = new Worker(new URL('./shared-worker.js', import.meta.url), {type: 'module'});
  const slot = {worker, busy: false, packet: null};
  pool.push(slot);
  worker.onmessage = ({data}) => {
    if (failed) return;
    if (data.report) return fail(data.report);
    slot.packet = data;
    slot.busy = false;
    pendingWorkers--;
    core.HEAPU8.set(new Uint8Array(data), jobs);
    const published = core._view_accept();
    if (projecting && published) newPass = true;
    dispatch();
  };
  worker.onerror = event => fail(formatAppFailure(appIdentity, event.error));
}

function update(preserveCenter = false) {
  if (failed) return;
  applyAdjustment();
  gpuRevision++;
  gpuCanvas.hidden = true;
  projector?.cameraChanged();
  if (gpuReady) core._mset_web_gpu_reset(0);
  projecting = newPass = gpuZoom = false;
  if (!core._view_frame(canvas.width, canvas.height, preserveCenter))
    return fail(formatAppFailure(appIdentity, new Error('Could not allocate the view.')));
  completed = false;
  slider.value = core._view_slider();
  controls?.refresh();
  if (!wheelIdle) syncLink();
  dispatch();
}

function adjustProjection() {
  if (gpuReady && core._mset_web_gpu_palette(canvas.width, canvas.height, gpuRevision,
                                           performance.now() / 1000)) {
    gpuPaletteFrames++;
    gpuCanvas.hidden = false;
    return true;
  }
  gpuCanvas.hidden = true;
  return projector?.adjust(ctx);
}

function startGpuProjection(now) {
  const state = core._mset_web_gpu_tick(canvas.width, canvas.height, now / 1000);
  if (!state) requestAnimationFrame(startGpuProjection);
  else if (state > 0) {
    gpuReady = true;
    if (completed && !pendingWorkers) adjustProjection();
  }
}

let snapshotPending;
function gpuSnapshot() {
  if (gpuCanvas.hidden) return null;
  if (snapshotPending) return snapshotPending;
  const width = gpuCanvas.width, height = gpuCanvas.height;
  if (!core._mset_web_gpu_snapshot()) return Promise.reject(Error('Could not copy the displayed image.'));
  snapshotPending = new Promise((resolve, reject) => {
    function read() {
      const status = core._mset_web_gpu_snapshot_status();
      if (!status) { requestAnimationFrame(read); return; }
      if (status < 0) { reject(Error('Could not copy the displayed image.')); return; }
      const ptr = Number(core._mset_web_gpu_snapshot_pixels());
      const pixels = new Uint8ClampedArray(core.HEAPU8.slice(ptr, ptr + width * height * 4));
      core._mset_web_gpu_snapshot_end();
      resolve(new ImageData(pixels, width, height));
    }
    requestAnimationFrame(read);
  }).finally(() => { snapshotPending = null; });
  return snapshotPending;
}

let colorKey, adjustedDisplay = false;
function applyAdjustment() {
  if (!adjustedDisplay) return;
  adjustedDisplay = false;
  core._view_apply_adjustment();
  if (gpuReady) core._mset_web_gpu_reset(1);
  projector?.reset();
}
function readRamp(stops) {
  const memory = core.HEAPU8.buffer;
  return {
    colors: new Uint8Array(memory, Number(core._view_colors()), stops * 4),
    positions: new Float32Array(memory, Number(core._view_positions()), stops),
  };
}
function paletteChanged(values) {
  if (values === colors) return;
  if (projecting) update();
  colors = values;
  const [seed, rotation, stops, cycles, saturation, contrast, brightness] = colors.split(',').map(Number);
  const key = [seed, rotation, stops, cycles, contrast].join(',');
  if (key === colorKey) {
    core._view_adjust(saturation, brightness);
    if (completed && !pendingWorkers && adjustProjection()) {
      adjustedDisplay = true;
      syncLink();
      return;
    }
    core._view_apply_adjustment();
    paint();
  } else {
    colorKey = key;
    gpuRevision++;
    gpuCanvas.hidden = true;
    if (gpuReady) core._mset_web_gpu_reset(1);
    if (!core._view_palette(seed, rotation, stops, cycles, saturation, contrast, brightness))
      throw Error('Could not generate the palette.');
  }
  adjustedDisplay = false;
  projector?.reset();
  if (core._view_pixels()) { completed = false; syncLink(); publish(); }
}

function resize() {
  const box = canvas.getBoundingClientRect(), ratio = Math.min(2, Math.max(1, devicePixelRatio));
  const w = Math.max(1, Math.round(box.width * ratio)), h = Math.max(1, Math.round(box.height * ratio));
  if (canvas.width === w && canvas.height === h && core._view_pixels()) return;
  controls?.cancelGesture();
  canvas.width = w; canvas.height = h;
  gpuCanvas.width = w; gpuCanvas.height = h;
  if (bitmap) { software.canvas.width = w; software.canvas.height = h; }
  // Fit the raster to the new pixel grid without changing the shared camera coordinates.
  update(true);
}

// Combine input arriving between refreshes into one full-resolution projection.
function requestView(waitForFrame = false) {
  const tick = document.timeline.currentTime;
  if (!waitForFrame && tick !== inputFrame) {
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
function beginMove(contacts) {
  pinching = contacts === 2;
  core._view_begin_move();
}
function moveView(x, y, toX, toY, factor) {
  core._view_move(x, y, toX, toY, factor);
  // Chrome delivers each finger separately. Paint their combined camera once per refresh.
  requestView(pinching);
  // After the first frame, defer link updates until release or a pause.
  clearTimeout(moveIdle);
  moveIdle = setTimeout(flushLink, 250);
}
function projectZoom(capture) {
  if (gpuReady && (!projecting || gpuZoom) &&
      core._mset_web_gpu_zoom(canvas.width, canvas.height, performance.now() / 1000,
                            fade !== 0, capture)) {
    gpuZoom = true;
    gpuZoomFrames++;
    gpuCanvas.hidden = false;
    return true;
  }
  if (gpuZoom && gpuReady) core._mset_web_gpu_reset(0);
  gpuZoom = false;
  gpuCanvas.hidden = true;
  return projector?.draw(ctx, fade, capture);
}

function zoomView(x, y, octaves) {
  clearTimeout(wheelIdle);
  wheelIdle = setTimeout(() => {
    wheelIdle = 0;
    if (projecting) update();
    else { syncLink(); dispatch(); }
  }, 50);
  applyAdjustment();
  gpuCanvas.hidden = true;
  core._view_scroll(x, y, octaves);
  if (projectZoom(newPass)) {
    projecting = true;
    newPass = false;
    cachedDraws++;
    completed = false;
    slider.value = core._view_slider();
    controls?.refresh();
    dispatch();
  } else requestView();
}
function setDepth(value) { core._view_depth(value); update(); }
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
if (params.has('gpu') && !params.has('software') && navigator.gpu && core._mset_web_gpu_tick)
  requestAnimationFrame(startGpuProjection);
new ResizeObserver(resize).observe(canvas);
window.onhashchange = () => location.reload();
controls = await mountFooter(viewport, paletteChanged, readRamp, setDepth, fragment, zoomView, beginMove, moveView, gpuSnapshot)
  .catch(error => {
    report('The viewer controls could not start.', error);
    throw error;
  });
if (window.frameElement) parent.postMessage({snapshotReady:true}, location.origin);
if (params.has('test')) window.sharedViewer = {
  seek(x,y,z) { core._view_seek(x,y,z); update(); },
  stats: () => ({completed, pendingWorkers, points: core._view_points(), fading: !!core._view_fading(), step: core._view_step(), peakWorkers, transfers, cachedDraws, gpuPaletteFrames, gpuZoomFrames}),
};
