import createSampler from './sampler.js';
import {maxStopCount, paletteWithStops} from './palettes.js';

const ready = createSampler().then(wasm => {
  const map = wasm._malloc(maxStopCount * 4);
  const stops = wasm._malloc(maxStopCount * Float32Array.BYTES_PER_ELEMENT);
  return {wasm, map: BigInt(map), stops: BigInt(stops)};
});
let buffer = 0n, capacity = 0;

const orbitBlocks = new Map();
function checkpointBlock(wasm, key, count) {
  if (!key || !wasm._mandelbrot_checkpoint_region) return 0n;
  let pointer = orbitBlocks.get(key);
  if (!pointer) {
    const bytes = count * 40;
    pointer = BigInt(wasm._malloc(bytes));
    if (!pointer) return 0n;
    wasm.HEAPU8.fill(0, Number(pointer), Number(pointer) + bytes);
    orbitBlocks.set(key, pointer);
  }
  return pointer;
}

let previousPalette;
self.onmessage = async ({data: job}) => {
  try {
    const {wasm, map, stops} = await ready;
    if (job.releaseOrbits) {
      for (const pointer of orbitBlocks.values()) wasm._free(pointer);
      orbitBlocks.clear();
      return;
    }
    const {width, height, left, top, stride, scale, iterations} = job;
    const palette = job.palette;
    if (!previousPalette || palette.seed !== previousPalette.seed ||
        palette.stops !== previousPalette.stops || palette.contrast !== previousPalette.contrast) {
      const values = paletteWithStops(palette.seed, palette.stops, palette.contrast);
      wasm.HEAPU8.set(values.colors, Number(map));
      wasm.HEAPF32.set(values.positions, Number(stops) / 4);
      previousPalette = palette;
    }
    const count = job.indices?.length ?? width * height;
    if (capacity < count) {
      if (buffer) wasm._free(buffer);
      buffer = BigInt(wasm._malloc(count * 10));
      if (!buffer) throw new Error('Could not allocate the still image samples');
      capacity = count;
    }
    const colors = buffer + BigInt(capacity * 4);
    const indices = colors + BigInt(capacity * 4);
    const start = job.estimate ? performance.now() : 0;
    const firstX = left + (job.offsetX ?? 0.5), firstY = top + (job.offsetY ?? 0.5);
    const saved = job.saved;
    let resumed = 0, terminal = 0;
    const pointer = checkpointBlock(wasm, job.checkpoint, width * height);
    if (pointer) {
      if (job.auditOrbits) {
        const first = Number(pointer) / 8;
        for (let i = 0; i < count; i++) {
          const at = wasm.HEAPF64[first + (job.indices ? job.indices[i] : i) * 5];
          if (at > 0 && at < iterations) resumed++;
          else if (at < 0) terminal++;
        }
      }
      if (job.indices) new Uint16Array(wasm.HEAPU8.buffer, Number(indices), count).set(job.indices);
      wasm._mandelbrot_checkpoint_region(buffer, pointer, job.indices ? indices : 0n,
        count, firstX, firstY, scale, stride, width, height, iterations);
      if (job.provisional) {
        const states = Number(pointer) / Float64Array.BYTES_PER_ELEMENT;
        let unfinished = 0;
        for (let i = 0; i < count; i++)
          if (wasm.HEAPF64[states + i * 5] > 0) unfinished++;
        // On a slow-escaping boundary a mostly unresolved coarse strip gives
        // little feedback. Extend just that strip while the pointer moves.
        if (unfinished > count / 2)
          wasm._mandelbrot_checkpoint_region(buffer, pointer, 0n, count,
            firstX, firstY, scale, stride, width, height, 8192);
      }
    } else if (job.indices) {
      const columns = new Uint16Array(wasm.HEAPU8.buffer, Number(indices), count);
      let missing = 0;
      if (saved) {
        for (let i = 0; i < count; i++)
          if (Number.isNaN(saved[i])) columns[missing++] = job.indices[i];
      } else {
        columns.set(job.indices);
        missing = count;
      }
      if (missing)
        wasm._mandelbrot_selected_region(buffer, indices, missing, firstX, firstY, scale, width, iterations);
      if (saved) {
        // Expand the packed answers backwards, so unread answers stay intact.
        const output = wasm.HEAPF32.subarray(Number(buffer) / 4, Number(buffer) / 4 + count);
        for (let i = count - 1; i >= 0; i--)
          output[i] = Number.isNaN(saved[i]) ? output[--missing] : saved[i];
      }
    } else if (saved) {
      wasm.HEAPF32.set(saved, Number(buffer) / 4);
      for (let row = 0; row < height; row++) {
        const start = row * width;
        for (let col = 0; col < width;) {
          if (!Number.isNaN(saved[start + col])) { col++; continue; }
          const begin = col++;
          while (col < width && Number.isNaN(saved[start + col])) col++;
          wasm._mandelbrot_strided_region(buffer + BigInt((start + begin) * 4),
            firstX + begin * stride, firstY + row * stride, scale, stride, col - begin, 1, iterations);
        }
      }
    } else {
      wasm._mandelbrot_strided_region(buffer, firstX, firstY, scale, stride, width, height, iterations);
    }
    wasm._colorize_cyclic(colors, buffer, BigInt(count), map, stops, palette.stops, palette.phase / 360, 0.125 * (palette.cycles ?? 1));
    if (job.estimate) {
      self.postMessage({millisecondsPerPoint: Math.max(0.1, performance.now() - start) / count});
      return;
    }
    const rgba = wasm.HEAPU8.slice(Number(colors), Number(colors) + count * 4);
    const first = Number(buffer) / 4;
    const escapes = wasm.HEAPF32.slice(first, first + count);
    if (job.provisional) {
      // Leave unresolved samples transparent over the previous projection.
      // The worker's orbit block still contains their continuation state.
      const states = Number(pointer) / Float64Array.BYTES_PER_ELEMENT;
      const colors = new Uint32Array(rgba.buffer);
      for (let i = 0; i < count; i++) {
        if (escapes[i] < 0 && (!pointer || wasm.HEAPF64[states + i * 5] !== -1)) {
          escapes[i] = NaN;
          colors[i] = 0;
        }
      }
    }
    const result = {rgba, escapes, palette};
    if (job.auditOrbits) Object.assign(result, {resumed, terminal});
    if (job.checkpoint && !pointer) result.checkpointUnavailable = true;
    self.postMessage(result, [rgba.buffer, escapes.buffer]);
  } catch (error) {
    self.postMessage({error: error.message});
  }
};
