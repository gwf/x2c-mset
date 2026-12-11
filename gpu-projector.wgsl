@vertex
fn fullscreen(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
  let corner = vec2f(f32((i << 1u) & 2u), f32(i & 2u));
  return vec4f(2.0 * corner - 1.0, 0.0, 1.0);
}

@group(0) @binding(0) var keys: texture_2d<u32>;
@group(0) @binding(1) var palette: texture_2d<f32>;

@fragment
fn lookup(@builtin(position) pixel: vec4f) -> @location(0) vec4f {
  let key = textureLoad(keys, vec2i(pixel.xy), 0).r;
  return textureLoad(palette, vec2i(i32(key & 255u), i32(key >> 8u)), 0);
}

@group(0) @binding(2) var frame: texture_2d<f32>;

@fragment
fn show(@builtin(position) pixel: vec4f) -> @location(0) vec4f {
  return textureLoad(frame, vec2i(pixel.xy), 0);
}

struct Filter {
  origin: vec2f,
  scale: f32,
  phase_count: u32,
  axis: u32,
  samples: u32,
}

@group(0) @binding(3) var source: texture_2d<f32>;
@group(0) @binding(4) var phases: texture_2d<f32>;
@group(0) @binding(5) var<uniform> projection: Filter;

fn source_pixel(at: vec2i) -> vec4f {
  var last = vec2i(textureDimensions(source)) - 1;
  last[projection.axis] = i32(projection.samples) - 1;
  return textureLoad(source, clamp(at, vec2i(0), last), 0);
}

@fragment
fn resample(@builtin(position) pixel: vec4f) -> @location(0) vec4f {
  let axis = projection.axis;
  let center = (pixel[axis] - projection.origin[axis]) / projection.scale;
  var sample_at = vec2i(pixel.xy);
  if (projection.phase_count == 0u) {
    let lower = max(0.0, center - 0.5 / projection.scale);
    let upper = min(f32(projection.samples), center + 0.5 / projection.scale);
    var color = vec4f(0.0);
    for (var i = i32(floor(lower)); i < i32(ceil(upper)); i++) {
      sample_at[axis] = i;
      color += source_pixel(sample_at) * (min(upper, f32(i + 1)) - max(lower, f32(i)));
    }
    return color / max(upper - lower, 0.00001);
  }
  let at = clamp(center - 0.5, 0.0, f32(projection.samples - 1u));
  let phase = i32(floor(fract(at) * f32(projection.phase_count) + 0.5))
              * i32(256u / projection.phase_count);
  let a = textureLoad(phases, vec2i(phase, 0), 0);
  let b = textureLoad(phases, vec2i(phase, 1), 0);
  let weights = array<f32, 6>(a.x, a.y, a.z, a.w, b.x, b.y);
  var color = vec4f(0.0);
  let first = i32(floor(at)) - 2;
  for (var i = 0; i < 6; i++) {
    sample_at[axis] = first + i;
    color += source_pixel(sample_at) * weights[i];
  }
  return color;
}

struct Motion {
  shift: vec2f,
  scale: f32,
  opacity: f32,
}

@group(0) @binding(6) var prior: texture_2d<f32>;
@group(0) @binding(7) var linear: sampler;
@group(0) @binding(8) var<uniform> motion: Motion;

@fragment
fn fade(@builtin(position) pixel: vec4f) -> @location(0) vec4f {
  let current = textureLoad(frame, vec2i(pixel.xy), 0);
  let at = (pixel.xy - motion.shift) / motion.scale - 0.5;
  let size = vec2f(textureDimensions(prior));
  if (motion.opacity <= 0.0 || any(at < vec2f(0.0)) || any(at > size - 1.0)) {
    return current;
  }
  let t = fract(at);
  let eased = t * t * (3.0 - 2.0 * t);
  let older = textureSampleLevel(prior, linear, (floor(at) + eased + 0.5) / size, 0.0);
  return mix(current, older, motion.opacity);
}
