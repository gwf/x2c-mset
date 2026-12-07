import {paletteWithStops} from './palettes.js';

// Palette-independent inputs to the existing Canvas drawing operations. Drawing
// still executes immediately on the original context; replay is color-only.
export class PaletteImages {
  constructor(palette) {
    this.palette = palette; this.revision = 0;
    this.contexts = new WeakMap(); this.arrays = new WeakMap();
    this.liveContexts = [];
    this.metrics = {sampleJobs: 0, samplePoints: 0, recolors: 0, lastRecolorMs: 0};
  }
  colors(values, palette = this.palette) {
    const key = [palette.seed, palette.stops, palette.contrast].join('/');
    if (this.preparedKey !== key) { this.prepared = paletteWithStops(palette.seed, palette.stops, palette.contrast); this.preparedKey = key; }
    const {colors, positions} = this.prepared;
    const phase = Math.fround(palette.phase / 360), stops = palette.stops;
    const repeats = palette.cycles ?? 1;
    const out = new Uint32Array(values.length);
    for (let i = 0; i < values.length; i++) {
      const value = values[i];
      if (Number.isNaN(value)) { out[i] = 0; continue; }
      if (value < 0) { out[i] = 0xff000000; continue; }
      let tone = .125 * Math.log2(Math.fround(1 + value));
      if (tone < .42) { const t = Math.min(1, (.42 - tone) / (.42 - .14)); tone = Math.max(0, tone - .14 * t * t); }
      const index = tone * repeats + phase, cycle = index - Math.floor(index);
      let lo = 0, hi = stops;
      while (hi - lo > 1) { const mid = (lo + hi) >> 1; if (cycle < positions[mid]) hi = mid; else lo = mid; }
      const weight = (cycle - positions[lo]) / ((hi === stops ? 1 : positions[hi]) - positions[lo]);
      const a = lo * 4, b = (hi === stops ? 0 : hi) * 4;
      const r = Math.floor(colors[a] + weight * (colors[b] - colors[a]) + .5);
      const g = Math.floor(colors[a + 1] + weight * (colors[b + 1] - colors[a + 1]) + .5);
      const blue = Math.floor(colors[a + 2] + weight * (colors[b + 2] - colors[a + 2]) + .5);
      out[i] = (r | g << 8 | blue << 16 | 0xff000000) >>> 0;
    }
    return out;
  }
  worker(data) {
    this.metrics.sampleJobs++; this.metrics.samplePoints += data.escapes.length;
    const same = Object.keys(this.palette).every(k => this.palette[k] === data.palette[k]);
    const rgba = same ? data.rgba : new Uint8Array(this.colors(data.escapes).buffer);
    const ref = {kind: 'samples', values: data.escapes};
    this.arrays.set(rgba.buffer, ref);
    return rgba;
  }
  buffer(pixels) {
    const ref = {kind: 'buffer', length: pixels.length, ops: [], pixels: new WeakRef(pixels), revision: this.revision};
    this.arrays.set(pixels.buffer, ref);
    return ref;
  }
  array(pixels) {
    const ref = this.arrays.get(pixels.buffer);
    if (!ref) throw Error('Missing palette provenance for a pixel buffer.');
    if (ref.kind !== 'buffer') return ref;
    ref.sealed = true;
    return {kind: 'prefix', buffer: ref, count: ref.ops.length};
  }
  refresh(pixels) {
    const state=this.arrays.get(pixels.buffer);
    if(state?.kind==='buffer'&&state.revision!==this.revision){pixels.set(this.resolver().array({kind:'prefix',buffer:state,count:state.ops.length}));state.revision=this.revision;}
  }
  // A pan must not keep every preceding full-view buffer alive. When the
  // source contains raw samples, capture only the copied rectangle. NaN means
  // an unfilled pixel; its RGBA value is transparent, rather than interior black.
  scalarValues(ref) {
    if (ref.kind === 'samples') return ref.values;
    if (ref.kind !== 'prefix') return null;
    const buffer = ref.buffer;
    if (buffer.scalarCache?.count === ref.count) { const cached = buffer.scalarCache.values.deref(); if (cached) return cached; }
    const sources = buffer.ops.slice(0, ref.count).map(op => this.scalarValues(op.source));
    if (sources.some(source => !source)) return null;
    const values = new Float32Array(buffer.length).fill(NaN);
    for (let n = 0; n < ref.count; n++) {
      const op = buffer.ops[n], source = sources[n];
      if (op.kind === 'copy') {
        for (let y = 0; y < op.height; y++) values.set(source.subarray((y + op.sy) * op.sourcePitch + op.sx,
          (y + op.sy) * op.sourcePitch + op.sx + op.width), (y + op.dy) * op.targetPitch + op.dx);
      } else {
        const j = op.job, origin = j.y * op.pitch + j.x;
        if (j.indices) for (let i = 0; i < j.indices.length; i++) {
          const at = j.indices[i]; values[origin + Math.floor(at / j.width) * op.pitch + at % j.width] = source[i];
        } else for (let y = 0, i = 0; y < j.height; y++) for (let x = 0; x < j.width; x++, i++)
          values[origin + y * j.stride * op.pitch + x * j.stride] = source[i];
      }
    }
    buffer.scalarCache = {count: ref.count, values: new WeakRef(values)};
    return values;
  }
  copy(source, target, sourcePitch, targetPitch, sx, sy, dx, dy, width, height) {
    this.refresh(source);
    let ref = this.array(source);
    const scalars = this.scalarValues(ref);
    const destination = this.arrays.get(target.buffer);
    if (scalars && !destination.sealed && (!destination.ops.length || destination.seed && destination.ops.length === 1)) {
      if (!destination.seed) {
        destination.seed = {kind: 'samples', values: new Float32Array(destination.length).fill(NaN)};
        destination.ops.push({kind: 'copy', source: destination.seed, sourcePitch: targetPitch, targetPitch,
          sx: 0, sy: 0, dx: 0, dy: 0, width: targetPitch, height: destination.length / targetPitch});
      }
      for (let y = 0; y < height; y++) destination.seed.values.set(scalars.subarray((y + sy) * sourcePitch + sx,
        (y + sy) * sourcePitch + sx + width), (y + dy) * targetPitch + dx);
      return;
    }
    if (scalars) {
      const values = new Float32Array(width * height);
      for (let y = 0; y < height; y++) values.set(scalars.subarray((y + sy) * sourcePitch + sx,
        (y + sy) * sourcePitch + sx + width), y * width);
      ref = {kind: 'samples', values};
      sourcePitch = width; sx = sy = 0;
    }
    this.arrays.get(target.buffer).ops.push({kind: 'copy', source: ref, sourcePitch, targetPitch, sx, sy, dx, dy, width, height});
  }
  store(target, job, data, pitch) {
    this.arrays.get(target.buffer).ops.push({kind: 'store', source: this.array(data), job: {...job}, pitch});
  }
  sampleData(data, pixels, width, height, step, pitch) {
    this.arrays.set(data.data.buffer, {kind: 'grid', source: this.array(pixels), width, height, step, pitch});
  }
  mappedData(data, pixels, indices) {
    this.arrays.set(data.data.buffer, {kind: 'mapped', source: this.array(pixels), indices});
  }
  context(canvas, options = {}) {
    const existing = this.contexts.get(canvas); if (existing) return existing.proxy;
    const ctx = canvas.getContext('2d', options);
    const state = {ctx, canvas, opaque: options.alpha === false, clips: [], path: [], stack: [], revision: this.revision};
    state.version = this.version(state, null, null);
    const cache = this;
    state.proxy = new Proxy(ctx, {
      get(target, key) {
        if (key === 'canvas') return canvas;
        const member = target[key]; if (typeof member !== 'function') return member;
        return (...args) => {
          cache.ensureSize(state);
          cache.ensureColor(state);
          if (key === 'save') state.stack.push(state.clips.slice());
          if (key === 'restore') state.clips = state.stack.pop() ?? [];
          if (key === 'beginPath') state.path = [];
          if (key === 'rect') state.path.push({args: args.slice(), matrix: cache.matrix(ctx)});
          if (key === 'clip') state.clips = [...state.clips, {rects: state.path.slice(), rule: args[0] ?? 'nonzero'}];
          let op;
          if (key === 'drawImage') {
            const source = cache.contexts.get(args[0]);
            if (source) { cache.ensureSize(source); cache.ensureColor(source); }
            if (!source) throw Error('Untracked palette image.');
            op = {kind: key, source: source.version, args: args.slice(1), state: cache.drawState(state)};
          } else if (key === 'putImageData') {
            const data = args[0], source = cache.arrays.get(data.data.buffer);
            if (!source) throw Error('Untracked palette image data.');
            op = {kind: key, source, width: data.width, height: data.height, args: args.slice(1)};
          } else if (key === 'fillRect' || key === 'clearRect') {
            op = {kind: key, args: args.slice(), state: cache.drawState(state)};
          }
          if (op) {
            const independent = cache.overwrites(state, op);
            state.version = cache.version(state, independent ? null : state.version, op);
            state.revision = cache.revision;
          }
          const result = member.apply(target, args);
          if (key === 'getImageData') cache.arrays.set(result.data.buffer, {kind: 'read', source: state.version, args: args.slice()});
          return result;
        };
      },
      set(target, key, value) { target[key] = value; return true; },
    });
    this.contexts.set(canvas, state);
    if (this.liveContexts.length % 256 === 0) this.liveContexts = this.liveContexts.filter(r => r.deref());
    this.liveContexts.push(new WeakRef(state));
    if (!this.display) this.display = state;
    return state.proxy;
  }
  ensureSize(state) {
    if(state.version.width!==state.canvas.width||state.version.height!==state.canvas.height){state.clips=[];state.path=[];state.stack=[];state.version=this.version(state,null,null);state.revision=this.revision;}
  }
  matrix(ctx) { const m = ctx.getTransform(); return [m.a, m.b, m.c, m.d, m.e, m.f]; }
  drawState(s) {
    return {matrix: this.matrix(s.ctx), alpha: s.ctx.globalAlpha, composite: s.ctx.globalCompositeOperation,
      smooth: s.ctx.imageSmoothingEnabled, quality: s.ctx.imageSmoothingQuality, fill: s.ctx.fillStyle, clips: s.clips.slice()};
  }
  version(state, previous, op) {
    return {kind: 'canvas', width: state.canvas.width, height: state.canvas.height, opaque: state.opaque,
      owner: new WeakRef(state), previous, op};
  }
  markOpaque(canvas) {
    const state = this.contexts.get(canvas); state.opaque = true; state.version.opaque = true;
  }
  overwrites(s, op) {
    if (op.kind === 'putImageData') return op.args.length === 2 && op.args[0] === 0 && op.args[1] === 0 && op.width === s.canvas.width && op.height === s.canvas.height;
    const a = op.state;
    const covers = (rect, matrix) => {
      if(matrix[1]||matrix[2])return false;
      const [x,y,w,h]=rect,[sx,,,sy,tx,ty]=matrix;
      return Math.min(x*sx+tx,(x+w)*sx+tx)<=0&&Math.max(x*sx+tx,(x+w)*sx+tx)>=s.canvas.width&&Math.min(y*sy+ty,(y+h)*sy+ty)<=0&&Math.max(y*sy+ty,(y+h)*sy+ty)>=s.canvas.height;
    };
    if (a.clips.some(c=>c.rects.length!==1||!covers(c.rects[0].args,c.rects[0].matrix)) || a.alpha !== 1 || a.composite !== 'source-over' || a.matrix[1] || a.matrix[2]) return false;
    let rect;
    if (op.kind === 'drawImage' && op.source.opaque) rect = op.args.length === 2 ? [...op.args, op.source.width, op.source.height] : op.args.length === 4 ? op.args : null;
    if (op.kind === 'fillRect' && typeof a.fill === 'string' && /^#[\da-f]{6}$/i.test(a.fill)) rect = op.args;
    if (!rect) return false;
    const [x,y,w,h] = rect, [sx,, ,sy,tx,ty] = a.matrix;
    return Math.min(x*sx+tx,(x+w)*sx+tx) <= 0 && Math.max(x*sx+tx,(x+w)*sx+tx) >= s.canvas.width &&
      Math.min(y*sy+ty,(y+h)*sy+ty) <= 0 && Math.max(y*sy+ty,(y+h)*sy+ty) >= s.canvas.height;
  }
  resolver() {
    const memo = new Map(), cache = this;
    function array(ref) {
      if (memo.has(ref)) return memo.get(ref);
      let out;
      if (ref.kind === 'samples') out = cache.colors(ref.values);
      else if (ref.kind === 'read') { const im = canvas(ref.source).getContext('2d').getImageData(...ref.args); out = new Uint32Array(im.data.buffer); }
      else if (ref.kind === 'grid') {
        const source = array(ref.source); out = new Uint32Array(ref.width * ref.height);
        for (let y=0;y<ref.height;y++) for (let x=0;x<ref.width;x++) out[y*ref.width+x] = source[y*ref.step*ref.pitch+x*ref.step];
      } else if (ref.kind === 'mapped') {
        const source = array(ref.source); out = new Uint32Array(ref.indices.length);
        for(let i=0;i<out.length;i++) if(ref.indices[i]!==0xffffffff) out[i]=source[ref.indices[i]];
      } else if (ref.kind === 'prefix') {
        const live=ref.buffer.pixels.deref();
        if(ref.count===ref.buffer.ops.length&&ref.buffer.revision===cache.revision&&live){memo.set(ref,live);return live;}
        out = new Uint32Array(ref.buffer.length);
        for(let n=0;n<ref.count;n++) {
          const op=ref.buffer.ops[n], source=array(op.source);
          if(op.kind==='copy') for(let y=0;y<op.height;y++) out.set(source.subarray((y+op.sy)*op.sourcePitch+op.sx,(y+op.sy)*op.sourcePitch+op.sx+op.width),(y+op.dy)*op.targetPitch+op.dx);
          else {
            const j=op.job,origin=j.y*op.pitch+j.x;
            if(j.indices) for(let i=0;i<j.indices.length;i++){const at=j.indices[i];out[origin+Math.floor(at/j.width)*op.pitch+at%j.width]=source[i];}
            else for(let y=0,i=0;y<j.height;y++)for(let x=0;x<j.width;x++,i++)out[origin+y*j.stride*op.pitch+x*j.stride]=source[i];
          }
        }
        if(ref.count===ref.buffer.ops.length&&live){live.set(out);ref.buffer.revision=cache.revision;}
      } else throw Error('Unknown palette array recipe.');
      memo.set(ref,out); return out;
    }
    function canvas(ref) {
      if(memo.has(ref)) return memo.get(ref);
      const owner=ref.owner.deref();
      if(owner?.version===ref&&owner.revision===cache.revision){memo.set(ref,owner.canvas);return owner.canvas;}
      const output=new OffscreenCanvas(ref.width,ref.height),ctx=output.getContext('2d',{alpha:!ref.opaque});
      const ops=[];for(let node=ref;node;node=node.previous)if(node.op)ops.push(node.op);
      for(let i=ops.length-1;i>=0;i--){const op=ops[i];
        if(op.kind==='putImageData'){const rgba=array(op.source);ctx.putImageData(new ImageData(new Uint8ClampedArray(rgba.buffer,rgba.byteOffset,rgba.byteLength),op.width,op.height),...op.args);continue;}
        ctx.save();const a=op.state;
        for(const clip of a.clips){ctx.beginPath();for(const rect of clip.rects){ctx.setTransform(...rect.matrix);ctx.rect(...rect.args);}ctx.clip(clip.rule);}
        ctx.setTransform(...a.matrix);ctx.globalAlpha=a.alpha;ctx.globalCompositeOperation=a.composite;ctx.imageSmoothingEnabled=a.smooth;ctx.imageSmoothingQuality=a.quality;ctx.fillStyle=a.fill;
        if(op.kind==='drawImage')ctx.drawImage(canvas(op.source),...op.args);else ctx[op.kind](...op.args);ctx.restore();
      }
      if (owner?.version === ref) {
        const target = owner.ctx;
        target.save(); target.resetTransform(); target.globalAlpha = 1;
        target.globalCompositeOperation = 'copy'; target.imageSmoothingEnabled = false;
        target.drawImage(output, 0, 0); target.restore();
        owner.revision = cache.revision;
        memo.set(ref, owner.canvas); return owner.canvas;
      }
      memo.set(ref,output);return output;
    }
    return {array,canvas};
  }
  ensureColor(state) {
    if(state.revision===this.revision)return;
    const image=this.resolver().canvas(state.version),c=state.ctx;
    if(state.revision===this.revision)return;
    c.save();c.resetTransform();c.globalAlpha=1;c.globalCompositeOperation='copy';c.imageSmoothingEnabled=false;c.drawImage(image,0,0);c.restore();state.revision=this.revision;
  }
  recolor(palette) {
    const started=performance.now();this.palette=palette;this.revision++;
    this.ensureColor(this.display);
    this.metrics.recolors++;this.metrics.lastRecolorMs=performance.now()-started;
  }
  diagnostics() {
    // Inspect retained inputs only when requested; avoid one WeakRef allocation
    // for every tiny worker reply during ordinary rendering.
    this.liveContexts = this.liveContexts.filter(r => r.deref());
    const seen = new Set(), pending = this.liveContexts.map(r => r.deref()?.version);
    let scalarBytes = 0;
    while (pending.length) {
      const ref = pending.pop(); if (!ref || seen.has(ref)) continue; seen.add(ref);
      if (ref.kind === 'samples') scalarBytes += ref.values.byteLength;
      else if (ref.kind === 'prefix') for (let i = 0; i < ref.count; i++) pending.push(ref.buffer.ops[i].source);
      else if (ref.kind === 'canvas') pending.push(ref.previous, ref.op?.source);
      else pending.push(ref.source);
    }
    return {...this.metrics,scalarBytes,liveCanvases:this.liveContexts.length,palette:{...this.palette}};
  }
}
