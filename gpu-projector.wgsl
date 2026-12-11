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
