#version 460 core

#include <flutter/runtime_effect.glsl>

// Experimental distance-field morph: renders the zero level set of a weighted
// mix of up to three glyph fields, plus style terms. Same code for every pair.
// Three fields let an interrupted transition continue from the visible shape
// without rebuilding a field on the CPU.

uniform vec2 uSize;      // logical size of the icon box
uniform vec3 uWeights;   // weights of fields A, B, C (may extrapolate)
uniform float uBell;     // 0 at endpoints, 1 mid-transition
uniform float uInflate;  // em
uniform float uSoft;     // em
uniform float uScale;    // glyph scale (scale dip)
uniform vec3 uPad;       // field padding around the em box per field, em
uniform float uRange;    // encoded distance range, em
uniform float uDpr;      // device pixel ratio
uniform vec4 uColor;     // premultiplied
// Pose of each field: icon-box point p shows glyph point R p + move, with
// R given row by row. Turns and slides of a transition live here.
uniform vec4 uRotA;
uniform vec2 uMoveA;
uniform vec4 uRotB;
uniform vec2 uMoveB;
uniform vec4 uRotC;
uniform vec2 uMoveC;
uniform sampler2D uA;
uniform sampler2D uB;
uniform sampler2D uC;

out vec4 fragColor;

float decode(vec4 c) {
  float q = (c.r * 255.0 * 256.0 + c.g * 255.0) / 65535.0;
  return (q - 0.5) * 2.0 * uRange;
}

vec2 uvOf(vec4 rot, vec2 move, float pad, vec2 p) {
  vec2 q = vec2(dot(rot.xy, p), dot(rot.zw, p)) + move;
  return (q + pad) / (1.0 + 2.0 * pad);
}

// Blended distance at icon-box point p, in em.
float field(vec2 p) {
  float d = uWeights.x * decode(texture(uA, uvOf(uRotA, uMoveA, uPad.x, p))) +
            uWeights.y * decode(texture(uB, uvOf(uRotB, uMoveB, uPad.y, p)));
  if (uWeights.z != 0.0) {
    d += uWeights.z * decode(texture(uC, uvOf(uRotC, uMoveC, uPad.z, p)));
  }
  return d - uInflate * uBell;
}

void main() {
  vec2 p = FlutterFragCoord().xy / uSize;
  p = 0.5 + (p - 0.5) / uScale;
  // One device pixel, in em.
  float emPerPixel = 1.0 / (uSize.x * uScale * uDpr);
  float d = field(p);
  float softBell = uBell * uBell;
  float width = 1.0 + uSoft * uSize.x * uDpr * softBell;
  // Each field changes by at most one em per em (a little more after
  // bilinear filtering; poses are rigid), so the blend's slope is bounded by
  // its weights.
  // Pixels farther from the edge than that bound allows are fully in or out
  // and skip the gradient's extra texture reads. Avoid an early return in
  // main() alongside texture samplers for Windows HLSL/ANGLE compatibility.
  float wsum = abs(uWeights.x) + abs(uWeights.y) + abs(uWeights.z);
  float gmax = max(0.2, 1.5 * wsum) * emPerPixel;
  if (abs(d) > gmax * (0.5 * width + 1.0)) {
    fragColor = d > 0.0 ? vec4(0.0) : uColor;
  } else {
    // Gradient of the blended field per device pixel (forward differences;
    // derivatives are not available in SkSL). A blend of distance fields is
    // not a distance field; normalising keeps edges crisp and stops flat
    // regions from smearing into a glow.
    float gx = field(p + vec2(emPerPixel, 0.0)) - d;
    float gy = field(p + vec2(0.0, emPerPixel)) - d;
    float g = max(0.2 * emPerPixel, length(vec2(gx, gy)));
    float px = d / g;
    float alpha = clamp(0.5 - px / width, 0.0, 1.0);
    fragColor = uColor * alpha;
  }
}
