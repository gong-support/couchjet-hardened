/**
 * Port of the app's backdrop shader (apps/apple/Sources/Views/Gloss.swift, Metal) to
 * WebGL2. Same maths: thick liquid or a fan of blades behind reeded glass, a PlayStation-blue
 * ramp on near-black, fixed-pixel grain, and the lower left held dark for the text, as in the app.
 * Differences: no device tilt (zero), no state tint, y is flipped because GL's origin is
 * bottom-left, and pow(x, 2) is written x * x because GLSL leaves pow of a negative undefined.
 */
export const vertex = /* glsl */ `#version 300 es
void main() {
  vec2 c = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2));
  gl_Position = vec4(c * 2.0 - 1.0, 0.0, 1.0);
}`;

export const fragment = /* glsl */ `#version 300 es
precision highp float;
uniform vec2 uSize;
uniform float uTime;
uniform float uLit;
uniform vec4 uSeed;
uniform vec2 uPointer;
uniform float uHold;
uniform float uScale;
uniform vec2 uPress;
uniform float uPressAge;
out vec4 outColor;

const float PI = 3.14159265;
const float HALF_PI = 1.57079633;

float hash(float n) { return fract(sin(n * 127.1) * 43758.5453); }
float sq(float x) { return x * x; }

float pleats(vec2 p, float aspect) {
  bool top = fract(uSeed.x * 7.3) > 0.5;
  vec2 origin = vec2(aspect + 0.05 + 0.12 * uSeed.y, top ? -0.06 - 0.12 * uSeed.z : 1.06 + 0.12 * uSeed.z);
  vec2 q = p - origin;
  float r = length(q);
  float a = atan(q.y, q.x);
  float s = top ? (a - HALF_PI) / HALF_PI : (a + PI) / HALF_PI;
  vec2 t = vec2(uTime);
  s += (uSeed.w - 0.5) * 0.45 * (r - 0.8) + 0.07 * sin(r * 2.6 + uSeed.z * 30.0 + t.x * 0.05);

  float count = floor(4.0 + 3.0 * uSeed.y);
  float w = s * count
    + 0.34 * sin(s * 5.0 + uSeed.z * 40.0)
    + 0.17 * sin(s * 11.0 + uSeed.w * 70.0 + t.y * 0.07)
    + 0.07 * sin(s * 3.0 + t.x * 0.11);
  float blade = floor(w);
  float f = fract(w);

  vec2 hand = uPointer / uSize.y;
  float reach = 0.78 + 0.36 * sin(blade * 1.9 + uSeed.z * 20.0 + t.y * 0.13);
  reach = mix(reach, length(hand - origin), 0.75 * uHold);
  float band = exp(-sq((r - reach) / mix(0.50, 0.30, uHold)));
  vec2 lamp = vec2(aspect * (0.62 + 0.12 * uSeed.w) + 0.06 * sin(t.x * 0.05), 0.36 + 0.10 * cos(t.y * 0.04));
  lamp = mix(lamp, hand, uHold);
  float pool = exp(-dot(p - lamp, p - lamp) / 0.42);

  float soft = 0.45 + 0.45 * (1.0 - pool);
  float face = smoothstep(0.0, 0.75, f) * smoothstep(1.0, 1.0 - soft, f);
  float lip = (1.0 - f - soft * 0.5) * r * uSize.y / uScale * HALF_PI / count;
  float rim = exp(-lip * lip / mix(6000.0, 1200.0, pool));

  return face * (0.05 + 0.80 * band) * (0.10 + 0.90 * pool) * (0.70 + 0.30 * hash(blade + uSeed.x * 9.0)) * 0.85
    + rim * 0.10 * (0.12 + band) * (0.12 + pool);
}

float liquid(vec2 p, float aspect) {
  float turn = uSeed.w * 6.2832;
  vec2 q = vec2(p.x * cos(turn) - p.y * sin(turn), p.x * sin(turn) + p.y * cos(turn));
  q = q * vec2(1.25 + 0.6 * uSeed.y, 1.45 + 0.5 * uSeed.z) + uSeed.zw * 9.0;
  vec2 t = vec2(uTime);
  q += 1.10 * vec2(sin(q.y * 1.25 + t.x * 0.090), cos(q.x * 1.05 - t.y * 0.075));
  q += 0.70 * vec2(sin(q.y * 1.90 - t.x * 0.060 + 1.7), cos(q.x * 1.70 + t.y * 0.050 + 4.1));
  q += 0.42 * vec2(sin(q.y * 2.80 + t.x * 0.040 + 0.6), cos(q.x * 2.60 - t.y * 0.045 + 2.9));
  q += 0.20 * vec2(sin(q.y * 4.30 - t.x * 0.030 + 3.3), cos(q.x * 4.10 + t.y * 0.035 + 5.2));
  float v = 0.5 + 0.5 * sin(q.x * 1.10 + q.y * 0.80);
  float body = pow(smoothstep(0.16, 0.88, v), 1.15);
  float gloss = exp(-sq((v - 0.93) / 0.06));
  vec2 lamp = p - vec2(aspect * 0.64, 0.30);
  return body * 0.95 + gloss * 0.22 + 0.42 * exp(-dot(lamp, lamp) / 0.30) * (0.40 + 0.60 * v);
}

// The lower left stays dark for the title, as in the app. On a phone the text runs the full
// width, so the dark is only the bottom, under it, and the light keeps the top half.
float shade(vec2 uv, float aspect) {
  float wide = 1.0 - 0.88 * smoothstep(0.34, 0.70, uv.y) * smoothstep(0.90, 0.38, uv.x);
  float tall = 1.0 - 0.85 * smoothstep(0.42, 0.78, uv.y);
  return mix(tall, wide, smoothstep(0.75, 1.1, aspect));
}

vec3 ramp(float lum) {
  const vec3 navy = vec3(0.008, 0.016, 0.045);
  const vec3 deep = vec3(0.000, 0.216, 0.569);
  const vec3 blue = vec3(0.000, 0.439, 0.820);
  const vec3 ice = vec3(0.84, 0.92, 1.00);
  vec3 color = mix(navy, deep, smoothstep(0.0, 0.40, lum));
  color = mix(color, blue, smoothstep(0.26, 0.72, lum));
  return mix(color, ice, smoothstep(0.62, 1.15, lum));
}

vec3 grain(vec2 pixel) {
  float n = fract(sin(dot(floor(pixel), vec2(12.9898, 78.233))) * 43758.5453);
  return vec3((n - 0.5) * 0.075);
}

void main() {
  float aspect = uSize.x / uSize.y;
  vec2 pos = vec2(gl_FragCoord.x, uSize.y - gl_FragCoord.y);
  vec2 p = pos / uSize.y;
  vec2 uv = pos / uSize;

  float rib = 30.0 * uScale;
  float f = fract(pos.x / rib);
  vec2 behind = vec2((floor(pos.x / rib) + 0.5 + (f - 0.5) * 3.2) * rib, pos.y);
  if (uPressAge < 1.6) {
    vec2 d = behind - uPress;
    float dist = length(d);
    float pt = uScale;
    float front = 300.0 * pt * (1.0 - exp(-uPressAge * 2.4));
    float fade = 1.0 - uPressAge / 1.6;
    float wave = sin((dist - front) / (26.0 * pt)) * exp(-sq((dist - front) / (60.0 * pt)));
    behind += d / max(dist, 1.0) * wave * fade * fade * 14.0 * pt;
  }
  float lum;
  if (uSeed.x < 0.8) {
    vec2 off = (behind - uPointer) / uSize.y;
    lum = liquid(behind / uSize.y, aspect) * (0.50 + 0.20 * uHold * exp(-dot(off, off) / 0.06));
  } else {
    lum = pleats(behind / uSize.y, aspect);
  }
  float seam = exp(-sq(f * rib / uScale / 1.1));
  lum = lum * (0.88 + 0.20 * f) + 0.012 * f;
  outColor = vec4(ramp(lum * shade(uv, aspect) * uLit) * (1.0 - 0.30 * seam) + grain(pos), 1.0);
}`;
