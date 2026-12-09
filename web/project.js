// Project retained Wasm sample grids into the current 2D canvas.
// The renderer supplies the layer order, camera bounds and filter coefficients.
const vertex = `#version 300 es
void main() {
  vec2 p = vec2((gl_VertexID << 1) & 2, gl_VertexID & 2);
  gl_Position = vec4(2.0 * p - 1.0, 0, 1);
}`;
const uniforms = `#version 300 es
precision highp float;
precision highp int;
uniform highp sampler2D src, phases, previous;
uniform vec4 box;
uniform vec2 dims;
uniform vec3 oldView;
uniform int level;
uniform float opacity;
out vec4 color;
vec4 pixel(ivec2 p) {
  return texelFetch(src, clamp(p, ivec2(0), textureSize(src, level) - 1), level);
}`;

function filter(axis) {
  return `void main() {
    float at = clamp((gl_FragCoord.${axis} - box.${axis}) / box.z - .5, 0., dims.${axis} - 1.);
    if (box.w == 0.) {
      float center = (gl_FragCoord.${axis} - box.${axis}) / box.z;
      float lo = max(0., center - .5/box.z), hi = min(dims.${axis}, center + .5/box.z);
      ivec2 p = ivec2(gl_FragCoord.xy);
      color = vec4(0.);
      for (int k = int(floor(lo)); k < int(ceil(hi)); k++) {
        p.${axis} = k;
        color += pixel(p) * (min(hi, float(k+1)) - max(lo, float(k)));
      }
      color /= max(hi-lo, .00001);
      return;
    }
    int phase = int(floor(fract(at) * box.w + .5)) * (256 / int(box.w));
    vec4 a = texelFetch(phases, ivec2(phase, 0), 0);
    vec4 b = texelFetch(phases, ivec2(phase, 1), 0);
    ivec2 p = ivec2(gl_FragCoord.xy);
    p.${axis} = int(floor(at)) - 2;
    ivec2 step = ivec2(${axis === 'x' ? '1, 0' : '0, 1'});
    ivec2 hi = textureSize(src, level) - 1;
    hi.${axis} = int(dims.${axis}) - 1;
    color = pixel(min(p, hi)) * a.x + pixel(min(p + step, hi)) * a.y +
            pixel(min(p + 2*step, hi)) * a.z + pixel(min(p + 3*step, hi)) * a.w +
            pixel(min(p + 4*step, hi)) * b.x + pixel(min(p + 5*step, hi)) * b.y;
  }`;
}

const present = `void main() {
  vec2 here = vec2(gl_FragCoord.x, dims.y - gl_FragCoord.y);
  color = pixel(ivec2(here));
  vec2 pos = (here - oldView.xy) / oldView.z - .5;
  ivec2 size = textureSize(previous, 0);
  if (opacity > 0. && all(greaterThanEqual(pos, vec2(0.))) && all(lessThanEqual(pos, vec2(size-1)))) {
    vec2 t = fract(pos);
    t = t*t*(3. - 2.*t);
    vec4 prior = texture(previous, (floor(pos) + t + .5) / vec2(size));
    color = mix(color, prior, opacity);
  }
}`;

export function createProjector(core) {
  const surface = new OffscreenCanvas(1, 1);
  const gl = surface.getContext('webgl2', {alpha: false, antialias: false, depth: false, stencil: false});
  if (!gl) return null;
  const maxSize = gl.getParameter(gl.MAX_TEXTURE_SIZE);

  function program(fragment) {
    const id = gl.createProgram();
    for (const [stage, source] of [[gl.VERTEX_SHADER, vertex], [gl.FRAGMENT_SHADER, uniforms + fragment]]) {
      const shader = gl.createShader(stage);
      gl.shaderSource(shader, source);
      gl.compileShader(shader);
      gl.attachShader(id, shader);
      gl.deleteShader(shader);
    }
    gl.linkProgram(id);
    if (!gl.getProgramParameter(id, gl.LINK_STATUS)) throw Error(gl.getProgramInfoLog(id));
    gl.useProgram(id);
    const names = ['src', 'phases', 'previous', 'box', 'level', 'dims', 'oldView', 'opacity'];
    const u = Object.fromEntries(names.map(name => [name, gl.getUniformLocation(id, name)]));
    gl.uniform1i(u.src, 0);
    gl.uniform1i(u.phases, 1);
    gl.uniform1i(u.previous, 2);
    return {id, u};
  }
  function bind(unit, texture) {
    gl.activeTexture(gl.TEXTURE0 + unit);
    gl.bindTexture(gl.TEXTURE_2D, texture);
  }
  function texture(filter = gl.LINEAR) {
    const image = gl.createTexture();
    bind(0, image);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, filter);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, filter);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    return image;
  }
  function storage(image, w, h, bytes = null) {
    bind(0, image);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, w, h, 0, gl.RGBA, gl.UNSIGNED_BYTE, bytes);
  }
  const horizontal = program(filter('x')), vertical = program(filter('y')), show = program(present);
  // The settled grid stores a 16-bit palette key per pixel. Keeping it on
  // the GPU lets both dials replace a small RGBA table and draw immediately.
  const lookup = program(`void main() {
    ivec2 p = ivec2(gl_FragCoord.x, dims.y - gl_FragCoord.y);
    ivec2 key = ivec2(round(texelFetch(src, p, 0).rg * 255.));
    color = texelFetch(phases, key, 0);
  }`);
  const keys = texture(gl.NEAREST), table = texture(gl.NEAREST);
  let keyRevision = -1;
  const framebuffer = gl.createFramebuffer(), grid = texture(gl.NEAREST), scratch = texture();
  const frames = [texture(), texture()], images = [];
  const publishedFrame = texture();
  let revision = -1, last, transition, index = 0, scratchHeight = 0, origin;
  function target(image) {
    gl.bindFramebuffer(gl.FRAMEBUFFER, image ? framebuffer : null);
    if (image) gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, image, 0);
  }
  function descriptors(count) {
    return new Float64Array(core.HEAPU8.buffer, Number(core._view_layer_data()), count * 14);
  }
  function reset() {
    for (const image of images) gl.deleteTexture(image.texture);
    images.length = 0;
    keyRevision = revision = -1;
    last = null;
    transition = null;
  }
  function upload(data) {
    const [ptr, w, h, , , , step] = data;
    if (w > maxSize || h > maxSize) return null;
    const tex = texture();
    storage(tex, w, h, core.HEAPU8.subarray(ptr, ptr + 4*w*h));
    if (step === 1) gl.generateMipmap(gl.TEXTURE_2D);
    return {texture: tex, w, h, step, sparse: !!data[11], id: data[12]};
  }
  function cache() {
    if (gl.isContextLost() || revision === core._view_publication()) return;
    const count = core._view_cache_layers(), data = descriptors(count);
    const old = new Map(images.map(im => [im.id, im]));
    images.length = 0;
    origin = core._view_origin_layer();
    for (let i = 0; i < count; i++) {
      const row = data.subarray(14*i), id = row[12];
      const image = old.get(id) ?? upload(row);
      if (!image) break;
      old.delete(id);
      images.push(image);
    }
    for (const im of old.values()) gl.deleteTexture(im.texture);
    if (images.length !== count || gl.getError() !== gl.NO_ERROR) reset();
    revision = core._view_publication();
  }

  function cacheKeys(ctx) {
    const ptr = Number(core._view_color_keys());
    const {width, height} = ctx.canvas;
    if (!ptr || width > maxSize || height > maxSize || gl.isContextLost()) return false;
    if (keyRevision !== core._view_publication()) {
      bind(0, keys);
      gl.pixelStorei(gl.UNPACK_ALIGNMENT, 2);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RG8, width, height, 0, gl.RG, gl.UNSIGNED_BYTE,
        core.HEAPU8.subarray(ptr, ptr + 2*width*height));
      gl.pixelStorei(gl.UNPACK_ALIGNMENT, 4);
      if (gl.getError() !== gl.NO_ERROR) return false;
      keyRevision = core._view_publication();
    }
    return true;
  }
  function adjust(ctx) {
    if (!cacheKeys(ctx)) return false;
    const {width, height} = ctx.canvas;
    if (surface.width !== width || surface.height !== height) {
      surface.width = width; surface.height = height; scratchHeight = 0;
    }
    const ptr = Number(core._view_color_table()), rows = core._view_table_rows();
    bind(1, table);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, 256, rows, 0, gl.RGBA, gl.UNSIGNED_BYTE,
      core.HEAPU8.subarray(ptr, ptr + rows*1024));
    target(null);
    gl.viewport(0, 0, width, height);
    gl.disable(gl.SCISSOR_TEST);
    gl.useProgram(lookup.id);
    bind(0, keys);
    gl.uniform2f(lookup.u.dims, width, height);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
    transfer(ctx);
    return true;
  }
  function draw(ctx, fade, newPass = false) {
    cache();
    if (!images.length || gl.isContextLost()) return false;
    const first = core._view_project_layers();
    if (first < 0) return false;
    const data = descriptors(images.length+1), {width, height} = ctx.canvas;
    if (width > maxSize || height > maxSize) return false;
    if (!scratchHeight || surface.width !== width || surface.height !== height) {
      surface.width = width;
      surface.height = height;
      for (const frame of frames) storage(frame, width, height);
      scratchHeight = 0;
    }
    const rows = Math.max(...images.map(im => im.h));
    if (scratchHeight < rows) {
      storage(scratch, width, rows);
      scratchHeight = rows;
    }
    let exact = false;
    // Cross the software-to-GPU boundary with the actual displayed colors.
    // Keep this copy out of the source stack. Only the motion fade reads it.
    let previous = last ? frames[1-index] : images[Math.max(0, origin)].texture;
    if (fade && (newPass || (!last && (origin < 0 || core._view_fading())))) {
      previous = publishedFrame;
      bind(0, publishedFrame);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, ctx.canvas);
    }
    gl.enable(gl.SCISSOR_TEST);
    for (let i = first; i < images.length; i++) {
      const slot = data[14*i+13], im = images[slot];
      const [, w, h, x, y, size] = data.subarray(14*slot);
      const [left, top, right, bottom] = data.subarray(14*slot+7);
      if (right <= left || bottom <= top) continue;
      // Lower-resolution images can share the exact same world rectangle.
      // Only the frontmost dense layer contributes in that overlap.
      let hidden = false;
      for (let j = i+1; j < images.length; j++) {
        const other = data[14*j+13];
        if (images[other].sparse) continue;
        const q = 14*other+7;
        if (data[q] <= left && data[q+1] <= top && data[q+2] >= right && data[q+3] >= bottom) {
          hidden = true;
          break;
        }
      }
      if (hidden) continue;
      const level = im.step === 1 ? Math.max(0, Math.floor(Math.log2(1/size))) : 0, factor = 2**level;
      // Very wide box integrals and odd mip chains use the software projector.
      if (w % factor || h % factor || (im.step !== 1 && 1/size > 8)) return false;
      const scale = size * factor, six = !im.sparse && im.step === 1 && !level && scale < 1 && scale > .5;
      const area = 1/scale > 2;
      const ptr = Number(core._view_phases(Math.min(2,1/scale), +(im.step === 1), +six));
      bind(1, grid);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA32F, 257, 2, 0, gl.RGBA, gl.FLOAT,
        new Float32Array(core.HEAPU8.buffer, ptr, 257*8));
      // RGBA8 between passes preserves the software filter's intermediate clamp.
      for (const pass of [horizontal, vertical]) {
        const across = pass === horizontal;
        target(across ? scratch : frames[index]);
        gl.viewport(0, 0, width, across ? h/factor : height);
        gl.scissor(left, across ? 0 : top, right-left, across ? h/factor : bottom-top);
        gl.useProgram(pass.id);
        bind(0, across ? im.texture : scratch);
        gl.uniform1i(pass.u.level, across ? level : 0);
        gl.uniform4f(pass.u.box, x, y, scale, area ? 0 : six ? 128 : 256);
        gl.uniform2f(pass.u.dims, w/factor, h/factor);
        if (!across && im.sparse) {
          gl.enable(gl.BLEND);
          gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
        }
        gl.drawArrays(gl.TRIANGLES, 0, 3);
        if (!across && im.sparse) gl.disable(gl.BLEND);
      }
      if (!im.sparse && i === first && im.step === 1 && size === 1 && x === 0 && y === 0) exact = true;
    }
    // Retain the unblended frame. Feeding the displayed fade back through this
    // pass would resample every earlier blur and viewport edge on a reversal.
    const j = 14*images.length, x = data[j+3], y = data[j+4], scale = data[j+5];
    const ratio = last ? scale / last.scale : scale;
    transition = {
      image: frames[index], previous,
      x: x - (last?.x ?? 0)*ratio, y: y - (last?.y ?? 0)*ratio, ratio,
      started: performance.now(), fade: fade && !exact, tick: null, opacity: -1
    };
    presentFrame(ctx);
    index = 1-index;
    last = {x, y, scale};
    return true;
  }
  function presentFrame(ctx) {
    const t = transition;
    if (!t || gl.isContextLost() || t.tick === document.timeline.currentTime) return;
    const opacity = t.fade ? core._view_motion_opacity((performance.now()-t.started)/1000) : 0;
    if (t.opacity === opacity) return;
    t.tick = document.timeline.currentTime;
    t.opacity = opacity;
    gl.disable(gl.SCISSOR_TEST);
    target(null);
    gl.viewport(0, 0, surface.width, surface.height);
    gl.useProgram(show.id);
    bind(0, t.image);
    bind(2, t.previous);
    gl.uniform1i(show.u.level, 0);
    gl.uniform2f(show.u.dims, surface.width, surface.height);
    gl.uniform3f(show.u.oldView, t.x, t.y, t.ratio);
    gl.uniform1f(show.u.opacity, opacity/256);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
    transfer(ctx);
  }
  function transfer(ctx) {
    if (ctx.transferFromImageBitmap) ctx.transferFromImageBitmap(surface.transferToImageBitmap());
    else ctx.drawImage(surface, 0, 0);
  }
  return {cache, adjust, draw, reset, presentFrame};
}
